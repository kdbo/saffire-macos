// Model-aware Saffire EAP transactions. Only Pro 24 is hardware-verified.
// Behavioral references (ALSA 7654d40):
// focusrite/spro24.rs:191-210; focusrite.rs:275-325,485-525;
// tcat/extension/{router_section,cmd_section,mixer_section}.rs.
// Normal edits are temporary; only saveSaffireToDevice explicitly stores flash.
import Foundation

extension ASFWDriverConnector {
    // ALSA tcat/extension/cmd_section.rs: StoreConfigToFlash = 5;
    // FFADO SaffirePro24::~SaffirePro24 uses the same EAP store operation.
    func saveSaffireToDevice(guid: UInt64) throws {
        let state = try readSaffireMixer(guid: guid)
        if SaffireHardwareModel.find(state.device.modelId)?.usesDCP == true {
            try saveSaffireDcpToDevice(state)
            return
        }
        guard state.caps.storageAvailable, let cmd = state.sections["cmd"], cmd.byteSize >= 8 else {
            throw SaffireMixerError.unavailable("Device does not advertise permanent storage.")
        }
        let before = try saffireRead(state.device, offset: cmd.byteOffset, count: 8)
        guard SaffireWire.word(before, 0) & 0x80000000 == 0 else {
            throw SaffireMixerError.unavailable("Device command busy. Wait before saving.")
        }
        try saffireWrite(state, section: "cmd", offset: 0, data: SaffireWire.bytes(0x80000005))
        for _ in 0..<100 {
            Thread.sleep(forTimeInterval: 0.05)
            let result = try saffireRead(state.device, offset: cmd.byteOffset, count: 8)
            if SaffireWire.word(result, 0) & 0x80000000 == 0 {
                guard SaffireWire.word(result, 0) & 0xffff == 5,
                      SaffireWire.word(result, 4) == 0 else {
                    throw SaffireMixerError.unavailable("Device did not confirm saving to flash.")
                }
                return
            }
        }
        throw SaffireMixerError.unavailable("Save confirmation timed out; the result is unknown. Do not immediately retry.")
    }

