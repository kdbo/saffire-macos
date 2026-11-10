// Saffire Pro 40 TCD3070 (DICE III) mixer state through DCP commands.
// The TCD3070 has no EAP extension space. The driver owns its DCP mailbox
// and runs each command; this file builds payloads and decodes replies.
// Every write is read back from the device before it is published, as on
// the EAP models. Payload layouts: Saffire MixControl 3.9.3168
// eap_impl_dice3_pro40 (setAppSpaceItem @0x1000599a0, write_router
// @0x10005a99c, set_mixer_coeffs @0x1000e7b5a, set_router @0x1000e8436).
import Foundation

/// Values last written per mixer cell during one live fader session.
final class SaffireDcpLiveMirror: @unchecked Sendable {
    private let lock = NSLock()
    private var written: [Int: UInt16] = [:]
    func record(_ offset: Int, _ value: UInt16) { lock.lock(); written[offset] = value; lock.unlock() }
    /// The written value when the device holds exactly its 13-bit form.
    func reported(_ offset: Int, device value: UInt16) -> UInt16 {
        lock.lock(); defer { lock.unlock() }
        guard let last = written[offset],
              SaffireDcp.quantizedGain(last, fractionBits: SaffireDcp.fractionBits) == value else { return value }
        return last
    }
}

struct SaffireDcpRouterTable: Equatable {
    var buffer: UInt8
    /// Raw DICE III entries for the whole buffer; zero marks an unused slot.
    var entries: [UInt32]
}

extension ASFWDriverConnector {
    func readSaffireMixerDcp(_ device: FWDeviceInfo, model: SaffireHardwareModel,
                             routingContext: SaffireMixerSnapshot? = nil) throws -> SaffireMixerSnapshot {
        let global = try readSaffireGlobal(device)
        guard let bank = SaffireRateBank(rateIndex: global.sourceLocked ? global.nominalRateIndex : global.clockRateIndex),
              model.supports(bank) else {
            throw SaffireMixerError.unavailable("This mixer requires a 44.1, 48, 88.2 or 96 kHz clock.")
        }
        guard let info = SaffireDcp.MixerInfo(payload: try dcpCommand(device, category: SaffireDcp.Category.mixer,
                                                                     command: SaffireDcp.Command.info)),
              info.inputs == 18, (1...16).contains(info.outputs) else {
            throw SaffireMixerError.unavailable("Unexpected mixer capabilities for the connected Focusrite Saffire Audio Interface.")
        }
        let table = try readSaffireDcpRouterTable(device, bank: bank)
        let routes = try SaffireDcp.routes(fromRouterReply: table.entries.reduce(into: Data()) { $0 += SaffireWire.bytes($1) })
        guard SaffireWire.word(routes, 0) > 0 else { throw SaffireMixerError.unavailable("Invalid active route count.") }
        var caps = DiceEapCaps()
        caps.routerExposed = true
        caps.routerMaxEntries = UInt16(SaffireWire.word(routes, 0))
        caps.mixerExposed = true
        // Coefficient writes assume the verified scale; any other is shown read-only.
        caps.mixerReadOnly = info.fractionBits != SaffireDcp.fractionBits
        caps.mixerInputCount = UInt8(info.inputs)
        caps.mixerOutputCount = UInt8(model.mixCount(bank: bank, advertised: info.outputs))
        caps.storageAvailable = true
        caps.peakAvailable = true
        if let cached = routingContext {
            guard cached.device.guid == device.guid, cached.device.generation == device.generation,
                  cached.device.modelId == device.modelId, cached.rateBank == bank,
                  cached.caps.mixerOutputCount == caps.mixerOutputCount else {
                throw SaffireMixerError.unavailable("Device or sample rate changed before PFL routing. Refresh and retry.")
            }
        }
        let outputs = try SaffireOutputState(readSaffireDcpAppSpace(device, offset: model.outputBase, count: 80),
                                             channelCount: model.analogOutputs)
        var mixer = Data(count: 4)
        if let cached = routingContext {
            mixer = cached.mixer
        } else {
            for output in 0..<info.outputs {
                mixer += try readSaffireDcpMixerRow(device, output: output, fractionBits: info.fractionBits)
            }
        }
        return SaffireMixerSnapshot(device: device, sections: DiceSectionTable(names: [], sections: []),
                                    caps: caps, global: global, outputs: outputs,
                                    inputs: routingContext?.inputs ?? Data(repeating: 0, count: 8),
                                    routes: routes, mixer: mixer,
                                    panelConfiguration: model.configuration(bank: bank, mixCount: Int(caps.mixerOutputCount), routes: routes),
                                    dcpRouterSlots: SaffireDcp.routeSlots(table.entries))
    }

