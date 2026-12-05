// Hardware-free fixtures for the independently documented Pro 24 register layout.
// Only discovery/section types are stubbed; production encoders are compiled unchanged.
import Foundation
struct FWDeviceInfo { var modelId: UInt32 = 7 }
struct DiceSectionTable {}
struct DiceEapCaps { var routerExposed = true; var routerReadOnly = false; var mixerOutputCount: UInt8 = 16 }
struct DiceGlobal { var enable: UInt32 = 0; var sourceLocked = true; var nominalRateIndex: UInt32 = 2; var clockRateIndex: UInt32 = 2 }

@main struct MixerWireTests {
    static func main() throws {
        let words:[UInt64]=[7,DiceDeviceNotification.discriminator,0x1234,9,1<<21]
        let event=DiceDeviceNotification.decode(words)
        assert(event==DiceDeviceNotification(sequence:7,guid:0x1234,generation:9,bits:1<<21))
        assert(DiceDeviceNotification.decode(Array(words.prefix(4)))==nil)
        assert(DiceDeviceNotification.decode(words+[0])==nil)
        var malformed=words;malformed[1]=0x4354524c
        assert(DiceDeviceNotification.decode(malformed)==nil)
        malformed=words;malformed[3]=UInt64(UInt32.max)+1
        assert(DiceDeviceNotification.decode(malformed)==nil)
        malformed=words;malformed[0]=0
        assert(DiceDeviceNotification.decode(malformed)==nil)

        var raw = Data(repeating: 0, count: 80)
        // Separate mute/dim words, paired inverted volume bytes.
        raw.replaceSubrange(0..<4, with: [0, 0, 0, 1])
        raw.replaceSubrange(4..<8, with: [0, 0, 0, 0])
        raw.replaceSubrange(8..<12, with: [0xab, 0xcd, 0x7f, 0x00])
        raw.replaceSubrange(0x1c..<0x20, with: [0xde, 0xad, 0xbe, 0x09])
        raw.replaceSubrange(0x30..<0x34, with: [0x80, 0, 0x10, 0x04])
        let state = try SaffireOutputState(raw)
        assert(state.mute && !state.dim)
        assert(state.level(0) == 127 && state.level(1) == 0)
        assert(!state.muted(0) && state.muted(1))
        assert(state.assigned(2, dim: false) && state.assigned(2, dim: true))
        let input = Data([0x80, 0x02, 0x40, 0, 0x80, 0, 0x40, 1])
        func change(_ edit: SaffireEdit, _ offset: Int, _ value: UInt32, _ notice: UInt32) throws {
            let c = try edit.applicationChange(output: raw, input: input)!
            assert(c.offset == offset && c.value == value && c.notice == notice,
                   "Wrong register, value or software notice")
        }
        try change(.level(0, 27), 0x14, 0xabcd7f64, 1)
        try change(.level(1, 127), 0x14, 0xabcd0000, 1)
        try change(.mute(0, true), 0x28, 0xdeadbe0d, 1)
        try change(.mute(1, false), 0x28, 0xdeadbe01, 1)
        try change(.masterDim(true), 0x10, 1, 2)
        try change(.masterMute(false), 0x0c, 0, 2)
        try change(.assignMute(2, false), 0x3c, 0x80001000, 3)
        try change(.assignDim(2, false), 0x3c, 0x80000004, 3)
        try change(.instrument(0, true), 0x58, 0x80024002, 4)
        try change(.instrument(1, false), 0x58, 0x80004000, 4)
        try change(.sensitiveLine(1, true), 0x5c, 0x80014001, 4)
        try change(.sensitiveLine(0, false), 0x5c, 0x80004000, 4)
        for count in [0, 4, 79, 81] {
            do { _ = try SaffireOutputState(Data(repeating: 0, count: count)); fatalError("Accepted short state") }
            catch is SaffireMixerError {}
        }
        for edit in [SaffireEdit.level(-1, 10), .level(6, 10), .level(0, 128), .instrument(2, true)] {
            do { _ = try edit.applicationChange(output: raw, input: input); fatalError("Accepted invalid edit") }
            catch is SaffireMixerError {}
        }
        assert(SaffireLabels.sources.first(where: { $0.1 == "DAW 1" })?.0 == 0xb0)
        assert(SaffireLabels.sources.first(where: { $0.1 == "ADAT 1" })?.0 == 0x10)
        assert(SaffireWire.bytes(0x80010001) == Data([0x80, 1, 0, 1]))
        var pending = SaffireEditQueue()
        pending.enqueue(.level(2, 10))
        pending.enqueue(.mute(3, true))
        pending.enqueue(.level(2, 20))
        assert(pending.waiting.count == 2)
        if case .level(2, 20)? = pending.pop() {} else { fatalError("Did not coalesce slider changes") }
        if case .mute(3, true)? = pending.pop() {} else { fatalError("Lost unrelated change") }
        assert(pending.pop() == nil)
        let expected = Data([0x1b, 0x16, 0, 0])
        let normalized = Data([0x1b, 0, 0, 0])
        assert(SaffireEdit.level(2, 127).readbackMatches(expected: expected, actual: normalized))
        assert(SaffireEdit.level(2, 120).readbackMatches(
            expected: Data([0x1b, 0, 0, 7]), actual: Data([0x1b, 7, 0, 7])))
        assert(!SaffireEdit.level(2, 127).readbackMatches(expected: expected, actual: Data([0x1b, 0, 0, 1])))
        assert(!SaffireEdit.level(2, 127).readbackMatches(expected: expected, actual: Data([0x1b, 0, 1, 0])))
        assert(!SaffireEdit.gain(0, 0, 16).readbackMatches(expected: Data([0, 0, 0, 16]), actual: Data([0, 0, 0, 0])))
        print("Mixer wire fixtures passed: endian order, pairing, reserved bits, notices, bounds and source IDs.")
    }
}