    private func saffireDevice(_ guid: UInt64? = nil) throws -> FWDeviceInfo {
        let discovered = getDiscoveredDevices(reportActivity: false) ?? []
        let candidates = discovered.filter {
            $0.vendorId == 0x00130e && SaffireHardwareModel.find($0.modelId) != nil && (guid == nil || $0.guid == guid)
        }
        guard candidates.count == 1, let device = candidates.first else {
            if candidates.isEmpty && discovered.contains(where: {
                $0.vendorId == 0x00130e && (guid == nil || $0.guid == guid)
            }) {
                throw SaffireMixerError.unavailable("Mixer controls for the connected Focusrite Saffire model are not available yet.")
            }
            throw SaffireMixerError.unavailable(candidates.count > 1 ? "Select a Saffire device before opening its controls." : "Connect a supported Focusrite Saffire interface, then Refresh.")
        }
        return device
    }
    private func saffireCheck(_ device: FWDeviceInfo) throws {
        let now = try saffireDevice(device.guid)
        guard now.nodeId == device.nodeId, now.generation == device.generation else {
            throw SaffireMixerError.unavailable("The FireWire connection changed. Refresh before retrying.")
        }
    }
    func saffireRead(_ device: FWDeviceInfo, base: UInt64 = DiceWire.extensionBase,
                             offset: Int, count: Int) throws -> Data {
        try saffireCheck(device)
        guard let data = readDiceBlock(node: 0xffc0 | UInt16(device.nodeId),
                                      base: base, offset: offset, length: count, pollInterval: 0.001,
                                      reportActivity: false),
              data.count == count else {
            throw SaffireMixerError.unavailable("Could not read mixer settings. Refresh to retry.")
        }
        try saffireCheck(device)
        return data
    }
    func readSaffireGlobal(_ device: FWDeviceInfo) throws -> DiceGlobal {
        let generalData = try saffireRead(device, base: DiceWire.generalBase, offset: 0, count: 40)
        guard let general = DiceSectionTable.decode(generalData, names: DiceSectionTable.generalNames),
              let globalSection = general["global"], globalSection.byteSize >= 0x60 else {
            throw SaffireMixerError.unavailable("Cannot determine the device clock.")
        }
        let globalData = try saffireRead(device, base: DiceWire.generalBase,
                                        offset: globalSection.byteOffset, count: 0x60)
        return DiceGlobal.decode(globalData, size: 0x60)
    }
    func readSaffireMixer(guid: UInt64? = nil, routingContext: SaffireMixerSnapshot? = nil) throws -> SaffireMixerSnapshot {
        let device = try saffireDevice(guid)
        guard let model = SaffireHardwareModel.find(device.modelId) else { throw SaffireMixerError.unavailable("Unsupported Saffire model.") }
        if model.usesDCP { return try readSaffireMixerDcp(device, model: model, routingContext: routingContext) }
        let tableData = try saffireRead(device, offset: 0, count: 72)
        guard let table = DiceSectionTable.decode(tableData, names: DiceSectionTable.extensionNames) else {
            throw SaffireMixerError.unavailable("Invalid mixer section table.")
        }
        func section(_ name: String, count: Int, offset: Int = 0) throws -> Data {
            guard let s = table[name], s.isPresent, offset >= 0, s.byteSize >= offset + count else {
                throw SaffireMixerError.unavailable("Missing or short mixer section: " + name)
            }
            return try saffireRead(device, offset: s.byteOffset + offset, count: count)
        }
        let global = try readSaffireGlobal(device)
        guard let bank = SaffireRateBank(rateIndex: global.sourceLocked ? global.nominalRateIndex : global.clockRateIndex), model.supports(bank) else {
            throw SaffireMixerError.unavailable("This mixer requires a 44.1, 48, 88.2 or 96 kHz clock.")
        }
        guard var caps = DiceEapCaps.decode(try section("caps", count: 12)),
              caps.mixerExposed, caps.mixerInputCount == 18, (1...16).contains(Int(caps.mixerOutputCount)) else {
            throw SaffireMixerError.unavailable("Unexpected mixer capabilities for the connected Focusrite Saffire Audio Interface.")
        }
        let advertisedMixes = Int(caps.mixerOutputCount)
        caps.mixerOutputCount = UInt8(model.mixCount(bank: bank, advertised: advertisedMixes))
        // Read only the common output snapshot and separately the model's
        // supported preamp words. DSP/firmware regions are not interpreted.
        let outputs = try SaffireOutputState(section("application", count: 80, offset: model.outputBase), channelCount: model.analogOutputs)
        // PFL needs fresh routing, output assignment, capabilities and clock,
        // but does not change preamps, mixer coefficients or DSP settings.
        if let cached = routingContext {
            guard cached.device.guid == device.guid, cached.device.generation == device.generation,
                  cached.device.modelId == device.modelId, cached.rateBank == bank,
                  cached.sections.names == table.names,
                  cached.sections.sections.count == table.sections.count,
                  zip(cached.sections.sections, table.sections).allSatisfy({ pair in pair.0.offsetQuadlets == pair.1.offsetQuadlets && pair.0.sizeQuadlets == pair.1.sizeQuadlets }),
                  cached.caps.mixerOutputCount == caps.mixerOutputCount else {
                throw SaffireMixerError.unavailable("Device or sample rate changed before PFL routing. Refresh and retry.")
            }
        }
        let inputs = try routingContext?.inputs ?? model.inputBase.map { try section("application", count: 8, offset: $0) } ?? Data(repeating: 0, count: 8)
        guard let application = table["application"], application.byteSize >= model.noticeOffset + 4 else {
            throw SaffireMixerError.unavailable("Missing model-specific software notice register.")
        }
        let countData = try section("current_config", count: 4, offset: bank.currentConfigOffset)
        let count = Int(SaffireWire.word(countData, 0))
        guard count > 0, count <= 128, count <= Int(caps.routerMaxEntries) else {
            throw SaffireMixerError.unavailable("Invalid active route count.")
        }
        let routes = try section("current_config", count: 4 + count * 4, offset: bank.currentConfigOffset)
        let mixer = try routingContext?.mixer ?? section("mixer", count: 4 + 18 * advertisedMixes * 4)
        try saffireCheck(device)
        var result = SaffireMixerSnapshot(device: device, sections: table, caps: caps, global: global,
                                    outputs: outputs, inputs: inputs, routes: routes, mixer: mixer,
                                    panelConfiguration: model.configuration(bank: bank, mixCount: Int(caps.mixerOutputCount), routes: routes))
        if let routingContext { result.effectsHardware = routingContext.effectsHardware }
        else { result.effectsHardware = try readSaffireEffects(result) }
        return result
    }

