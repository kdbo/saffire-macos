# Pro 40 TCD3070 control: DCP implementation plan

Status, 2026-11-10: the read path is verified on hardware (diagnostic build
of `fc3b396`: routing, mixer coefficients and output levels match the device).
Writes are implemented and host-tested, not yet verified on hardware:

| Control | DCP command | Readback |
|---|---|---|
| Output level, mute, dim, H/W control, master | app-space SET `{offset, 4, value}`, then NOTIFY `{notice}` | the same word |
| Mixer gain, pan, matrix, copy/clear mix | mixer set `{output, first input, int16 × n}`, 2 + 2n bytes | the mix output's row |
| Live faders | mixer set through the live-gain writer | the writer's own readback |
| Routing, PFL, snapshot restore | router set of the whole buffer for the rate band | the whole buffer |
| Save to Hardware | NOTIFY `{5}` (MixControl `storeToFlash`) | device status |

On DICE III the Pro 40 notice register (application item `0x1a`) is a NOTIFY
command, never a write. Router buffers: 0 = 32–48 kHz (74 entries), 1 =
88.2–96 kHz (66 entries). Coefficients have 13 fraction bits; an odd UI value
reads back one lower, which the readback checks allow.

Build 1093 on hardware: routing, a mixer fader and Save to Hardware work.
Meters (next build, not yet verified on hardware): peak get `{u16 first slot,
u16 count, u32 flag 0}` returns one u32 per router slot. MixControl's DICE JR
`getPeak` keeps bits 16-27 of each EAP router word, and its DICE III `getPeak`
passes the DCP reply to the same meter code unchanged, so each word is taken as
the 12-bit level of that slot.

Idle LED and audio start after host sleep: the TCD3070 kept stream channels
assigned (TX 1, RX 0) with no owner, so `SaffireIdleEnable` refused to claim it
and the next `Configure` failed with `kIOReturnNotReady`. It now claims an
unowned device and clears such channels before enabling.

Driver: `DcpProtocol.hpp`, `DcpSession.hpp`, `DcpLocalHandler`,
`DICETcatProtocol::SubmitDcpCommand` (model `0xde`), user-client selectors
1018/1019. Payloads may be padded to quadlets with a smaller meaningful
length; replies are returned padded. Host tests: `tests/devices/DcpSessionTests.cpp`.
Control Panel: `SaffireDcp.swift`, `DriverConnector+Dcp.swift`,
`DriverConnector+SaffireDcp.swift`. Tests: `tests/saffire_dcp.swift` and the
TCD3070 cases in `tests/saffire_mixer_transactions.swift`.

## Problem

The Saffire Pro 40 with the DICE III chip (TCD3070, model `0xde`) streams audio,
but the Control Panel cannot open its mixer. Every read of the EAP extension
space at `0xFFFF_E020_0000` returns rcode `0x7` (address error). The DICE JR
models expose router, mixer and application space there. The TCD3070 does not:
Focusrite MixControl controls it with DCP commands through a mailbox at
`0xFFFF_E040_0000`.

Evidence and addresses: `focusrite-reverse-engineering/docs/findings.md`,
section "2026-11-10 — Saffire Pro 40 TCD3070 (DICE III) control path is DCP, not EAP".

## Protocol summary

All values are big-endian per quadlet on the wire. 64-bit fields store the low
quadlet first.

DCP header, 48 bytes at `0xFFFF_E040_0000` (verified on hardware):

| Offset | Field | TCD3070 value |
|---|---|---|
| 0x00 | magic (u64) | `0x1810196604061973` |
| 0x08 | owner / notification address (u64) | `0xFFFF000000000000` = none |
| 0x10 | response mode | 2 |
| 0x14 | version, must be < 3 | 2 |
| 0x18 | maximum payload | 0x400 |
| 0x1c | command buffer size | 0x190 |
| 0x20 | command buffer address (u64) | `0xFFFF_E040_01C0` |
| 0x28 | response buffer address (u64) | `0xFFFF_E040_0030` |

Command frame, written to the command buffer:

- w0 = `0x80000000` (first fragment) | `(category << 12) & 0xfff000` | `cmd & 0xfff`
- w1 = `(sequence << 16) | payload length`
- w2 = 0, w3 = 0, then the payload (at most command buffer size − 16 per fragment)

Response for mode 2: the device block-writes a 16-byte header to the owner's
notification address (w0 low 24 bits = command word, w1 = `sequence << 16 |
length`, w2 = status, non-zero is an error). The host then reads the payload
from the response buffer. Saffire.kext waits up to 110 ms.

Ownership: compare-and-swap of the owner field from `0xFFFF000000000000` to
`(hostNode << 48) | notificationOffset`, written low quadlet first.

Categories used by MixControl:

| Category | Use | Commands |
|---|---|---|
| 0 | general | 1 = supports category {u16}, 2 = device info (0x58 bytes) |
| 1 | peaks | 0 = info, 1 = get {u16 start, u16 count, u32 flag} |
| 2 | mixer | 0 = info (outs, ins, —, fraction bits), 1 = get {u8, u8, u16 count}, 2 = set {u8, u8, int16[]} |
| 3 | router | 0 = info, 1 = get {u16 start, u8 count ≤ 256, u8 buffer}, 2 = set |
| 4 | NVM | not needed |
| 0x800 | Focusrite app space | 0 = read {offset, length}, 1 = write, 2 = used by setAppSpaceItem |

