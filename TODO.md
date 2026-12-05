# TODO

## MIDI

- [ ] Verify physical MIDI OUT-to-IN loopback and note-off handling.
- [ ] Test long SysEx, running status, sustain, pitch bend and MIDI clock.
- [ ] Test sustained load, overflow recovery, latency and jitter.
- [ ] Test MIDI-only operation, audio start/stop, sample-rate changes,
  disconnect/reconnect and sleep/wake without duplicate ports.
- [ ] Preserve incoming timestamps through native MIDI delivery.

## Audio and devices

- [ ] Validate PRO 24 DSP FX control response on hardware after reducing full-state reads, including rapid knob changes, PFL and FX/VRM transitions.
- [ ] Recover existing PRO 24 DSP FX knob values without requiring replacement with FX defaults when the saved parameter metadata is unavailable.

- [ ] Investigate FireWire discovery failures after boot through a dock.
- [ ] Validate input/output channels, digital I/O, clock sources, sample rates
  and buffer sizes across the supported models.
- [ ] Test long playback/capture sessions and recovery after disconnect.
- [ ] Validate multi-stream devices on physical hardware.

## Control Panel

- [ ] Keep the mixer summary line ("N mixer slots · Analogue: X · ADAT: X · S/PDIF: X · DAW: X")
  above the channel strips: on some screens it is drawn over the strips. Possibly resolution or
  window-height related; the strip row has a fixed height of 390 (SaffireMixerView.swift, ~line 642).
- [ ] End an inline edit (level readout, unit or channel name) when the user clicks anywhere outside
  the field, not only on Return, Escape or another edit field. Clicking a non-focusable area does
  not take focus away, so the field stays open (SaffireLevelField, SaffireNameField and
  SaffireDeviceNameField in SaffireMixerView.swift).

## Development

- [x] Restore Saffire idle FW LED enable in the ASFW 0.6 lifecycle, with verified handoff before audio/clock work and cancellation on reset/teardown.

- [x] Preserve HAL/client/transport timing correlation with the ASFW 0.6 engine.
- [x] Adapt timing-log capacity checks to the new diagnostic formats.

- [ ] Validate full application builds from the composed source tree.
- [ ] Qualify the ASFireWire 0.6.0 audio and MIDI architecture.
- [ ] Add upstream change reporting against the pinned driver revision.

- [ ] Validate model-specific Saffire clock sources on hardware, including Liquid 56 ADAT 2/Word Clock, optical input modes, missing-signal recovery and rate/start retention.

- [ ] Validate idle FW LED on hardware after cold attach, audio/clock handoffs, reconnect and sleep/wake for each Saffire model.