    func readSaffireOutputs(_ state:SaffireMixerSnapshot) throws -> SaffireOutputState {
        if let model=SaffireHardwareModel.find(state.device.modelId),model.usesDCP {
            return try SaffireOutputState(readSaffireDcpAppSpace(state.device,offset:model.outputBase,count:80),channelCount:model.analogOutputs)
        }
        guard let model=SaffireHardwareModel.find(state.device.modelId),let application=state.sections["application"],
              model.outputBase+80<=application.byteSize else {
            throw SaffireMixerError.unavailable("Output state is unavailable for this interface.")
        }
        return try SaffireOutputState(saffireRead(state.device,offset:application.byteOffset+model.outputBase,count:80),channelCount:model.analogOutputs)
    }
    func saffireWrite(_ snapshot: SaffireMixerSnapshot, section: String,
                              offset: Int, data: Data, quadlet: Bool = false) throws {
        guard let s = snapshot.sections[section], offset >= 0,
              !data.isEmpty, data.count <= 516, offset + data.count <= s.byteSize else {
            throw SaffireMixerError.unavailable("Write falls outside the advertised mixer section.")
        }
        try saffireCheck(snapshot.device)
        let address = DiceWire.extensionBase + UInt64(s.byteOffset + offset)
        let node = UInt16(0xffc0) | UInt16(snapshot.device.nodeId)
        // EAP command registers use quadlet requests (FFADO writeReg and
        // ALSA TcatOperation::write). Other mixer writes retain the working
        // block path. The legacy selector forwards these big-endian bytes.
        let isCommand = section == "cmd"
        guard !isCommand || (offset == 0 && data.count == 4) else {
            throw SaffireMixerError.unavailable("Invalid EAP command write.")
        }
        let handle = (isCommand || quadlet)
            ? asyncWrite(destinationID: node, addressHigh: UInt16(address >> 32),
                         addressLow: UInt32(truncatingIfNeeded: address), payload: data, reportActivity: false)
            : asyncBlockWrite(destinationID: node, addressHigh: UInt16(address >> 32),
                              addressLow: UInt32(truncatingIfNeeded: address), payload: data, reportActivity: false)
        guard let handle else { throw SaffireMixerError.unavailable("Could not submit mixer change.") }
        guard let result = transactionCompletions.await(timeout: 2, { getTransactionResult(handle: handle) }) else {
            throw SaffireMixerError.unavailable("Mixer write timed out; its result is unknown. Refresh before retrying.")
        }
        guard result.status == 0, result.responseCode == 0 else {
            throw SaffireMixerError.unavailable(String(format: "Mixer write failed at %@ + 0x%X (0x%012llX, %@): 0x%08X / %u. Refresh before retrying.",
                                                       section, offset, address, isCommand ? "quadlet" : "block", result.status, result.responseCode))
        }
        try saffireCheck(snapshot.device)
    }