    /// Peaks of the router slots that hold the snapshot's routes. A short
    /// timeout: a missed meter frame is cheaper than a stalled fader.
    func readSaffireDcpMeters(_ snapshot: SaffireMixerSnapshot, slots: [Int]) throws -> SaffireMeterLevels {
        guard let last = slots.last else { throw SaffireMixerError.unavailable("Device meters are unavailable.") }
        var peaks: [UInt32] = []
        for start in stride(from: 0, through: last, by: SaffireDcp.routerChunk) {
            let count = min(SaffireDcp.routerChunk, last + 1 - start)
            let reply = try dcpCommand(snapshot.device, category: SaffireDcp.Category.peaks, command: SaffireDcp.Command.get,
                                       payload: SaffireDcp.peaksGet(start: start, count: count), timeout: 0.5)
            guard reply.count >= count * 4 else { throw SaffireMixerError.unavailable("Short TCD3070 meter read.") }
            peaks += (0..<count).map { SaffireWire.word(reply, $0 * 4) }
        }
        return SaffireMeterLevels.decode(peaks: SaffireDcp.eapPeaks(slotPeaks: peaks, slots: slots, routes: snapshot.routes),
                                         routes: snapshot.routes)
    }

    func readSaffireDcpAppSpace(_ device: FWDeviceInfo, offset: Int, count: Int) throws -> Data {
        let reply = try dcpCommand(device, category: SaffireDcp.Category.appSpace, command: SaffireDcp.Command.appSpaceRead,
                                   payload: SaffireDcp.appSpaceRead(offset: offset, length: count))
        guard reply.count >= count else { throw SaffireMixerError.unavailable("Short TCD3070 application read.") }
        return reply.prefix(count)
    }

    /// The whole router buffer of the current rate band, unused slots included.
    func readSaffireDcpRouterTable(_ device: FWDeviceInfo, bank: SaffireRateBank) throws -> SaffireDcpRouterTable {
        guard let buffer = SaffireDcp.routerBuffer(bank),
              let capacity = SaffireDcp.routerCapacity(info: try dcpCommand(device, category: SaffireDcp.Category.router,
                                                                           command: SaffireDcp.Command.info),
                                                       buffer: buffer) else {
            throw SaffireMixerError.unavailable("Invalid TCD3070 router information.")
        }
        var entries: [UInt32] = []
        for start in stride(from: 0, to: capacity, by: SaffireDcp.routerChunk) {
            let count = min(SaffireDcp.routerChunk, capacity - start)
            let reply = try dcpCommand(device, category: SaffireDcp.Category.router, command: SaffireDcp.Command.get,
                                       payload: SaffireDcp.routerGet(start: start, count: count, buffer: buffer))
            guard reply.count >= count * 4 else { throw SaffireMixerError.unavailable("Short TCD3070 router read.") }
            entries += (0..<count).map { SaffireWire.word(reply, $0 * 4) }
        }
        return SaffireDcpRouterTable(buffer: buffer, entries: entries)
    }

    /// One mix output's 18 coefficients as snapshot mixer words.
    func readSaffireDcpMixerRow(_ device: FWDeviceInfo, output: Int,
                                fractionBits: Int = SaffireDcp.fractionBits) throws -> Data {
        let reply = try dcpCommand(device, category: SaffireDcp.Category.mixer, command: SaffireDcp.Command.get,
                                   payload: SaffireDcp.mixerGet(output: output, firstInput: 0, count: 18))
        return try SaffireDcp.mixerRow(fromReply: reply, inputs: 18, fractionBits: fractionBits)
    }

    // MARK: - Writes

