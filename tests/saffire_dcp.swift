import Foundation

// Minimal stand-ins for the register model, as in saffire_mixer_wire.swift.
struct FWDeviceInfo { var modelId: UInt32 = 222 }
struct DiceSectionTable {}
struct DiceEapCaps { var routerExposed = true; var routerReadOnly = false; var mixerOutputCount: UInt8 = 16 }
struct DiceGlobal { var enable: UInt32 = 0; var sourceLocked = true; var nominalRateIndex: UInt32 = 2; var clockRateIndex: UInt32 = 2 }

// Vectors from a Saffire Pro 40 TCD3070 (2026-11-10, ASFW MCP session):
// payloads the device accepted and replies it returned.
@main struct SaffireDcpTests {
    static var assertions = 0
    static func check(_ condition: @autoclosure () -> Bool, _ message: String) {
        assertions += 1
        precondition(condition(), message)
    }
    static func hex(_ quadlets: [UInt32]) -> Data {
        quadlets.reduce(into: Data()) { $0 += SaffireWire.bytes($1) }
    }
    static func main() throws {
        // Payload structs are little-endian inside big-endian quadlets.
        check(SaffireDcp.routerGet(start: 0, count: 64, buffer: 0) == hex([0x0040_0000]), "Router get {0, 64} must match the accepted frame")
        check(SaffireDcp.routerGet(start: 64, count: 10, buffer: 0) == hex([0x000a_0040]), "Router get {64, 10} must match the accepted frame")
        check(SaffireDcp.routerGet(start: 0, count: 64, buffer: 1) == hex([0x0140_0000]), "The buffer byte follows the count")
        check(SaffireDcp.routerBuffer(.low) == 0 && SaffireDcp.routerBuffer(.mid) == 1, "Router buffer per rate band")
        let routerInfo = hex([0x0042_004a, 0, 3])
        check(SaffireDcp.routerCapacity(info: routerInfo, buffer: 0) == 74 && SaffireDcp.routerCapacity(info: routerInfo, buffer: 1) == 66 &&
              SaffireDcp.routerCapacity(info: routerInfo, buffer: 2) == nil, "Router capacity per buffer")
        check(SaffireDcp.routerSet(start: 0, buffer: 1, entries: [0x0008_0400]) == hex([0x0001_0000, 0x0008_0400]),
              "Router set is {start, buffer, 0} and the entries")
        check(SaffireDcp.appSpaceWrite(offset: 0x14, value: 0x1a1a_2020) == hex([0x14, 4, 0x1a1a_2020]), "Application write is {offset, 4, value}")
        check(SaffireDcp.appSpaceNotify(SaffireDcp.saveNotice) == hex([5]), "Save is notice 5")
        let mixerSet = SaffireDcp.mixerSet(output: 1, firstInput: 2, coefficients: [8192, -1])
        check(mixerSet.payload == hex([0x2000_0201, 0x0000_ffff]) && mixerSet.length == 6, "Mixer set is 2 + 2n bytes, padded on the wire")
        check(SaffireDcp.deviceGain(16384, fractionBits: 13) == 8192 && SaffireDcp.deviceGain(65535, fractionBits: 13) == 32767,
              "UI gains scale to the device without overflow")
        check(SaffireDcp.quantizedGain(101, fractionBits: 13) == 100, "Odd UI gains read back one lower")
        check(SaffireDcp.appSpaceRead(offset: 0x0c, length: 80) == hex([0x0000_000c, 0x0000_0050]), "u32 fields are plain big-endian quadlets")
        check(SaffireDcp.mixerGet(output: 1, firstInput: 0, count: 18) == hex([0x0012_0001]), "Mixer get is {output, first input, u16 count}")
        check(SaffireDcp.native(SaffireDcp.wire([1, 2, 3])) == [1, 2, 3, 0], "Wire conversion pads to whole quadlets")
        check(SaffireDcp.peaksGet(start: 64, count: 10) == hex([0x000a_0040, 0]), "Peak get is {u16 start, u16 count, u32 flag 0}")
        // Peaks are per router slot; routes skip unused slots.
        let slots = SaffireDcp.routeSlots([0x0008_0400, 0, 0x0018_0408])
        check(slots == [0, 2], "Route slots skip unused entries")
        let peakWords = SaffireDcp.eapPeaks(slotPeaks: [0x123, 0x7ff, 0x2000], slots: slots, routes: hex([2, 0x50b0, 0x00b8]))
        check(peakWords == hex([0x0123_50b0, 0x0fff_00b8]), "Peaks move to the EAP peak bits of their route, clamped to 12 bits")
        check(SaffireDcp.eapPeaks(slotPeaks: [1], slots: slots, routes: hex([2, 0x50b0, 0x00b8])) == hex([0x0001_50b0, 0x0000_00b8]),
              "A slot beyond the reply reads as silent")

        guard let info = SaffireDcp.MixerInfo(payload: hex([0x0d10_1210, 0x0000_0007])) else {
            preconditionFailure("Mixer info must decode")
        }
        check(info.outputs == 16 && info.inputs == 18 && info.fractionBits == 13, "TCD3070 mixer is 18 x 16 with 13 fraction bits")
        check(SaffireDcp.MixerInfo(payload: hex([0x0010_1210])) == nil, "Zero fraction bits are rejected")

        check(SaffireDcp.uiGain(8192, fractionBits: 13) == 16384, "Device unity maps to UI unity")
        check(SaffireDcp.uiGain(-1, fractionBits: 13) == 0 && SaffireDcp.uiGain(0, fractionBits: 13) == 0, "Non-positive gains are silent")
        check(SaffireDcp.uiGain(32767, fractionBits: 13) == 65534, "Maximum device gain stays in range")
        let row = try SaffireDcp.mixerRow(fromReply: hex([0x0000_2000, 0x1000_0000] + Array(repeating: 0, count: 7)),
                                          inputs: 18, fractionBits: 13)
        check(row.count == 72 && SaffireWire.word(row, 0) == 16384 && SaffireWire.word(row, 4) == 0 &&
              SaffireWire.word(row, 8) == 0 && SaffireWire.word(row, 12) == 8192, "Mixer rows decode little-endian int16 pairs")

        // Router table read from the device (entries 0-63; 60-63 unused).
        let table: [UInt32] = [
            0x00080400, 0x00081401, 0x00082402, 0x00083403, 0x00084404, 0x00085405, 0x00086406, 0x00087407,
            0x00180408, 0x00181409, 0x0020040a, 0x0020140b, 0x0020240c, 0x0020340d, 0x0020440e, 0x0020540f,
            0x00206410, 0x00207411, 0x00200088, 0x00201089, 0x00202086, 0x00203087, 0x00204084, 0x00205085,
            0x00206082, 0x00207083, 0x00000080, 0x00000081, 0x00000180, 0x00000181, 0x00000200, 0x00000201,
            0x00000202, 0x00000203, 0x00000204, 0x00000205, 0x00000206, 0x00000207, 0x00000412, 0x00000413,
            0x00080300, 0x00081301, 0x00082302, 0x00083303, 0x00084304, 0x00085305, 0x00086306, 0x00087307,
            0x00000308, 0x00000309, 0x0000030a, 0x0000030b, 0x0000030c, 0x0000030d, 0x0000030e, 0x0000030f,
            0x00400310, 0x00401311, 0x00300000, 0x00301000, 0, 0, 0, 0]
        let routes = try SaffireDcp.routes(fromRouterReply: hex(table))
        check(SaffireWire.word(routes, 0) == 60, "Unused all-zero slots are dropped")
        // Analog 1-8, S/PDIF, ADAT 1-8 -> ToHost 1-18; ADAT 1-8 -> Monitor 1/2, Line 3-8;
        // Line 9/10, S/PDIF, ADAT and loopback off; Analog 1-8 -> Mix 1-8, Mix 9-16 off;
        // DAW 1/2 -> Mix 17/18; Mix 1/2 -> mute destination.
        let expected: [UInt32] = [
            0x50b0, 0x51b1, 0x52b2, 0x53b3, 0x54b4, 0x55b5, 0x56b6, 0x57b7, 0x00b8, 0x01b9,
            0x10ba, 0x11bb, 0x12bc, 0x13bd, 0x14be, 0x15bf, 0x16c0, 0x17c1, 0x1040, 0x1141,
            0x1250, 0x1351, 0x1452, 0x1553, 0x1654, 0x1755, 0xf056, 0xf057, 0xf000, 0xf001,
            0xf010, 0xf011, 0xf012, 0xf013, 0xf014, 0xf015, 0xf016, 0xf017, 0xf0c2, 0xf0c3,
            0x5020, 0x5121, 0x5222, 0x5323, 0x5424, 0x5525, 0x5626, 0x5727, 0xf028, 0xf029,
            0xf02a, 0xf02b, 0xf02c, 0xf02d, 0xf02e, 0xf02f, 0xb030, 0xb131, 0x20f0, 0x21f0]
        check((0..<60).map { SaffireWire.word(routes, 4 + $0 * 4) } == expected, "Router entries translate to the DICE JR codes")

        check(table.prefix(60).allSatisfy { SaffireDcp.jrEntry($0).flatMap(SaffireDcp.dcpEntry) == $0 },
              "Every hardware entry survives the JR round trip")
        check(SaffireDcp.dcpEntry(0x0060) == nil && SaffireDcp.dcpEntry(0xf1b0) == nil,
              "Unknown destinations and non-zero mute channels are rejected")
        check(SaffireDcp.jrEntry(0x0100_0000) == nil, "Bits above the source block are rejected")
        check(SaffireDcp.jrEntry(0x0028_0400) == nil, "Unknown source blocks are rejected")
        var rejected = false
        do { _ = try SaffireDcp.routes(fromRouterReply: hex([0x0000_0500])) } catch { rejected = true }
        check(rejected, "An untranslatable entry fails the read")
        print("SaffireDcpTests: \(assertions) assertions passed")
    }
}
