// Saffire Pro 40 TCD3070 (DICE III) mixer state through DCP commands.
// The TCD3070 has no EAP extension space. The driver owns its DCP mailbox
// and runs each command; this file only builds payloads and decodes replies.
// Read-only: the snapshot has no EAP sections and read-only capabilities, so
// every existing write path refuses it. Writes follow after hardware review.
import Foundation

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
        let routes = try readSaffireDcpRoutes(device)
        var caps = DiceEapCaps()
        caps.routerExposed = true
        caps.routerReadOnly = true
        caps.routerMaxEntries = UInt16(SaffireWire.word(routes, 0))
        caps.mixerExposed = true
        caps.mixerReadOnly = true
        caps.mixerInputCount = UInt8(info.inputs)
        caps.mixerOutputCount = UInt8(model.mixCount(bank: bank, advertised: info.outputs))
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
                let reply = try dcpCommand(device, category: SaffireDcp.Category.mixer, command: SaffireDcp.Command.get,
                                           payload: SaffireDcp.mixerGet(output: output, firstInput: 0, count: info.inputs))
                mixer += try SaffireDcp.mixerRow(fromReply: reply, inputs: info.inputs, fractionBits: info.fractionBits)
            }
        }
        return SaffireMixerSnapshot(device: device, sections: DiceSectionTable(names: [], sections: []),
                                    caps: caps, global: global, outputs: outputs,
                                    inputs: routingContext?.inputs ?? Data(repeating: 0, count: 8),
                                    routes: routes, mixer: mixer,
                                    panelConfiguration: model.configuration(bank: bank, mixCount: Int(caps.mixerOutputCount), routes: routes))
    }

    func readSaffireDcpAppSpace(_ device: FWDeviceInfo, offset: Int, count: Int) throws -> Data {
        let reply = try dcpCommand(device, category: SaffireDcp.Category.appSpace, command: SaffireDcp.Command.appSpaceRead,
                                   payload: SaffireDcp.appSpaceRead(offset: offset, length: count))
        guard reply.count >= count else { throw SaffireMixerError.unavailable("Short TCD3070 application read.") }
        return reply.prefix(count)
    }

    private func readSaffireDcpRoutes(_ device: FWDeviceInfo) throws -> Data {
        // Router info: u16 table capacity first (74 on the TCD3070).
        let info = SaffireDcp.native(try dcpCommand(device, category: SaffireDcp.Category.router, command: SaffireDcp.Command.info))
        guard info.count >= 2 else { throw SaffireMixerError.unavailable("Invalid TCD3070 router information.") }
        let capacity = Int(info[0]) | Int(info[1]) << 8
        guard (1...256).contains(capacity) else { throw SaffireMixerError.unavailable("Invalid TCD3070 router size.") }
        var reply = Data()
        for start in stride(from: 0, to: capacity, by: SaffireDcp.routerChunk) {
            let count = min(SaffireDcp.routerChunk, capacity - start)
            reply += try dcpCommand(device, category: SaffireDcp.Category.router, command: SaffireDcp.Command.get,
                                    payload: SaffireDcp.routerGet(start: start, count: count))
        }
        let routes = try SaffireDcp.routes(fromRouterReply: reply)
        guard SaffireWire.word(routes, 0) > 0 else { throw SaffireMixerError.unavailable("Invalid active route count.") }
        return routes
    }
}