    func changeSaffireMixer(_ edit: SaffireEdit, guid: UInt64,
                           cached: SaffireMixerSnapshot? = nil, restoringSnapshot: Bool = false, pflRouting: Bool = false) throws -> SaffireMixerSnapshot {
        // Ordinary routing requires a full snapshot; PFL refreshes routing context only.
        // Simple controls reuse the
        // validated layout and refresh only the affected word before modifying it.
        var before: SaffireMixerSnapshot
        if let cached, !edit.isRoute, cached.device.guid == guid {
            try saffireCheck(cached.device)
            // EAP section addresses are cached for this device generation,
            // as in FFADO 2.5.0 dice_eap.cpp:112-136,1378-1391. Re-reading the
            // table on every fader sample adds a round trip before each gain.
            // Generation checks, fresh gain-word reads and readback stay intact.
            before = cached
        } else {
            before = try readSaffireMixer(guid: guid, routingContext: pflRouting ? cached : nil)
        }
        if let model = SaffireHardwareModel.find(before.device.modelId), model.usesDCP {
            return try changeSaffireMixerDcp(edit, guid: guid, before: before, model: model,
                                             restoringSnapshot: restoringSnapshot, pflRouting: pflRouting)
        }
        if case .effects(let change) = edit {
            return try changeSaffireEffects(change, snapshot: before)
        }
        if case .matrix(_, let cells) = edit {
            return try changeSaffireMatrix(cells, snapshot: before, restoringSnapshot: restoringSnapshot)
        }
        guard let model = SaffireHardwareModel.find(before.device.modelId) else { throw SaffireMixerError.unavailable("Unsupported Saffire model.") }
        var verifySection = ""
        var verifyOffset = 0
        var verifyData = Data()
        var stagedApplicationValue: Data?
        if let target = try edit.applicationChange(output: before.outputs.raw, input: before.inputs, outputCount: before.outputs.channelCount) {
            guard let application = before.sections["application"] else {
                throw SaffireMixerError.unavailable("Missing application section.")
            }
            let physicalOffset = try model.physicalOffset(target.offset, edit: edit)
            guard physicalOffset >= 0, physicalOffset + 4 <= application.byteSize else { throw SaffireMixerError.unavailable("Control exceeds the application section.") }
            let current = try saffireRead(before.device, offset: application.byteOffset + physicalOffset, count: 4)
            if target.offset >= 0x58 {
                before.inputs.replaceSubrange(target.offset - 0x58..<target.offset - 0x58 + 4, with: current)
            } else {
                var raw = before.outputs.raw
                raw.replaceSubrange(target.offset - 0x0c..<target.offset - 0x0c + 4, with: current)
                before.outputs = try SaffireOutputState(raw, channelCount: before.outputs.channelCount)
            }
            guard let change = try edit.applicationChange(output: before.outputs.raw, input: before.inputs, outputCount: before.outputs.channelCount) else {
                throw SaffireMixerError.unavailable("Invalid application change.")
            }
            verifySection = "application"; verifyOffset = try model.physicalOffset(change.offset, edit: edit)
            verifyData = SaffireWire.bytes(change.value)
            try saffireWrite(before, section: verifySection, offset: verifyOffset, data: verifyData)
            stagedApplicationValue = try saffireRead(before.device,
                offset: application.byteOffset + verifyOffset, count: 4)
            try saffireWrite(before, section: "application", offset: model.noticeOffset,
                             data: SaffireWire.bytes(change.notice))
        } else {
            switch edit {
            case .gain(let output, let input, let value):
                try before.validateReverbSends([.init(output:output,input:input,value:value)])
                guard !before.caps.mixerReadOnly, (0..<Int(before.caps.mixerOutputCount)).contains(output), (0..<18).contains(input) else {
                    throw SaffireMixerError.unavailable("This mixer gain cannot be changed.")
                }
                verifySection = "mixer"; verifyOffset = 4 + (output * 18 + input) * 4
                // Upper bits are reserved; preserve them.
                guard let mixer = before.sections["mixer"] else {
                    throw SaffireMixerError.unavailable("Missing mixer section.")
                }
                let current = try saffireRead(before.device, offset: mixer.byteOffset + verifyOffset, count: 4)
                let old = SaffireWire.word(current, 0)
                before.mixer.replaceSubrange(verifyOffset..<verifyOffset + 4, with: current)
                verifyData = SaffireWire.bytes((old & 0xffff0000) | UInt32(value))
                try saffireWrite(before, section: verifySection, offset: verifyOffset, data: verifyData)
            case .route, .routes:
                let changes = edit.routingChanges ?? []
                guard before.canRoute, let bank = before.rateBank,
                      let cmd = before.sections["cmd"], cmd.byteSize >= 8 else {
                    throw SaffireMixerError.unavailable("Output routing is unavailable, read-only, or the selection is invalid. Refresh and retry.")
                }
                var validation = before
                try validation.preview(.routes(changes),restoringSnapshot:restoringSnapshot)
                let command = try saffireRead(before.device, offset: cmd.byteOffset, count: 8)
                guard SaffireWire.word(command, 0) & 0x80000000 == 0 else {
                    throw SaffireMixerError.unavailable("The device is busy with another routing command.")
                }
                var routes = before.routes
                for change in changes {
                    let matches = (0..<before.routeCount).filter {
                        UInt8(truncatingIfNeeded: SaffireWire.word(routes, 4 + $0 * 4)) == change.destination
                    }
                    guard matches.count == 1, let index = matches.first else {
                        throw SaffireMixerError.unavailable("The destination does not have one unambiguous route.")
                    }
                    SaffireWire.replace(&routes, at: 4 + index * 4, mask: 0x0000ff00, value: UInt32(change.source) << 8)
                }
                // Preserve order, fixed meter routes, loopback and every other destination.
                // Commit only the bank that was read, preserving the other rate families.
                guard routes.count <= 516 else { throw SaffireMixerError.unavailable("Route table is too large.") }
                try saffireWrite(before, section: "router", offset: 0, data: routes)
                // Recheck capabilities, rate bank and connection after staging before commit.
                let fresh = try readSaffireMixer(guid: guid, routingContext: pflRouting ? before : nil)
                guard fresh.canRoute, fresh.rateBank == before.rateBank,
                      fresh.device.generation == before.device.generation,
                      fresh.routes == before.routes else {
                    throw SaffireMixerError.unavailable("Device state changed while preparing routing. Refresh and retry.")
                }
                try saffireWrite(before, section: "cmd", offset: 0, data: SaffireWire.bytes(bank.routingLoadCommand))
                var completed = false
                for _ in 0..<10 {
                    Thread.sleep(forTimeInterval: 0.05)
                    let result = try saffireRead(before.device, offset: cmd.byteOffset, count: 8)
                    if SaffireWire.word(result, 0) & 0x80000000 == 0 {
                        guard SaffireWire.word(result, 4) == 0 else {
                            throw SaffireMixerError.unavailable("The device rejected the routing command.")
                        }
                        completed = true
                        break
                    }
                }
                guard completed else { throw SaffireMixerError.unavailable("Routing command timed out. Refresh before retrying.") }
                verifySection = "current_config"; verifyOffset = bank.currentConfigOffset; verifyData = routes
            default: break
            }
        }
        guard let section = before.sections[verifySection] else {
            throw SaffireMixerError.unavailable("Missing verification section.")
        }
        let actual = try saffireRead(before.device, offset: section.byteOffset + verifyOffset, count: verifyData.count)
        guard edit.readbackMatches(expected: verifyData, actual: actual, outputCount: before.outputs.channelCount) else {
            func hex(_ data: Data) -> String {
                data.prefix(32).map { String(format: "%02X", $0) }.joined(separator: " ")
            }
            throw SaffireMixerError.unavailable(
                String(format: "Device readback mismatch at %@ + 0x%X. ", verifySection, verifyOffset)
                + "Control: \(String(describing: edit)). "
                + "Expected [\(hex(verifyData))], received [\(hex(actual))]. "
                + (stagedApplicationValue.map { "Before software notice: [\(hex($0))]. " } ?? "")
                + "Refresh before retrying.")
        }
        if edit.isRoute {
            if pflRouting {
                let verified = try readSaffireMixer(guid: guid, routingContext: before)
                guard verified.routes == actual else {
                    throw SaffireMixerError.unavailable("Routing changed after PFL verification. Refresh and retry.")
                }
                return verified
            }
            return try readSaffireMixer(guid: guid)
        }
        // Publish the verified hardware word, not the requested preview.
        // This keeps normalized reserved bits out of subsequent writes.
        if verifySection == "mixer" {
            before.mixer.replaceSubrange(verifyOffset..<verifyOffset + 4, with: actual)
        } else if let inputBase = model.inputBase, verifyOffset >= inputBase {
            before.inputs.replaceSubrange(verifyOffset - inputBase..<verifyOffset - inputBase + 4, with: actual)
        } else {
            var raw = before.outputs.raw
            raw.replaceSubrange(verifyOffset - model.outputBase..<verifyOffset - model.outputBase + 4, with: actual)
            before.outputs = try SaffireOutputState(raw, channelCount: before.outputs.channelCount)
        }
        return before
    }

