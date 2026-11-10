// DICE III control protocol (DCP) payloads for the Saffire Pro 40 TCD3070.
// The TCD3070 has no EAP extension space; router, mixer and the Focusrite
// application space are DCP commands sent through the driver.
// Sources: Saffire MixControl 3.9.3168 tcat::dice::device and
// eap_impl_dice3_pro40 (write_router @0x10005a99c), plus hardware sessions
// on a TCD3070 (focusrite-reverse-engineering docs/findings.md, 2026-11-10).
import Foundation

nonisolated enum SaffireDcp {
    enum Category {
        static let peaks: UInt16 = 1
        static let mixer: UInt16 = 2
        static let router: UInt16 = 3
        static let appSpace: UInt16 = 0x800
    }
    enum Command {
        static let info: UInt16 = 0
        static let get: UInt16 = 1
        static let set: UInt16 = 2
        static let appSpaceRead: UInt16 = 0
        static let appSpaceWrite: UInt16 = 1
        static let appSpaceNotify: UInt16 = 2
    }
    /// Coefficient fraction bits the TCD3070 reports (unity 8192). Writes are
    /// only enabled when the device reports exactly this.
    static let fractionBits = 13
    /// The Pro 40 notice register (application item 0x1a); on DICE III it is
    /// a NOTIFY command, never a write. Value 5 stores the settings to flash
    /// (MixControl eap_impl_dice3_pro40::storeToFlash).
    static let saveNotice: UInt32 = 5
    // Payload structs are little-endian inside each big-endian wire quadlet,
    // so each quadlet's bytes are reversed between memory and wire.
    static func wire(_ native: [UInt8]) -> Data {
        var bytes = native
        while bytes.count % 4 != 0 { bytes.append(0) }
        return Data(stride(from: 0, to: bytes.count, by: 4).flatMap { bytes[$0..<$0 + 4].reversed() })
    }
    static func native(_ wire: Data) -> [UInt8] {
        let bytes = [UInt8](wire)
        return stride(from: 0, to: bytes.count - bytes.count % 4, by: 4).flatMap { bytes[$0..<$0 + 4].reversed() }
    }
    static func le16(_ value: UInt16) -> [UInt8] { [UInt8(value & 0xff), UInt8(value >> 8)] }
    static func le32(_ value: UInt32) -> [UInt8] { (0..<4).map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) } }

    /// Mixer category info: 8 bytes, byte 0 outputs, byte 1 inputs, byte 3
    /// coefficient fraction bits (13 on the TCD3070, so unity is 8192).
    struct MixerInfo: Equatable {
        var outputs: Int
        var inputs: Int
        var fractionBits: Int
        init?(payload: Data) {
            let bytes = SaffireDcp.native(payload)
            guard bytes.count >= 4, (1...16).contains(Int(bytes[3])) else { return nil }
            outputs = Int(bytes[0]); inputs = Int(bytes[1]); fractionBits = Int(bytes[3])
        }
    }

    // A response holds at most 384 payload bytes (response buffer 0x30-0x1c0),
    // so tables are read in chunks.
    static let routerChunk = 64

    /// Router buffer per rate band (MixControl getCurrentRouting/setRouting).
    static func routerBuffer(_ bank: SaffireRateBank) -> UInt8? {
        switch bank {
        case .low: return 0
        case .mid: return 1
        default: return nil
        }
    }
    /// Router info: one u16 capacity per buffer (74 and 66 on the TCD3070).
    static func routerCapacity(info: Data, buffer: UInt8) -> Int? {
        let bytes = native(info)
        let at = Int(buffer) * 2
        guard bytes.count >= at + 2 else { return nil }
        let capacity = Int(bytes[at]) | Int(bytes[at + 1]) << 8
        return (1...255).contains(capacity) ? capacity : nil
    }
    /// {u16 start, u8 count, u8 buffer}
    static func routerGet(start: Int, count: Int, buffer: UInt8) -> Data {
        precondition((1...255).contains(count))
        return wire(le16(UInt16(start)) + [UInt8(count), buffer])
    }
    /// {u16 start, u8 buffer, u8 0}, then the entries (MixControl device::set_router).
    static func routerSet(start: Int, buffer: UInt8, entries: [UInt32]) -> Data {
        precondition((1...255).contains(entries.count))
        return wire(le16(UInt16(start)) + [buffer, 0] + entries.flatMap(le32))
    }
    /// {u32 offset, u32 length, u32 value}: one application-space word.
    static func appSpaceWrite(offset: Int, value: UInt32) -> Data {
        wire(le32(UInt32(offset)) + le32(4) + le32(value))
    }
    /// {u32 value}
    static func appSpaceNotify(_ value: UInt32) -> Data { wire(le32(value)) }
    /// {u8 mix output, u8 first input, int16 coefficients}: 2 + 2n meaningful
    /// bytes, padded to quadlets on the wire.
    static func mixerSet(output: Int, firstInput: Int, coefficients: [Int16]) -> (payload: Data, length: Int) {
        let bytes = [UInt8(output), UInt8(firstInput)] + coefficients.flatMap { le16(UInt16(bitPattern: $0)) }
        return (wire(bytes), bytes.count)
    }
    /// {u16 first router slot, u16 count, u32 flag}: MixControl
    /// device::get_peaks @0x1000e7928, flag 0 from eap_impl_dice3_pro40::getPeak.
    static func peaksGet(start: Int, count: Int) -> Data {
        wire(le16(UInt16(start)) + le16(UInt16(count)) + le32(0))
    }
    /// Router slot of each entry routes(fromRouterReply:) keeps, in order.
    static func routeSlots(_ entries: [UInt32]) -> [Int] { entries.indices.filter { entries[$0] != 0 } }
    /// One peak per router slot in the snapshot's EAP peak words. The DICE JR
    /// getPeak keeps bits 16-27 of each EAP router word; the DICE III getPeak
    /// passes this reply to the same meter code unchanged, so it is already
    /// the 12-bit level.
    static func eapPeaks(slotPeaks: [UInt32], slots: [Int], routes: Data) -> Data {
        let count = min(slots.count, Int(SaffireWire.word(routes, 0)), max(0, (routes.count - 4) / 4))
        return (0..<count).reduce(into: Data()) { words, index in
            let peak = slots[index] < slotPeaks.count ? min(slotPeaks[slots[index]], 0xfff) : 0
            words += SaffireWire.bytes(peak << 16 | SaffireWire.word(routes, 4 + index * 4) & 0xffff)
        }
    }
    static func appSpaceRead(offset: Int, length: Int) -> Data {
        wire(le32(UInt32(offset)) + le32(UInt32(length)))
    }
    /// {u8 mix output, u8 first input, u16 count}: MixControl checks
    /// first input + count against the input count (vtable +0xa0).
    static func mixerGet(output: Int, firstInput: Int, count: Int) -> Data {
        wire([UInt8(output), UInt8(firstInput)] + le16(UInt16(count)))
    }

    // Router entry: destination channel bits 0-6, block 7-11; source channel
    // bits 12-18, block 19-23. Translated to the DICE JR byte codes our catalog
    // uses, (source << 8) | destination. Analog outputs follow MixControl's
    // write mapping, confirmed by the order of the hardware router table:
    // Monitor 1/2 = channels 8/9, Line 3/4 = 6/7, ..., Line 9/10 = 0/1.
    private static let analogPairSwap: [UInt8] = [6, 7, 4, 5, 2, 3, 0, 1]

    static func jrDestination(block: UInt32, channel: UInt32) -> UInt8? {
        let ch = UInt8(channel)
        switch block {
        case 0 where channel < 16: return 0xf0 | ch
        case 1 where channel < 8: return 0x50 | analogPairSwap[Int(channel)]
        case 1 where channel < 16: return 0x40 | (ch - 8)
        case 3 where channel < 16: return ch
        case 4 where channel < 16: return 0x10 | ch
        case 6 where channel < 16: return 0x20 | ch
        case 6 where channel < 32: return 0x30 | (ch - 16)
        case 8 where channel < 16: return 0xb0 | ch
        case 8 where channel < 32: return 0xc0 | (ch - 16)
        default: return nil
        }
    }
    static func jrSource(block: UInt32, channel: UInt32) -> UInt8? {
        let ch = UInt8(channel)
        switch block {
        case 0 where channel == 0: return 0xf0
        case 1 where channel < 16: return 0x50 | ch
        case 3 where channel < 16: return ch
        case 4 where channel < 16: return 0x10 | ch
        case 6 where channel < 16: return 0x20 | ch
        case 8 where channel < 16: return 0xb0 | ch
        case 8 where channel < 32: return 0xc0 | (ch - 16)
        default: return nil
        }
    }
    static func jrEntry(_ entry: UInt32) -> UInt32? {
        guard entry & 0xff00_0000 == 0,
              let dst = jrDestination(block: (entry >> 7) & 0x1f, channel: entry & 0x7f),
              let src = jrSource(block: (entry >> 19) & 0x1f, channel: (entry >> 12) & 0x7f) else { return nil }
        return UInt32(src) << 8 | UInt32(dst)
    }

    // Inverse of jrDestination/jrSource: a DICE JR byte code to (block, channel).
    static func dcpDestination(_ code: UInt8) -> (block: UInt32, channel: UInt32)? {
        let ch = UInt32(code & 0x0f)
        switch code >> 4 {
        case 0xf: return (0, ch)
        case 0x4: return (1, ch + 8)
        case 0x5 where ch < 8: return (1, UInt32(analogPairSwap[Int(ch)]))
        case 0x0: return (3, ch)
        case 0x1: return (4, ch)
        case 0x2: return (6, ch)
        case 0x3: return (6, ch + 16)
        case 0xb: return (8, ch)
        case 0xc: return (8, ch + 16)
        default: return nil
        }
    }
    static func dcpSource(_ code: UInt8) -> (block: UInt32, channel: UInt32)? {
        let ch = UInt32(code & 0x0f)
        switch code >> 4 {
        case 0xf where ch == 0: return (0, 0)
        case 0x5: return (1, ch)
        case 0x0: return (3, ch)
        case 0x1: return (4, ch)
        case 0x2: return (6, ch)
        case 0xb: return (8, ch)
        case 0xc: return (8, ch + 16)
        default: return nil
        }
    }
    static func dcpEntry(_ jr: UInt32) -> UInt32? {
        guard jr & 0xffff_0000 == 0,
              let dst = dcpDestination(UInt8(jr & 0xff)), let src = dcpSource(UInt8(jr >> 8)) else { return nil }
        return src.block << 19 | src.channel << 12 | dst.block << 7 | dst.channel
    }

    /// Router get reply to the snapshot route format: a count word, then
    /// big-endian (source << 8) | destination entries. All-zero entries mark
    /// unused table slots and are dropped.
    static func routes(fromRouterReply reply: Data) throws -> Data {
        let entries = stride(from: 0, to: reply.count - reply.count % 4, by: 4).map { SaffireWire.word(reply, $0) }
        var routes = Data()
        var count: UInt32 = 0
        for entry in entries where entry != 0 {
            guard let jr = jrEntry(entry) else {
                throw SaffireMixerError.unavailable(String(format: "Unknown TCD3070 router entry 0x%08X.", entry))
            }
            routes += SaffireWire.bytes(jr)
            count += 1
        }
        return SaffireWire.bytes(count) + routes
    }

    /// UI gain (unity 16384) to the device's signed fixed point.
    static func deviceGain(_ ui: UInt16, fractionBits: Int) -> Int16 {
        let shift = 14 - fractionBits
        let scaled = shift >= 0 ? Int(ui) >> shift : Int(ui) << -shift
        return Int16(min(scaled, Int(Int16.max)))
    }
    /// The UI value a write of `ui` reads back as.
    static func quantizedGain(_ ui: UInt16, fractionBits: Int) -> UInt16 {
        uiGain(deviceGain(ui, fractionBits: fractionBits), fractionBits: fractionBits)
    }

    /// Device coefficient (signed fixed point) to the UI scale, unity 16384.
    static func uiGain(_ device: Int16, fractionBits: Int) -> UInt16 {
        guard device > 0 else { return 0 }
        let shift = 14 - fractionBits
        let scaled = shift >= 0 ? Int(device) << shift : Int(device) >> -shift
        return UInt16(min(scaled, Int(UInt16.max)))
    }

    /// One mix output's reply (int16 coefficients, one per input) as
    /// big-endian snapshot mixer words.
    static func mixerRow(fromReply reply: Data, inputs: Int, fractionBits: Int) throws -> Data {
        let bytes = native(reply)
        guard bytes.count >= inputs * 2 else {
            throw SaffireMixerError.unavailable("Short TCD3070 mixer reply.")
        }
        var row = Data()
        for input in 0..<inputs {
            let raw = Int16(bitPattern: UInt16(bytes[input * 2]) | UInt16(bytes[input * 2 + 1]) << 8)
            row += SaffireWire.bytes(UInt32(uiGain(raw, fractionBits: fractionBits)))
        }
        return row
    }
}