    func changeSaffireMixerDcp(_ edit: SaffireEdit, guid: UInt64, before snapshot: SaffireMixerSnapshot,
                               model: SaffireHardwareModel, restoringSnapshot: Bool,
                               pflRouting: Bool) throws -> SaffireMixerSnapshot {
        var before = snapshot
        let device = before.device
        if let target = try edit.applicationChange(output: before.outputs.raw, input: before.inputs,
                                                   outputCount: before.outputs.channelCount) {
            // Fresh word first, so bits other controls own are preserved.
            let physical = try model.physicalOffset(target.offset, edit: edit)
            guard target.offset >= 0x0c, target.offset - 0x0c + 4 <= before.outputs.raw.count else {
                throw SaffireMixerError.unavailable("This control is not available on the connected interface.")
            }
            let current = try readSaffireDcpAppSpace(device, offset: physical, count: 4)
            var raw = before.outputs.raw
            raw.replaceSubrange(target.offset - 0x0c..<target.offset - 0x0c + 4, with: current)
            before.outputs = try SaffireOutputState(raw, channelCount: before.outputs.channelCount)
            guard let change = try edit.applicationChange(output: before.outputs.raw, input: before.inputs,
                                                          outputCount: before.outputs.channelCount) else {
                throw SaffireMixerError.unavailable("Invalid application change.")
            }
            let offset = try model.physicalOffset(change.offset, edit: edit)
            _ = try dcpCommand(device, category: SaffireDcp.Category.appSpace, command: SaffireDcp.Command.appSpaceWrite,
                               payload: SaffireDcp.appSpaceWrite(offset: offset, value: change.value))
            // The Pro 40 notice register (item 0x1a) is a NOTIFY on DICE III.
            _ = try dcpCommand(device, category: SaffireDcp.Category.appSpace, command: SaffireDcp.Command.appSpaceNotify,
                               payload: SaffireDcp.appSpaceNotify(change.notice))
            let actual = try readSaffireDcpAppSpace(device, offset: offset, count: 4)
            guard edit.readbackMatches(expected: SaffireWire.bytes(change.value), actual: actual,
                                       outputCount: before.outputs.channelCount) else {
                throw SaffireMixerError.unavailable(String(format: "Device readback mismatch at application + 0x%X. ", offset)
                    + "Control: \(String(describing: edit)). Refresh before retrying.")
            }
            raw = before.outputs.raw
            raw.replaceSubrange(offset - model.outputBase..<offset - model.outputBase + 4, with: actual)
            before.outputs = try SaffireOutputState(raw, channelCount: before.outputs.channelCount)
            return before
        }
        switch edit {
        case .gain(let output, let input, let value):
            return try changeSaffireDcpGains([.init(output: output, input: input, value: value)], snapshot: before)
        case .matrix(_, let cells):
            return try changeSaffireDcpGains(cells, snapshot: before)
        case .route, .routes:
            return try changeSaffireDcpRoutes(edit.routingChanges ?? [], guid: guid, before: before,
                                              restoringSnapshot: restoringSnapshot, pflRouting: pflRouting)
        default:
            throw SaffireMixerError.unavailable("This control is not available on the Saffire Pro 40 (TCD3070).")
        }
    }

    /// Writes runs of adjacent inputs per mix output, then reads each touched
    /// row back. Published values are what the device holds (13-bit scale).
    func changeSaffireDcpGains(_ cells: [SaffireGainChange], snapshot: SaffireMixerSnapshot) throws -> SaffireMixerSnapshot {
        try SaffireGainChange.validate(cells)
        guard !snapshot.caps.mixerReadOnly, cells.allSatisfy({ $0.output < Int(snapshot.caps.mixerOutputCount) }) else {
            throw SaffireMixerError.unavailable("The device mixer is read-only.")
        }
        var result = snapshot
        for (output, row) in Dictionary(grouping: cells, by: \.output).sorted(by: { $0.key < $1.key }) {
            try writeSaffireDcpRow(snapshot.device, output: output, values: row.map { ($0.input, $0.value) })
            let actual = try readSaffireDcpMixerRow(snapshot.device, output: output)
            for cell in row where UInt16(truncatingIfNeeded: SaffireWire.word(actual, cell.input * 4)) !=
                SaffireDcp.quantizedGain(cell.value, fractionBits: SaffireDcp.fractionBits) {
                throw SaffireMixerError.unavailable("Mixer readback mismatch. Some changes may have applied; refresh before retrying.")
            }
            let start = 4 + output * 18 * 4
            result.mixer.replaceSubrange(start..<start + actual.count, with: actual)
        }
        return result
    }

    private func writeSaffireDcpRow(_ device: FWDeviceInfo, output: Int, values: [(input: Int, value: UInt16)]) throws {
        var runs: [[(input: Int, value: UInt16)]] = []
        for cell in values.sorted(by: { $0.input < $1.input }) {
            if let last = runs.last?.last, last.input + 1 == cell.input { runs[runs.count - 1].append(cell) }
            else { runs.append([cell]) }
        }
        for run in runs {
            let set = SaffireDcp.mixerSet(output: output, firstInput: run[0].input, coefficients: run.map {
                SaffireDcp.deviceGain($0.value, fractionBits: SaffireDcp.fractionBits)
            })
            _ = try dcpCommand(device, category: SaffireDcp.Category.mixer, command: SaffireDcp.Command.set,
                               payload: set.payload, length: set.length)
        }
    }