    // Same fresh-read / preserve-reserved-bits contract as the scalar gain path.
    // A stereo control is one queued edit. Each bounded block is verified before
    // continuing; an uncertain partial result cancels the remaining UI queue.
    private func changeSaffireMatrix(_ cells: [SaffireGainChange],
                                     snapshot: SaffireMixerSnapshot, restoringSnapshot: Bool = false) throws -> SaffireMixerSnapshot {
        try SaffireGainChange.validate(cells)
        try snapshot.validateReverbSends(cells)
        var allowedOutputs=Int(snapshot.caps.mixerOutputCount)
        if restoringSnapshot,snapshot.device.modelId==8,let capsSection=snapshot.sections["caps"] {
            let raw=try saffireRead(snapshot.device,offset:capsSection.byteOffset,count:12)
            guard let actual=DiceEapCaps.decode(raw),actual.mixerInputCount==18,actual.mixerOutputCount==10 else {throw SaffireMixerError.unavailable("DSP reverb-send mixer geometry changed.")}
            allowedOutputs=10
        }
        guard !snapshot.caps.mixerReadOnly,
              cells.allSatisfy({ $0.output < allowedOutputs }),
              let mixer = snapshot.sections["mixer"] else {
            throw SaffireMixerError.unavailable("The device mixer is read-only.")
        }
        var result = snapshot
        for range in try SaffireGainChange.windows(cells) {
            var data = try saffireRead(snapshot.device, offset: mixer.byteOffset + range.lowerBound, count: range.count)
            for cell in cells where range.contains(cell.offset) {
                SaffireWire.replace(&data, at: cell.offset - range.lowerBound, mask: 0xffff, value: UInt32(cell.value))
            }
            try saffireWrite(snapshot, section: "mixer", offset: range.lowerBound, data: data)
            let actual = try saffireRead(snapshot.device, offset: mixer.byteOffset + range.lowerBound, count: data.count)
            for offset in stride(from: 0, to: data.count, by: 4) {
                guard (SaffireWire.word(actual, offset) & 0xffff) == (SaffireWire.word(data, offset) & 0xffff) else {
                    throw SaffireMixerError.unavailable("Mixer readback mismatch. Some changes may have applied; refresh before retrying.")
                }
            }
            result.mixer.replaceSubrange(range, with: actual)
        }
        return result
    }

