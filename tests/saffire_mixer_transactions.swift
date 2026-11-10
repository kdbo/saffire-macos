import Foundation
import Combine

struct FWDeviceInfo {
    var vendorId: UInt32 = 0x130e
    var modelId: UInt32 = 7
    var modelName = "Saffire Pro 24"
    var guid: UInt64 = 0x00130e0401c050ad
    var nodeId: UInt16 = 1
    var generation: UInt32 = 9
}

// Fake transport, compiling the real connector, section decoder and control models.
// Setup/assertions surround the worker's completion handoff; mutable transport
// state is otherwise confined to the one mixer queue in these fixtures.
final class ASFWDriverConnector: @unchecked Sendable {
    let diceNotificationSubject=PassthroughSubject<DiceDeviceNotification,Never>()
    @Published var isConnected = true
    var writeDelay: TimeInterval = 0
    let transactionCompletions = DriverTransactionCompletions()
    struct Result { var status: UInt32 = 0; var responseCode: UInt8 = 0 }
    var device = FWDeviceInfo()
    var discoveredDevices: [FWDeviceInfo]?
    var memory: [UInt64: UInt8] = [:]
    var writes: [(UInt64, Data)] = []
    var failWrite = false
    var corruptReadback = false
    var commandError = false
    var resetAfterWrite = false
    var bytesRead = 0
    var readWindows: [(Int, Int)] = []
    var readPollIntervals: [TimeInterval] = []
    var normalizeReservedBits = false
    var mirrorLevelIntoUpperBits = false
    var quadletWrites = 0
    var blockWrites = 0
    var onWrite: ((UInt64, Data) -> Void)?
    var onRead: ((UInt64, Int) -> Void)?
    // DCP device for the Pro 40 TCD3070: (category, command, wire payload) -> reply.
    var dcp: ((UInt16, UInt16, Data) throws -> Data)?
    var dcpCommands: [(UInt16, UInt16, Data, Int)] = []
    var dcpNotices: [UInt32] = []
    func dcpCommand(_ device: FWDeviceInfo, category: UInt16, command: UInt16,
                    payload: Data = Data(), length: Int? = nil, timeout: TimeInterval = 4) throws -> Data {
        dcpCommands.append((category, command, payload, length ?? payload.count))
        if let dcp { return try dcp(category, command, payload) }
        return try dcpFromEapMemory(category, command, payload)
    }
    // Without an explicit handler, serve TCD3070 DCP commands from the EAP
    // layout the shared fixtures write (caps 0x4c, mixer 0x64, current_config
    // 0xd24, application 0x6d64), so they exercise the DCP read path too.
    func dcpFromEapMemory(_ category: UInt16, _ command: UInt16, _ payload: Data) throws -> Data {
        func bytes(_ address: UInt64, _ count: Int) -> Data { Data((0..<count).map { memory[address + UInt64($0)] ?? 0 }) }
        func value(_ address: UInt64) -> UInt32 { SaffireWire.word(bytes(address, 4), 0) }
        let fields = SaffireDcp.native(payload)
        let bank = SaffireRateBank(rateIndex: (value(DiceWire.generalBase + 40 + 0x54) >> 8) & 0xf) ?? .low
        let routes = ext + 0xd24 + UInt64(bank.currentConfigOffset)
        let routeCount = Int(value(routes))
        switch (category, command) {
        case (2, 0):
            let caps = value(ext + 0x50)
            return SaffireDcp.wire([UInt8(caps >> 24), UInt8((caps >> 16) & 0xff), 16, 13, 7, 0, 0, 0])
        case (3, 0):
            return SaffireDcp.wire(SaffireDcp.le16(UInt16(routeCount)) + SaffireDcp.le16(UInt16(routeCount)) +
                                   SaffireDcp.le32(0) + SaffireDcp.le32(3))
        case (3, 1):
            let start = Int(fields[0]) | Int(fields[1]) << 8
            return try (start..<start + Int(fields[2])).reduce(into: Data()) { reply, index in
                guard index < routeCount else { reply += SaffireWire.bytes(0); return }
                guard let entry = SaffireDcp.dcpEntry(value(routes + 4 + UInt64(index * 4))) else {
                    throw SaffireMixerError.unavailable("Route has no TCD3070 encoding.")
                }
                reply += SaffireWire.bytes(entry)
            }
        case (2, 1):
            let output = Int(fields[0]), first = Int(fields[1]), count = Int(fields[2]) | Int(fields[3]) << 8
            let gains = (first..<first + count).map { UInt16(value(ext + 0x64 + 4 + UInt64((output * 18 + $0) * 4)) & 0xffff) >> 1 }
            return SaffireDcp.wire(gains.flatMap { SaffireDcp.le16($0) })
        case (0x800, 0):
            return bytes(ext + 0x6d64 + UInt64(SaffireWire.word(payload, 0)), Int(SaffireWire.word(payload, 4)))
        case (2, 2):
            let output = Int(fields[0]), first = Int(fields[1])
            let count = (dcpCommands.last!.3 - 2) / 2
            for index in 0..<count {
                let device = Int16(bitPattern: UInt16(fields[2 + index * 2]) | UInt16(fields[3 + index * 2]) << 8)
                let address = ext + 0x64 + 4 + UInt64((output * 18 + first + index) * 4)
                word(address, value(address) & 0xffff_0000 | UInt32(UInt16(max(0, Int(device)) << 1)))
            }
            return Data()
        case (3, 2):
            let buffer = fields[2]
            let entries = stride(from: 4, to: payload.count, by: 4).map { SaffireWire.word(payload, $0) }.filter { $0 != 0 }
            let base = ext + 0xd24 + UInt64((buffer == 0 ? SaffireRateBank.low : .mid).currentConfigOffset)
            word(base, UInt32(entries.count))
            for (index, entry) in entries.enumerated() {
                guard let jr = SaffireDcp.jrEntry(entry) else { throw SaffireMixerError.unavailable("Bad router entry.") }
                word(base + 4 + UInt64(index * 4), jr)
            }
            return Data()
        case (0x800, 1):
            guard SaffireWire.word(payload, 4) == 4 else { throw SaffireMixerError.unavailable("Bad application write.") }
            word(ext + 0x6d64 + UInt64(SaffireWire.word(payload, 0)), SaffireWire.word(payload, 8))
            return Data()
        case (0x800, 2):
            dcpNotices.append(SaffireWire.word(payload, 0))
            return Data()
        default:
            throw SaffireMixerError.unavailable("Unexpected DCP command \(category)/\(command).")
        }
    }
    let ext = DiceWire.extensionBase
    func getDiscoveredDevices(reportActivity: Bool = true) -> [FWDeviceInfo]? { discoveredDevices ?? [device] }
    func put(_ address: UInt64, _ bytes: Data) {
        for (offset, byte) in bytes.enumerated() { memory[address + UInt64(offset)] = byte }
    }
    func word(_ address: UInt64, _ value: UInt32) { put(address, SaffireWire.bytes(value)) }
    func readDiceBlock(node: UInt16, base: UInt64, offset: Int, length: Int, pollInterval: TimeInterval = 0.01,
                       reportActivity: Bool = true) -> Data? {
        bytesRead += length
        readWindows.append((offset, length))
        readPollIntervals.append(pollInterval)
        guard node == (0xffc0 | UInt16(device.nodeId)) else { return nil }
        onRead?(base + UInt64(offset), length)
        return Data((0..<length).map { memory[base + UInt64(offset + $0)] ?? 0 })
    }
    func asyncWrite(destinationID: UInt16, addressHigh: UInt16, addressLow: UInt32, payload: Data,
                    reportActivity: Bool = true) -> UInt16? {
        // OHCI treats the fourth quadlet's data as raw bytes (Linux ohci.c,
        // at_context_queue_packet). Build 8's simulated native-word conversion
        // was incorrect and hid the byte swap.
        quadletWrites += 1
        guard payload.count == 4 else { fatalError("Quadlet selector requires four bytes") }
        return acceptWire(addressHigh: addressHigh, addressLow: addressLow, payload: payload)
    }
    private func acceptWire(addressHigh: UInt16, addressLow: UInt32, payload: Data) -> UInt16? {
        if writeDelay > 0 { Thread.sleep(forTimeInterval: writeDelay) }
        let address = UInt64(addressHigh) << 32 | UInt64(addressLow)
        writes.append((address, payload))
        if !failWrite {
            put(address, payload)
            if address == ext + 0x5c {
                if payload == Data([0x80, 0, 0, 5]) {
                    word(ext + 0x5c, 5)
                    word(ext + 0x60, commandError ? 1 : 0)
                    return 1
                }
                let command = SaffireWire.word(payload, 0)
                assert(command == 0x80010001 || command == 0x80020001 || command == 0x80040001)
                let bankOffset: UInt64 = command == 0x80010001 ? 0 : (command == 0x80020001 ? 0x2000 : 0x4000)
                let count = Int(SaffireWire.word(readDiceBlock(node: 0xffc1, base: ext, offset: 0x6e8, length: 4)!, 0))
                if !commandError {
                    put(ext + 0xd24 + bankOffset, readDiceBlock(node: 0xffc1, base: ext, offset: 0x6e8, length: 4 + count * 4)!)
                }
                word(ext + 0x5c, command & 0x7fffffff)
                word(ext + 0x60, commandError ? 1 : 0)
            }
            if corruptReadback && address != ext + 0x6dcc { memory[address + 3] = 0xff }
            if normalizeReservedBits && address == ext + 0x6dcc {
                let address = ext + 0x6d7c
                let value = SaffireWire.word(Data((0..<4).map { memory[address + UInt64($0)] ?? 0 }), 0)
                word(address, value & 0xff00ffff)
            }
            if mirrorLevelIntoUpperBits && address == ext + 0x6dcc {
                let address = ext + 0x6d7c
                let value = SaffireWire.word(Data((0..<4).map { memory[address + UInt64($0)] ?? 0 }), 0)
                word(address, (value & 0xff00ffff) | ((value & 0xff) << 16))
            }
        }
        onWrite?(address, payload)
        if resetAfterWrite { device.generation += 1 }
        return 1
    }
    func asyncBlockWrite(destinationID: UInt16, addressHigh: UInt16, addressLow: UInt32, payload: Data,
                         reportActivity: Bool = true) -> UInt16? {
        blockWrites += 1
        // Reject a block transaction to the EAP command register.
        if addressLow == UInt32(truncatingIfNeeded: ext + 0x5c) { return nil }
        return acceptWire(addressHigh: addressHigh, addressLow: addressLow, payload: payload)
    }
    func getTransactionResult(handle: UInt16) -> Result? { Result(status: failWrite ? 1 : 0) }
    init() {
        let sections: [(Int, Int)] = [(0x4c, 16), (0x5c, 8), (0x64, 1156), (0x4e8, 512),
                                     (0x6e8, 516), (0x8ec, 1080), (0xd24, 24576),
                                     (0x6d24, 64), (0x6d64, 8300)]
        for (index, section) in sections.enumerated() {
            word(ext + UInt64(index * 8), UInt32(section.0 / 4))
            word(ext + UInt64(index * 8 + 4), UInt32(section.1 / 4))
        }
        word(DiceWire.generalBase, 10)
        word(DiceWire.generalBase + 4, 24)
        word(DiceWire.generalBase + 40 + 0x54, 0x201)
        word(ext + 0x4c, 0x00800001)
        word(ext + 0x50, 0x10120001)
        word(ext + 0xd24, 8)
        // Two unrelated capture routes precede six physical analogue routes.
        word(ext + 0xd28, 0x42b0); word(ext + 0xd2c, 0x43b1)
        for ch in 0..<6 { word(ext + 0xd30 + UInt64(ch * 4), UInt32((0xb0 + ch) << 8 | (0x40 + ch))) }
        word(ext + 0xd24 + 0x2000, 8)
        word(ext + 0xd28 + 0x2000, 0x42b0); word(ext + 0xd2c + 0x2000, 0x43b1)
        for ch in 0..<6 { word(ext + 0xd30 + 0x2000 + UInt64(ch * 4), UInt32((0x20 + ch % 2) << 8 | (0x40 + ch))) }
    }
}