    /// Live fader I/O over the EAP mixer byte layout the live writer uses. A
    /// device value that is exactly the 13-bit form of the value last written
    /// to that cell reads back as the written value, so the writer's exact
    /// readback still detects any other change.
    func saffireDcpLiveGainIO(_ device: FWDeviceInfo) -> (read: @Sendable (Range<Int>) throws -> Data,
                                                         write: @Sendable (Range<Int>, Data) throws -> Void) {
        let mirror = SaffireDcpLiveMirror()
        @Sendable func cell(_ offset: Int) -> (output: Int, input: Int) { ((offset - 4) / 4 / 18, (offset - 4) / 4 % 18) }
        let read: @Sendable (Range<Int>) throws -> Data = { range in
            guard range.lowerBound >= 4, (range.lowerBound - 4) % 4 == 0, range.count % 4 == 0 else {
                throw SaffireMixerError.unavailable("Live mixer read exceeds the section.")
            }
            var rows: [Int: Data] = [:]
            var data = Data()
            for offset in stride(from: range.lowerBound, to: range.upperBound, by: 4) {
                let (output, input) = cell(offset)
                let row = try rows[output] ?? self.readSaffireDcpMixerRow(device, output: output)
                rows[output] = row
                let value = mirror.reported(offset, device: UInt16(truncatingIfNeeded: SaffireWire.word(row, input * 4)))
                data += SaffireWire.bytes(UInt32(value))
            }
            return data
        }
        let write: @Sendable (Range<Int>, Data) throws -> Void = { range, data in
            var rows: [Int: [(input: Int, value: UInt16)]] = [:]
            for (index, offset) in stride(from: range.lowerBound, to: range.upperBound, by: 4).enumerated() {
                let (output, input) = cell(offset)
                let value = UInt16(truncatingIfNeeded: SaffireWire.word(data, index * 4))
                rows[output, default: []].append((input, value))
                mirror.record(offset, value)
            }
            for (output, values) in rows.sorted(by: { $0.key < $1.key }) {
                try self.writeSaffireDcpRow(device, output: output, values: values)
            }
        }
        return (read, write)
    }

    /// Patches the sources of the requested destinations in the device's own
    /// router buffer (slot order and unused slots preserved), writes the whole
    /// buffer as MixControl does, and reads it back.
    private func changeSaffireDcpRoutes(_ changes: [SaffireRouteChange], guid: UInt64, before: SaffireMixerSnapshot,
                                        restoringSnapshot: Bool, pflRouting: Bool) throws -> SaffireMixerSnapshot {
        guard before.canRoute, let bank = before.rateBank else {
            throw SaffireMixerError.unavailable("Output routing is unavailable, read-only, or the selection is invalid. Refresh and retry.")
        }
        var validation = before
        try validation.preview(.routes(changes), restoringSnapshot: restoringSnapshot)
        let device = before.device
        var table = try readSaffireDcpRouterTable(device, bank: bank)
        let current = try SaffireDcp.routes(fromRouterReply: table.entries.reduce(into: Data()) { $0 += SaffireWire.bytes($1) })
        guard current == before.routes else {
            throw SaffireMixerError.unavailable("Device state changed while preparing routing. Refresh and retry.")
        }
        for change in changes {
            let matches = table.entries.indices.filter { index in
                table.entries[index] != 0 && SaffireDcp.jrEntry(table.entries[index]).map { UInt8($0 & 0xff) } == change.destination
            }
            guard matches.count == 1, let index = matches.first,
                  let jr = SaffireDcp.jrEntry(table.entries[index]),
                  let entry = SaffireDcp.dcpEntry(UInt32(change.source) << 8 | (jr & 0xff)) else {
                throw SaffireMixerError.unavailable("The destination does not have one unambiguous route.")
            }
            table.entries[index] = entry
        }
        _ = try dcpCommand(device, category: SaffireDcp.Category.router, command: SaffireDcp.Command.set,
                           payload: SaffireDcp.routerSet(start: 0, buffer: table.buffer, entries: table.entries))
        let actual = try readSaffireDcpRouterTable(device, bank: bank)
        guard actual == table else {
            throw SaffireMixerError.unavailable("Routing readback mismatch. Some changes may have applied; refresh before retrying.")
        }
        if pflRouting { return try readSaffireMixer(guid: guid, routingContext: before) }
        return try readSaffireMixer(guid: guid)
    }

    /// MixControl's DICE III storeToFlash: notice 5.
    func saveSaffireDcpToDevice(_ state: SaffireMixerSnapshot) throws {
        guard state.caps.storageAvailable else {
            throw SaffireMixerError.unavailable("Device does not advertise permanent storage.")
        }
        _ = try dcpCommand(state.device, category: SaffireDcp.Category.appSpace, command: SaffireDcp.Command.appSpaceNotify,
                           payload: SaffireDcp.appSpaceNotify(SaffireDcp.saveNotice), timeout: 10)
    }
}