    func streamSaffireGains(_ target: SaffireLiveGainTarget, cached: SaffireMixerSnapshot,
                            on queue: DispatchQueue,
                            completion: @escaping @Sendable (Swift.Result<SaffireMixerSnapshot, Error>) -> Void) {
        if SaffireHardwareModel.find(cached.device.modelId)?.usesDCP == true {
            guard !cached.caps.mixerReadOnly else {
                completion(.failure(SaffireMixerError.unavailable("The device mixer is read-only.")))
                return
            }
            let io = saffireDcpLiveGainIO(cached.device)
            SaffireLiveGainWriter(target: target, snapshot: cached, queue: queue,
                                  read: io.read, write: io.write, completion: completion).start()
            return
        }
        guard !cached.caps.mixerReadOnly, let mixer = cached.sections["mixer"] else {
            completion(.failure(SaffireMixerError.unavailable("The device mixer is read-only.")))
            return
        }
        // FFADO dice_eap.cpp:1378-1391 writes coefficient destinations directly.
        // Use the same EAP gain words; do not invent a smoothing command. Fresh
        // window reads preserve neighbours, stereo sides share a block, and the
        // destination readback is deferred until the gesture has settled.
        let writer = SaffireLiveGainWriter(target: target, snapshot: cached, queue: queue,
            read: { range in
                guard range.lowerBound >= 4, range.upperBound <= mixer.byteSize else {
                    throw SaffireMixerError.unavailable("Live mixer read exceeds the section.")
                }
                return try self.saffireRead(cached.device, offset: mixer.byteOffset + range.lowerBound, count: range.count)
            }, write: { range, data in
                try self.saffireWrite(cached, section: "mixer", offset: range.lowerBound, data: data)
            }, completion: completion)
        writer.start()
    }

    func readSaffireClockStatus(_ snapshot: SaffireMixerSnapshot) throws -> DiceGlobal {
        let general = try saffireRead(snapshot.device, base: DiceWire.generalBase, offset: 0, count: 40)
        guard let table = DiceSectionTable.decode(general, names: DiceSectionTable.generalNames),
              let global = table["global"], global.byteSize >= 0x60 else {
            throw SaffireMixerError.unavailable("Clock status is unavailable.")
        }
        return DiceGlobal.decode(try saffireRead(snapshot.device, base: DiceWire.generalBase,
                                                offset: global.byteOffset, count: 0x60), size: 0x60)
    }

    func readSaffireMeters(_ snapshot: SaffireMixerSnapshot) throws -> SaffireMeterLevels {
        if let slots = snapshot.dcpRouterSlots { return try readSaffireDcpMeters(snapshot, slots: slots) }
        guard snapshot.caps.peakAvailable, let peak = snapshot.sections["peak"], peak.isPresent,
              peak.byteSize >= snapshot.routeCount * 4 else {
            throw SaffireMixerError.unavailable("Device meters are unavailable.")
        }
        let data = try saffireRead(snapshot.device, offset: peak.byteOffset, count: snapshot.routeCount * 4)
        return SaffireMeterLevels.decode(peaks: data, routes: snapshot.routes)
    }

}