#if !MIXER_VIEWMODEL_TEST
@main struct TransactionTests {
    static func expectFailure(_ work: () throws -> Void) {
        do { try work(); fatalError("Expected failure") } catch is SaffireMixerError {} catch { fatalError("\(error)") }
    }
    static func allModelTransactions() throws {
        let fixtures: [(UInt32,Int,Int,Int,Int?,Int)] = [
            (7,6,8,0x0c,0x58,0x68), (8,6,10,0x0c,0x58,0x5ec),
            (9,4,6,0x10,0x5c,0x0c), (18,6,8,0x10,nil,0x0c),
            (5,10,16,0x0c,nil,0x68), (6,10,16,0x0c,nil,0x2c8)]
        for (id,outputs,advertised,outputBase,inputBase,notice) in fixtures {
            for rate: UInt32 in (id==6 ? [2,4,6] : [2,4]) {
                let io=ASFWDriverConnector()
                io.device.modelId=id
                io.word(DiceWire.generalBase+40+0x54,rate<<8|1)
                io.word(io.ext+0x50,UInt32(advertised)<<24|0x120001)
                let bank=SaffireRateBank(rateIndex:rate)!
                let endpoints=SaffireEndpointCatalog.endpoints(model:id,bank:bank)
                let destinations=endpoints.destinations.sorted()
                let routeBase=io.ext+0xd24+UInt64(bank.currentConfigOffset)
                io.word(routeBase,UInt32(destinations.count))
                for (index,destination) in destinations.enumerated() {
                    io.word(routeBase+4+UInt64(index*4),0xf000|UInt32(destination))
                }
                let state=try io.readSaffireMixer()
                assert(state.outputs.channelCount==outputs)
                assert(state.caps.mixerOutputCount==UInt8(id==6 && rate==6 ? 4 : advertised))
                let channel=outputs-1
                let address=io.ext+0x6d64+UInt64(outputBase+8+channel/2*4)
                io.word(address,0xabcd2020)
                let changed=try io.changeSaffireMixer(.level(channel,70),guid:io.device.guid,cached:state)
                let expected: UInt32 = channel%2==0 ? 0xabcd2039 : 0xabcd3920
                assert(io.writes.suffix(2).first!.0==address && io.writes.suffix(2).first!.1==SaffireWire.bytes(expected))
                assert(io.writes.last!.0==io.ext+0x6d64+UInt64(notice) && io.writes.last!.1==SaffireWire.bytes(1))
                assert(changed.outputs.level(channel)==70)
                let assigned=try io.changeSaffireMixer(.assignDim(channel,true),guid:io.device.guid,cached:changed)
                assert(assigned.outputs.assigned(channel,dim:true))
                assert(io.writes.suffix(2).first!.0==io.ext+0x6d64+UInt64(outputBase+0x30))
                assert(io.writes.last!.1==SaffireWire.bytes(3))
                if [5,6,222].contains(id) {
                    let hardware=try io.changeSaffireMixer(.hardwareControl(channel,true),guid:io.device.guid)
                    assert(hardware.outputs.hardwareControlled(channel))
                    assert(io.writes.suffix(2).first!.0==io.ext+0x6d64+UInt64(outputBase+0x1c+channel/2*4))
                    assert(io.writes.last!.0==io.ext+0x6d64+UInt64(notice) && io.writes.last!.1==SaffireWire.bytes(1))
                    _=try io.changeSaffireMixer(.hardwareControl(channel,false),guid:io.device.guid)
                } else {
                    let before=io.writes.count
                    expectFailure { _=try io.changeSaffireMixer(.hardwareControl(0,true),guid:io.device.guid) }
                    assert(io.writes.count==before)
                }
                let inputWriteCount=io.writes.count
                if let inputBase {
                    let mode=try io.changeSaffireMixer(.instrument(1,true),guid:io.device.guid)
                    assert(SaffireWire.word(mode.inputs,0)==0x20000)
                    assert(io.writes.suffix(2).first!.0==io.ext+0x6d64+UInt64(inputBase))
                    assert(io.writes.last!.0==io.ext+0x6d64+UInt64(notice) && io.writes.last!.1==SaffireWire.bytes(4))
                    let gain=try io.changeSaffireMixer(.sensitiveLine(1,true),guid:io.device.guid)
                    assert(SaffireWire.word(gain.inputs,4)==0x10000)
                    assert(io.writes.suffix(2).first!.0==io.ext+0x6d64+UInt64(inputBase+4))
                } else {
                    expectFailure { _=try io.changeSaffireMixer(.instrument(0,true),guid:io.device.guid) }
                    assert(io.writes.count==inputWriteCount)
                }
                let bus=Int(state.caps.mixerOutputCount)
                _=try io.changeSaffireMixer(.gain(bus-1,id==8 ? 15:17,1234),guid:io.device.guid)
                let count=io.writes.count
                expectFailure { _=try io.changeSaffireMixer(.gain(bus,0,1),guid:io.device.guid) }
                expectFailure { _=try io.changeSaffireMixer(.matrix("invalid",[.init(output:bus,input:0,value:1)]),guid:io.device.guid) }
                assert(io.writes.count==count)
                let beforeRoutes=try io.readSaffireMixer()
                let routes=SaffireRoutingPreset.dawTracking.changes(for:beforeRoutes)
                let after=try io.changeSaffireMixer(.routes(routes),guid:io.device.guid)
                assert(routes.allSatisfy{after.source(destination:$0.destination)==$0.source})
                assert(io.writes.suffix(2).first!.0==io.ext+0x6e8)
                assert(io.writes.last!.0==io.ext+0x5c && io.writes.last!.1==SaffireWire.bytes(bank.routingLoadCommand))
                io.word(io.ext+0x54,2)
                try io.saveSaffireToDevice(guid:io.device.guid)
                assert(io.writes.last!.1==SaffireWire.bytes(0x80000005))
            }
        }
        print("Live model transactions passed: 6 EAP models, 13 rate banks, physical addresses, notices, preamp gates, mix bounds, routing and flash.")
    }
    // Pro 40 TCD3070: no EAP space; the snapshot comes from DCP and is read-only.
    static func dcpModelTransactions() throws {
        let io=ASFWDriverConnector()
        io.device.modelId=222
        io.word(DiceWire.generalBase+40+0x54,2<<8|1)
        func quadlets(_ values: [UInt32]) -> Data { values.reduce(into: Data()) { $0 += SaffireWire.bytes($1) } }
        // Router table read from a TCD3070 (2026-11-10): 60 entries, capacity 74.
        let table: [UInt32] = [
            0x00080400, 0x00081401, 0x00082402, 0x00083403, 0x00084404, 0x00085405, 0x00086406, 0x00087407,
            0x00180408, 0x00181409, 0x0020040a, 0x0020140b, 0x0020240c, 0x0020340d, 0x0020440e, 0x0020540f,
            0x00206410, 0x00207411, 0x00200088, 0x00201089, 0x00202086, 0x00203087, 0x00204084, 0x00205085,
            0x00206082, 0x00207083, 0x00000080, 0x00000081, 0x00000180, 0x00000181, 0x00000200, 0x00000201,
            0x00000202, 0x00000203, 0x00000204, 0x00000205, 0x00000206, 0x00000207, 0x00000412, 0x00000413,
            0x00080300, 0x00081301, 0x00082302, 0x00083303, 0x00084304, 0x00085305, 0x00086306, 0x00087307,
            0x00000308, 0x00000309, 0x0000030a, 0x0000030b, 0x0000030c, 0x0000030d, 0x0000030e, 0x0000030f,
            0x00400310, 0x00401311, 0x00300000, 0x00301000] + Array(repeating: 0, count: 14)
        var application = Data(count: 0x206c)
        application.replaceSubrange(0x14..<0x18, with: SaffireWire.bytes(0x1a1a_2020))
        io.dcp = { category, command, payload in
            let fields = SaffireDcp.native(payload)
            switch (category, command) {
            case (2, 0): return quadlets([0x0d10_1210, 7])
            case (3, 0): return quadlets([0x0042_004a, 0, 3])
            case (3, 1):
                let start = Int(fields[0]) | Int(fields[1]) << 8, count = Int(fields[2])
                return quadlets(Array(table[start..<start + count]))
            case (2, 1):
                // Unity from input `output` to mix `output`, otherwise silent.
                let output = Int(fields[0]), count = Int(fields[2])
                let gains = (0..<count).map { $0 == output ? UInt16(8192) : 0 }
                return SaffireDcp.wire(gains.flatMap { SaffireDcp.le16($0) })
            case (0x800, 0):
                let offset = Int(SaffireWire.word(payload, 0)), length = Int(SaffireWire.word(payload, 4))
                return application.subdata(in: offset..<offset + length)
            case (1, 1):
                // Analog 1 -> Mix input 1 (slot 40) at 1024, Mix 1 -> mute (slot 58) above full scale.
                let start = Int(fields[0]) | Int(fields[1]) << 8, count = Int(fields[2]) | Int(fields[3]) << 8
                assert(SaffireWire.word(payload, 4) == 0, "Peak flag 0, as MixControl's DICE III getPeak")
                return quadlets((start..<start + count).map { [40: 0x400, 58: 0x1_0000][$0] ?? 0 })
            default: throw SaffireMixerError.unavailable("Unexpected DCP command \(category)/\(command).")
            }
        }
        let state=try io.readSaffireMixer()
        assert(io.bytesRead==0x28+0x60, "Only the DICE general and global registers are read directly")
        assert(!state.caps.mixerReadOnly && !state.caps.routerReadOnly && state.caps.storageAvailable && state.caps.peakAvailable)
        assert(state.caps.mixerInputCount==18 && state.caps.mixerOutputCount==16)
        assert(state.routeCount==60 && state.source(destination:0x30)==0xb0 && state.source(destination:0xb0)==0x50)
        assert(state.source(destination:0x40)==0x10 && state.source(destination:0x56)==0xf0, "Monitor 1 and Line 9 follow the write mapping")
        assert(state.panelConfiguration != nil && state.canRoute)
        assert(state.gain(output:0,input:0)==16384 && state.gain(output:0,input:1)==0 && state.gain(output:15,input:15)==16384)
        assert(state.outputs.channelCount==10 && SaffireWire.word(state.outputs.raw,0x08)==0x1a1a_2020)
        assert(io.dcpCommands.filter { $0.0==2 && $0.1==1 }.count==16, "One mixer read per mix output")
        let outputs=try io.readSaffireOutputs(state)
        assert(outputs.raw==state.outputs.raw)
        let peakReads=io.dcpCommands.count
        let meters=try io.readSaffireMeters(state)
        assert(io.dcpCommands[peakReads...].map { [$0.0,$0.1] }==[[1,1]], "One peak read covers the 60 route slots")
        assert(SaffireDcp.native(io.dcpCommands.last!.2).prefix(4)==[0,0,60,0])
        assert(abs(meters.inputs[0]!-1024.0/4095)<1e-9 && meters.inputs[1]==0 && meters.mixes[0]==1, "Per-slot peaks, clamped to 12 bits")
        print("TCD3070 DCP snapshot passed: router translation, mixer rows, application space, meters.")
    }
    // TCD3070 writes, against the DCP emulation of the shared EAP memory.
    static func dcpModelWrites() throws {
        let io=ASFWDriverConnector()
        io.device.modelId=222
        io.word(DiceWire.generalBase+40+0x54,2<<8|1)
        // Analog 1 -> Mix 1, DAW 1/2 -> Mix 17/18, Mix 1/2 -> Monitor 1/2, Line 9 off.
        let table: [UInt32]=[0x5020,0xb030,0xb131,0x2040,0x2141,0xf056]
        io.word(io.ext+0xd24,UInt32(table.count))
        for (index,entry) in table.enumerated() { io.word(io.ext+0xd28+UInt64(index*4),entry) }
        let state=try io.readSaffireMixer()
        assert(!state.caps.mixerReadOnly && state.canRoute && state.caps.storageAvailable)
        let writes=io.writes.count

        // Output level: application SET, then the notice as NOTIFY, then readback.
        let level=try io.changeSaffireMixer(.level(0,70),guid:io.device.guid,cached:state)
        assert(level.outputs.level(0)==70)
        let tail=io.dcpCommands.suffix(3).map { [$0.0,$0.1] }
        assert(tail==[[0x800,1],[0x800,2],[0x800,0]], "Write, notify, read back")
        assert(SaffireWire.word(io.dcpCommands.suffix(3).first!.2,0)==0x14 && io.dcpNotices.last==1)

        // Gains are written at the device's 13-bit scale and read back.
        let gained=try io.changeSaffireMixer(.gain(0,0,101),guid:io.device.guid,cached:level)
        assert(gained.gain(output:0,input:0)==100, "Odd UI values quantize to the device scale")
        let set=io.dcpCommands.last { $0.0==2 && $0.1==2 }!
        assert(Array(SaffireDcp.native(set.2).prefix(4))==[0,0,50,0] && set.3==4)
        let cells: [SaffireGainChange]=[.init(output:0,input:2,value:16384),.init(output:0,input:3,value:8192),
                                         .init(output:1,input:2,value:0)]
        let before=io.dcpCommands.count
        let matrix=try io.changeSaffireMixer(.matrix("test",cells),guid:io.device.guid,cached:gained)
        assert(matrix.gain(output:0,input:2)==16384 && matrix.gain(output:0,input:3)==8192 && matrix.gain(output:1,input:2)==0)
        let sets=io.dcpCommands[before...].filter { $0.0==2 && $0.1==2 }
        assert(sets.map { $0.3 }==[6,4], "Adjacent inputs share one 2 + 2n byte command")

        // Live faders: an odd value reads back as written; any other device value does not.
        let live=io.saffireDcpLiveGainIO(io.device)
        let offset=4+(2*18+5)*4
        try live.write(offset..<offset+4,SaffireWire.bytes(1001))
        let echoed=try live.read(offset..<offset+4)
        assert(SaffireWire.word(echoed,0)==1001)
        io.word(io.ext+0x64+UInt64(offset),400)
        let changed=try live.read(offset..<offset+4)
        assert(SaffireWire.word(changed,0)==400)

        // Routing: one destination in the device buffer, whole buffer written and read back.
        let routed=try io.changeSaffireMixer(.routes([.init(destination:0x30,source:0x50)]),guid:io.device.guid,cached:matrix)
        assert(routed.source(destination:0x30)==0x50 && routed.source(destination:0x31)==0xb1)
        let routerSet=io.dcpCommands.last { $0.0==3 && $0.1==2 }!
        assert(SaffireDcp.native(routerSet.2)[2]==0 && routerSet.2.count==4+table.count*4, "Buffer 0, every slot")
        expectFailure { _=try io.changeSaffireMixer(.routes([.init(destination:0x31,source:0x20)]),guid:io.device.guid,cached:routed) }

        // Save: notice 5.
        try io.saveSaffireToDevice(guid:io.device.guid)
        assert(io.dcpNotices.last==5)
        assert(io.writes.count==writes, "The TCD3070 is never written through EAP addresses")
        print("TCD3070 DCP writes passed: application write and notice, 13-bit gains, coefficient runs, live faders, router buffer, save.")
    }
    static func main() throws {
        try allModelTransactions()
        try dcpModelTransactions()
        try dcpModelWrites()
        let unlocked = ASFWDriverConnector()
        unlocked.word(DiceWire.generalBase + 40 + 0x4c, 0x205) // 48 kHz requested, ADAT source
        unlocked.word(DiceWire.generalBase + 40 + 0x54, 0) // no lock or measured nominal rate
        let unlockedState = try unlocked.readSaffireMixer()
        assert(!unlockedState.global.sourceLocked && unlockedState.global.clockSourceIndex == 5,
               "An unlocked external source must remain readable so the control panel can correct it")
        assert(!unlockedState.canRoute, "Routing must wait for a locked supported rate even while clock controls remain available")
        let transport = ASFWDriverConnector()
        let before = try transport.readSaffireMixer()
        assert(before.source(destination: 0x42) == 0xb2)
        let after = try transport.changeSaffireMixer(.route(2, 0xb0), guid: transport.device.guid)
        assert(after.source(destination: 0x42) == 0xb0)
        assert(transport.writes.count == 2)
        assert(transport.writes[0].0 == transport.ext + 0x6e8)
        assert(transport.writes[1].0 == transport.ext + 0x5c)
        var expected = before.routes
        expected.replaceSubrange(20..<24, with: Data([0, 0, 0xb0, 0x42]))
        assert(after.routes == expected, "Unrelated routes changed")

        let volume = ASFWDriverConnector()
        _ = try volume.changeSaffireMixer(.level(2, 20), guid: volume.device.guid)
        assert(volume.writes.count == 2)
        assert(volume.writes[0].0 == volume.ext + 0x6d7c)
        assert(volume.writes[0].1 == Data([0, 0, 0, 107]))
        assert(volume.writes[1].0 == volume.ext + 0x6dcc)
        assert(volume.writes[1].1 == Data([0, 0, 0, 1]))
        let cached = try volume.readSaffireMixer()
        // Another controller changes the paired right channel after our snapshot.
        volume.word(volume.ext + 0x6d7c, 0x00002a6b)
        volume.bytesRead = 0
        let updated = try volume.changeSaffireMixer(.level(2, 30), guid: volume.device.guid, cached: cached)
        assert(updated.outputs.level(2) == 30 && updated.outputs.level(3) == 85)
        assert(volume.bytesRead == 12, "A cached simple edit reads only its fresh register, staged value and final readback")

        let gain = ASFWDriverConnector()
        gain.device.modelId=5
        _ = try gain.changeSaffireMixer(.gain(15, 17, 16384), guid: gain.device.guid)
        assert(gain.writes.count == 1 && gain.writes[0].0 == gain.ext + 0x4e4)
        let smallGain = ASFWDriverConnector()
        let gainResult = try smallGain.changeSaffireMixer(.gain(0, 0, 16), guid: smallGain.device.guid)
        assert(smallGain.writes[0].1 == Data([0, 0, 0, 0x10]))
        assert(gainResult.gain(output: 0, input: 0) == 16)
        assert(smallGain.blockWrites == 1 && smallGain.quadletWrites == 0)
        assert(volume.quadletWrites == 0 && volume.blockWrites == 4)
        let normalizing = ASFWDriverConnector()
        normalizing.normalizeReservedBits = true
        normalizing.word(normalizing.ext + 0x6d7c, 0x1b160000)
        let accepted = try normalizing.changeSaffireMixer(.level(2, 127), guid: normalizing.device.guid)
        assert(SaffireWire.word(accepted.outputs.raw, 0x0c) == 0x1b000000,
               "Confirmed state must contain the firmware readback, not the proposed word")
        assert(accepted.outputs.level(2) == 127 && accepted.outputs.level(3) == 127)
        let mirroring = ASFWDriverConnector()
        mirroring.mirrorLevelIntoUpperBits = true
        mirroring.word(mirroring.ext + 0x6d7c, 0x1b000000)
        let mirrored = try mirroring.changeSaffireMixer(.level(2, 120), guid: mirroring.device.guid)
        assert(SaffireWire.word(mirrored.outputs.raw, 0x0c) == 0x1b070007)
        assert(mirrored.outputs.level(2) == 120 && mirrored.outputs.level(3) == 127)

        let running = ASFWDriverConnector()
        running.word(DiceWire.generalBase + 40 + 0x50, 1)
        let live = try running.changeSaffireMixer(.route(0, 0xb0), guid: running.device.guid)
        assert(live.source(destination: 0x40) == 0xb0)
        assert(live.global.enable == 1, "Routing must leave the transport enabled")
        assert(running.quadletWrites == 1 && running.blockWrites == 1)
        assert(running.writes.count == 2, "Only stage and router commit may be written")
        assert(running.writes[0].0 == running.ext + 0x6e8)
        assert(running.writes[1].0 == running.ext + 0x5c)
        let readOnly = ASFWDriverConnector()
        readOnly.word(readOnly.ext + 0x4c, 0x00800003)
        expectFailure { _ = try readOnly.changeSaffireMixer(.route(0, 0xb0), guid: readOnly.device.guid) }
        assert(readOnly.writes.isEmpty)

        let storage = ASFWDriverConnector()
        storage.word(storage.ext + 0x54, 2)
        try storage.saveSaffireToDevice(guid: storage.device.guid)
        assert(storage.writes.count == 1 && storage.writes[0].1 == Data([0x80, 0, 0, 5]))
        assert(storage.quadletWrites == 1 && storage.blockWrites == 0)
        storage.commandError = true
        expectFailure { try storage.saveSaffireToDevice(guid: storage.device.guid) }
        let noStorage = ASFWDriverConnector()
        expectFailure { try noStorage.saveSaffireToDevice(guid: noStorage.device.guid) }
        assert(noStorage.writes.isEmpty)

        let wrongModel = ASFWDriverConnector()
        wrongModel.device.modelId = 0xffff
        expectFailure { _ = try wrongModel.readSaffireMixer() }
        let wrongRate = ASFWDriverConnector()
        wrongRate.word(DiceWire.generalBase + 40 + 0x54, 0x601)
        expectFailure { _ = try wrongRate.readSaffireMixer() }

        for rateIndex: UInt32 in [3, 4] {
            let mid = ASFWDriverConnector()
            mid.word(DiceWire.generalBase + 40 + 0x54, rateIndex << 8 | 1)
            let state = try mid.readSaffireMixer()
            assert(state.rateBank == .mid && state.rateBank?.adatChannels == 4 && state.canRoute)
            assert(state.source(destination: 0x40) == 0x20)
            let lowBefore = mid.readDiceBlock(node: 0xffc1, base: mid.ext, offset: 0xd24, length: 36)!
            let result = try mid.changeSaffireMixer(.route(0, 0xb1), guid: mid.device.guid)
            assert(result.source(destination: 0x40) == 0xb1)
            assert(mid.writes.last?.1 == SaffireWire.bytes(0x80020001))
            assert(mid.readDiceBlock(node: 0xffc1, base: mid.ext, offset: 0xd24, length: 36)! == lowBefore,
                   "Mid-rate routing must not overwrite the low-rate bank")
            let count = mid.writes.count
            expectFailure { _ = try mid.changeSaffireMixer(.route(0, 0x14), guid: mid.device.guid) }
            assert(mid.writes.count == count, "ADAT5-8 must be refused before staging at mid rates")
        }
        for rateIndex: UInt32 in [1, 2, 3, 4] {
            let loopback = ASFWDriverConnector()
            loopback.word(DiceWire.generalBase + 40 + 0x54, rateIndex << 8 | 1)
            for (offset, destinations): (UInt64, [UInt8]) in [(0, [0xbe, 0xbf]), (0x2000, [0xba, 0xbb])] {
                let base = loopback.ext + 0xd24 + offset
                loopback.word(base, 10)
                for (side, destination) in destinations.enumerated() {
                    loopback.word(base + 4 + UInt64((8 + side) * 4), 0xf000 | UInt32(destination))
                }
            }
            let before = try loopback.readSaffireMixer()
            let bank = before.rateBank!
            let destinations: [UInt8] = rateIndex <= 2 ? [0xbe, 0xbf] : [0xba, 0xbb]
            assert(bank.loopbackDestinations == destinations)
            let changes = destinations.enumerated().map { side, destination in
                SaffireRouteChange(destination: destination, source: UInt8(0x20 + side))
            }
            var preview = before
            try preview.preview(.routes(changes))
            assert(preview.source(destination: destinations[0]) == 0x20)
            assert(preview.source(destination: destinations[1]) == 0x21)
            let otherOffset = bank == .low ? 0x2000 : 0
            let other = loopback.readDiceBlock(node: 0xffc1, base: loopback.ext,
                                              offset: 0xd24 + otherOffset, length: 44)!
            let result = try loopback.changeSaffireMixer(.routes(changes), guid: loopback.device.guid)
            assert(result.routes == preview.routes, "Loopback must preserve every unrelated route")
            assert(loopback.writes.last?.1 == SaffireWire.bytes(bank.routingLoadCommand))
            assert(loopback.readDiceBlock(node: 0xffc1, base: loopback.ext,
                                          offset: 0xd24 + otherOffset, length: 44)! == other)
            let staleDestination: UInt8 = bank == .low ? 0xba : 0xbe
            let stale = [SaffireRouteChange(destination: staleDestination, source: 0x20)]
            expectFailure { try SaffireRouteChange.validate(stale, bank: bank) }
            expectFailure { try preview.preview(.routes(stale)) }
            let writes = loopback.writes.count
            expectFailure { _ = try loopback.changeSaffireMixer(.routes(stale), guid: loopback.device.guid) }
            assert(loopback.writes.count == writes, "An old loopback destination must fail before staging")
        }
        let changedBank = ASFWDriverConnector()
        changedBank.word(DiceWire.generalBase + 40 + 0x54, 0x401)
        let sameRoutes = changedBank.readDiceBlock(node: 0xffc1, base: changedBank.ext, offset: 0xd24 + 0x2000, length: 36)!
        changedBank.put(changedBank.ext + 0xd24, sameRoutes)
        changedBank.onWrite = { address, _ in
            if address == changedBank.ext + 0x6e8 { changedBank.word(DiceWire.generalBase + 40 + 0x54, 0x201) }
        }
        expectFailure { _ = try changedBank.changeSaffireMixer(.route(0, 0xb1), guid: changedBank.device.guid) }
        assert(changedBank.writes.count == 1 && changedBank.writes[0].0 == changedBank.ext + 0x6e8,
               "An identical route table in another rate bank must not allow the staged command to execute")

        for mode in 0..<4 {
            let failed = ASFWDriverConnector()
            failed.failWrite = mode == 0
            failed.corruptReadback = mode == 1
            failed.commandError = mode == 2
            failed.resetAfterWrite = mode == 3
            expectFailure {
                _ = try failed.changeSaffireMixer(mode == 2 ? .route(0, 0xb1) : .masterMute(true),
                                                  guid: failed.device.guid)
            }
        }
        print("Mixer transaction fixtures passed: routing preservation, commit, notices, gain stride, live routing, explicit flash save, wrong model/rate, failures and bus reset.")
    }
}
#endif