Router entry (u32): destination channel bits 0–6, destination block 7–11,
source channel 12–18, source block 19–23. Block mapping to the DICE JR byte
codes our catalog already uses: 0 mute `0xf_`, 1 analog `0x4_`/`0x5_`, 3 AES
`0x0_`, 4 ADAT `0x1_`, 6 mixer `0x2_` (channel 16+ = `0x3_`), 8 host stream
`0xb_` (channel 16+ = `0xc_`).

Saving to flash: MixControl writes app-space item `0x1a` = 5.

## Hardware results (2026-11-10)

Confirmed on the TCD3070 with the ASFW diagnostics app and its MCP server:

- No response without an owner. With an owner, the session must start with
  category 0, command 0, sequence 0 (reset). Commands before that return
  status 3. After the reset any increasing sequence is accepted and echoed.
- Frame words are big-endian quadlets. Payload structs are little-endian
  within each big-endian quadlet: `{u16 a, u8 b, u8 c}` is the wire quadlet
  `c<<24 | b<<16 | a`. The payload length must be exact.
- Status codes: 0 OK, 3 command before reset, 5 malformed frame, 8 wrong
  payload length.
- Supported categories: 0, 1, 2, 3, 4, 0x800.
- Mixer: 16 outputs, 18 inputs, 13 fraction bits (unity 8192).
- Router: 60 entries; contents match the Focusrite default profile under the
  MixControl block map (blk 8 host stream, blk 6 mixer, blk 1 analog, blk 3
  S/PDIF, blk 4 ADAT, blk 0 mute). Analog outputs follow MixControl's write
  mapping: Monitor 1/2 = ch 8/9, Line 3/4 = ch 6/7, Line 5/6 = ch 4/5,
  Line 7/8 = ch 2/3, Line 9/10 = ch 0/1. Use that mapping in both directions.

## Design

### Driver (`kdbo/saffire-asfw`)

1. `Audio/Protocols/DICE/DCP/DcpProtocol.hpp`: constants, header parser,
   frame encoder, response decoder, router entry translation. Pure functions,
   covered by host tests under `tests/devices`.
2. `DcpResponseMailbox`: a dedicated 16-byte host window, separate from the
   DICE notification quadlet at `0x0001_0000_0000`. Wired in
   `Service/LocalRequestWiring.cpp` like `FireworksEfcLocalHandler`;
   attribution by source node like `DiceNotificationRouter`.
3. `DcpTransport`: modelled on `Fireworks/EfcTransport` (one command in flight,
   IOLock-guarded state, weak lifetime tokens, timer timeout). Steps per
   command: block write of the frame, wait for the mailbox header with the
   matching sequence and command, block read of the payload from the response
   buffer, map status.
4. Ownership: when a Focusrite device with model `0xde` attaches, read the
   header, check magic and version, claim the owner field, and send the reset
   (category 0, command 0, sequence 0) before any other command. Claim and
   reset again after a bus reset; release on detach. Skip the EAP probe for these devices
   so the log no longer shows address errors.
5. User client: one new method, `DcpCommand(guid, category, command, payload)`
   returning status and response payload, bounded by the header's maximum
   payload.

### Control Panel (`kdbo/saffire-macos`)

1. `DriverConnector+Dcp.swift`: wrapper for the new method.
2. A DCP backend for model 222 that fills the existing `SaffireMixerSnapshot`:
   - capabilities from the category 2 and 3 info;
   - routes from category 3, translated to DICE JR byte codes on read and back
     on write, so the existing Pro 40 catalog and UI stay unchanged;
   - mixer coefficients from category 2, converted between the device's fixed
     point (fraction bits from the info) and the UI's unity of 16384;
   - application space through vendor category `0x800`, using the existing
     Pro 40 offsets;
   - meters from category 1;
   - save to hardware through app-space item `0x1a` = 5.
3. All other models keep the EAP path unchanged.

## Verification order

Each step is checked on the TCD3070 before the next one starts.

1. Header read. Done: matches the table above.
2. Manual DCP commands with the ASFW diagnostics app, no build. Done: reset,
   device info, category checks, mixer info, router info and a router dump.
3. Diagnostic driver build: ownership, mailbox, transport, and logging of the
   category 0–3 info plus a full router dump. No writes.
4. Control Panel read-only: routes, mixer and app space shown, no writes.
5. Writes on hardware: one route, one mixer gain, one output level, a live
   fader drag, then Save to Hardware followed by a power cycle.

### Step 2: manual command

TCD3070 at node `ffc0` (check after every reboot or replug).

1. Block Read `ffff:e0400030`, 64 bytes: baseline of the response buffer.
2. Block Write `ffff:e04001c0`, payload
   `80 00 20 00 00 00 00 00 00 00 00 00 00 00 00 00`
   (category 2 mixer, command 0 info, sequence 0, no payload).
3. Block Read `ffff:e0400030`, 64 bytes again.

If the response buffer changes, the mixer info should appear after a 16-byte
header. If nothing changes, the device probably requires an owner first; that
needs the driver mailbox from step 3.

## Open questions

- Byte order inside the mixer header (`{input start, mix output}` is likely);
  check with a read-only mixer get before any mixer write.
- Remaining device-info words, mixer info byte 2 and word 1, router info fields,
  and the meaning of destination block 0 (mute or meter).
- Meaning of vendor command 2.
- The ASFW MCP tool `asfw_write_block` needs a typed `payload` schema; Claude
  Code currently sends the array as a string.
