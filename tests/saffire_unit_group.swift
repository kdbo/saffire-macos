// Compile the real unit-group extension against a memory-only IOKit boundary.
import Foundation
import IOKit

final class ASFWDriverConnector {
    var isConnected = true
    var connection: io_connect_t = 1
    func interpretIOReturn(_ status: kern_return_t) -> String { "status \(status)" }
}

private enum Driver {
    static var master: UInt64 = 0x00130e0404c05af7
    static var preferred: UInt64 = UInt64.max
    static var members: [UInt64] = [0x00130e040140b4c7, 0x00130e0404c05af7]
    static var sync: UInt64 = 7
    static var mask: UInt64 = (1 << 7) | (1 << 2) | (1 << 3)
    static var syncSupported = true
    static var combined: UInt64 = 1
    static var clocks: [UInt64: (UInt64, UInt64)] = [0x00130e0404c05af7: (1, 1), 0x00130e040140b4c7: (7, 2)]
    static var calls: [(UInt32, UInt64)] = []
    static var nicknames: [UInt64: String] = [:]
}

// Selectors 91/92 carry a unit's name as the structure.
func IOConnectCallMethod(_ connection: mach_port_t, _ selector: UInt32,
                         _ input: UnsafePointer<UInt64>?, _ inputCount: UInt32,
                         _ inputStruct: UnsafeRawPointer?, _ inputStructCount: Int,
                         _ output: UnsafeMutablePointer<UInt64>?, _ outputCount: UnsafeMutablePointer<UInt32>?,
                         _ outputStruct: UnsafeMutableRawPointer?, _ outputStructCount: UnsafeMutablePointer<Int>?) -> kern_return_t {
    let guid = inputCount > 0 ? input!.pointee : 0
    Driver.calls.append((selector, guid))
    switch selector {
    case 91:
        guard inputStructCount <= 63 else { return kIOReturnBadArgument }
        let bytes = inputStruct.map { Array(UnsafeRawBufferPointer(start: $0, count: inputStructCount)) } ?? []
        Driver.nicknames[guid] = String(decoding: bytes, as: UTF8.self)
    case 92:
        guard let name = Driver.nicknames[guid] else { return kIOReturnNotFound }
        let bytes = Array(name.utf8)
        guard bytes.count <= outputStructCount!.pointee else { return kIOReturnNoSpace }
        bytes.withUnsafeBytes { outputStruct!.copyMemory(from: $0.baseAddress!, byteCount: bytes.count) }
        outputStructCount!.pointee = bytes.count
    default:
        return kIOReturnUnsupported
    }
    return KERN_SUCCESS
}

// Local definition shadows the imported C call. No live connection is opened.
func IOConnectCallScalarMethod(_ connection: mach_port_t, _ selector: UInt32,
                               _ input: UnsafePointer<UInt64>?, _ inputCount: UInt32,
                               _ output: UnsafeMutablePointer<UInt64>?, _ outputCount: UnsafeMutablePointer<UInt32>?) -> kern_return_t {
    let value = inputCount > 0 ? input!.pointee : 0
    Driver.calls.append((selector, value))
    switch selector {
    case 84:
        Driver.preferred = value
        if Driver.members.contains(value) { Driver.master = value }
    case 85:
        let values = [Driver.master, Driver.preferred, UInt64(Driver.members.count)] + Driver.members
        let count = min(Int(outputCount!.pointee), values.count)
        for i in 0..<count { output![i] = values[i] }
        outputCount!.pointee = UInt32(count)
    case 86:
        guard Driver.syncSupported else { return kIOReturnUnsupported }
        Driver.sync = value
    case 87:
        guard Driver.syncSupported else { return kIOReturnUnsupported }
        output![0] = Driver.sync
        output![1] = Driver.mask
        outputCount!.pointee = 2
    case 88:
        Driver.combined = value
    case 89:
        guard Driver.syncSupported else { return kIOReturnUnsupported }
        output![0] = Driver.combined
        outputCount!.pointee = 1
    case 90:
        guard Driver.syncSupported, let clock = Driver.clocks[value] else { return kIOReturnUnsupported }
        output![0] = clock.0
        output![1] = clock.1
        outputCount!.pointee = 2
    default:
        return kIOReturnUnsupported
    }
    return KERN_SUCCESS
}

@MainActor private func settle(_ settings: SaffireUnitGroupSettings) {
    RunLoop.main.run(until: Date().addingTimeInterval(0.3))
}

@main struct SaffireUnitGroupChecks {
    @MainActor static func main() {
        let tcd: UInt64 = 0x00130e0404c05af7
        let jr: UInt64 = 0x00130e040140b4c7
        let connector = ASFWDriverConnector()

        // Reading: members in channel order, no preference, the sync sources.
        let state = connector.getSaffireUnitGroup()!
        assert(state.master == tcd && state.preferred == nil && state.members == [jr, tcd])
        assert(state.isGroup && state.sync == 7)
        assert(SaffireUnitGroupSync.options(mask: state.syncMask) == [7, 2, 3])

        // A GUID crosses whole: the driver once cut it to 32 bits.
        assert(connector.setSaffireUnitGroupMaster(jr) == KERN_SUCCESS)
        assert(Driver.calls.last!.0 == 84 && Driver.calls.last!.1 == jr)
        assert(Driver.master == jr)
        Driver.master = tcd

        assert(state.combined == true && state.follows(jr) && !state.follows(tcd))

        // Each unit's clock: the master on Internal and locked, the follower
        // on FireWire Sync without lock (build 1153: no way to see that).
        assert(state.clocks[tcd] == SaffireUnitClock(source: 1, lock: .locked))
        assert(state.clocks[jr] == SaffireUnitClock(source: 7, lock: .unlocked))
        assert(state.clocks[tcd]?.sourceName == "Internal" && state.clocks[jr]?.sourceName == "FireWire Sync")
        assert(connector.getSaffireUnitClock(0x1234) == nil)

        // An older driver has no sync selectors: no sources to offer, no switch.
        Driver.syncSupported = false
        let older = connector.getSaffireUnitGroup()!
        assert(older.syncMask == 0 && older.combined == nil && !older.follows(jr) && older.clocks.isEmpty)
        Driver.syncSupported = true

        // Which Core Audio device carries each unit's settings: the group's on
        // the master's page, none on the follower's, each its own otherwise.
        let directory = SaffireAudioDeviceDirectory()
        assert(directory.uid(for: tcd) == "ASFW-00130E0404C05AF7")
        directory.update(members: [jr, tcd], master: tcd, combined: true)
        assert(directory.uid(for: tcd) == "ASFW-Saffire-00130E040140B4C7")
        assert(directory.uid(for: jr) == nil && directory.role(for: jr) == .follower(master: tcd))
        directory.update(members: [jr, tcd], master: tcd, combined: false)
        assert(directory.uid(for: jr) == "ASFW-00130E040140B4C7")
        directory.update(members: [tcd], master: tcd, combined: true)
        assert(directory.uid(for: tcd) == "ASFW-00130E0404C05AF7", "A unit alone is its own device")

        // What of the saved choice the driver still lacks.
        var choice = SaffireUnitGroupChoice(master: jr, sync: 2)
        assert(choice.pendingMaster(state) == jr && choice.pendingSync(state) == 2)
        var running = state
        running.master = jr
        running.sync = 2
        assert(choice.pendingMaster(running) == nil && choice.pendingSync(running) == nil)
        var alone = state
        alone.members = [tcd]
        assert(choice.pendingMaster(alone) == nil, "A unit alone is its own master")
        choice.sync = 4
        assert(choice.pendingSync(state) == nil, "A source a member lacks is never given")

        let separate = SaffireUnitGroupChoice(combined: false)
        assert(separate.pendingCombined(state) == false && separate.pendingCombined(older) == nil)

        // The choice survives in the defaults.
        let defaults = UserDefaults(suiteName: "saffire-unit-group-tests")!
        defaults.removePersistentDomain(forName: "saffire-unit-group-tests")
        SaffireUnitGroupChoice(master: jr, sync: 2, combined: false).save(to: defaults)
        assert(SaffireUnitGroupChoice(defaults: defaults) == SaffireUnitGroupChoice(master: jr, sync: 2, combined: false))
        defaults.set(1, forKey: SaffireUnitGroupChoice.syncKey)
        assert(SaffireUnitGroupChoice(defaults: defaults).sync == nil, "Internal follows nothing")
        defaults.removePersistentDomain(forName: "saffire-unit-group-tests")

        // A fresh app with nothing saved leaves the driver's choice alone.
        Driver.calls = []
        let fresh = SaffireUnitGroupSettings(defaults: defaults)
        fresh.refresh(connector)
        settle(fresh)
        assert(fresh.state.master == tcd)
        assert(!Driver.calls.contains { $0.0 == 84 || $0.0 == 86 })

        // A choice is saved and given to the driver; a restarted driver gets it back.
        fresh.chooseMaster(jr)
        settle(fresh)
        fresh.chooseSync(2)
        settle(fresh)
        assert(Driver.master == jr && Driver.sync == 2 && fresh.state.master == jr && fresh.state.sync == 2)
        Driver.master = tcd
        Driver.preferred = UInt64.max
        Driver.sync = 7
        let relaunched = SaffireUnitGroupSettings(defaults: defaults)
        relaunched.refresh(connector)
        settle(relaunched)
        assert(Driver.master == jr && Driver.sync == 2 && relaunched.error == nil)
        relaunched.chooseCombined(false)
        settle(relaunched)
        assert(Driver.combined == 0 && relaunched.state.combined == false)
        assert(SaffireAudioDeviceDirectory.shared.uid(for: jr) == "ASFW-00130E040140B4C7")

        // A unit's name: a factory name is no given name, and clearing a
        // name gives the factory's back.
        assert(SaffireNickname.given("Pro40-00b4c7") == nil && SaffireNickname.given("Pro40") == nil)
        assert(SaffireNickname.given("") == nil && SaffireNickname.given(nil) == nil)
        assert(SaffireNickname.given("Studio A") == "Studio A" && SaffireNickname.given("Pro40 rack") == "Pro40 rack")
        assert(SaffireNickname.factory(modelId: 5, guid: jr) == "Pro40-00b4c7")
        assert(SaffireNickname.factory(modelId: 8, guid: 0x00130e0402003eeb) == "Pro24DSP-003eeb")
        assert(SaffireNickname.isFactory(SaffireNickname.factory(modelId: 6, guid: tcd)))
        assert(SaffireNickname.sanitized("  Studio\u{7} A  ") == "Studio A")
        // 31 two-byte characters fit in 63 bytes; the 32nd is not cut in half.
        assert(SaffireNickname.sanitized(String(repeating: "é", count: 40)).utf8.count == 62)
        Driver.nicknames[jr] = "Pro40-00b4c7"
        assert(connector.getSaffireNickname(jr) == "Pro40-00b4c7")
        assert(connector.getSaffireNickname(tcd) == nil)
        assert(connector.setSaffireNickname(jr, name: "Studio B") == KERN_SUCCESS)
        assert(Driver.nicknames[jr] == "Studio B" && connector.getSaffireNickname(jr) == "Studio B")
        assert(connector.setSaffireNickname(jr, name: String(repeating: "x", count: 64)) == kIOReturnBadArgument)

        // Given names are kept on this Mac and given back to a unit that came
        // back with another; a factory name forgets the given one.
        let names = UserDefaults(suiteName: "saffire-unit-names-tests")!
        names.removePersistentDomain(forName: "saffire-unit-names-tests")
        SaffireUnitNames.save(jr, name: "Studio B", names)
        SaffireUnitNames.save(tcd, name: "Pro40", names)
        assert(SaffireUnitNames.load(names) == [jr: "Studio B"])
        assert(SaffireUnitNames.pending(saved: "Studio B", running: "Pro40-00b4c7") == "Studio B")
        assert(SaffireUnitNames.pending(saved: "Studio B", running: "Studio B") == nil)
        assert(SaffireUnitNames.pending(saved: "Studio B", running: nil) == nil)
        assert(SaffireUnitNames.pending(saved: nil, running: "Pro40-00b4c7") == nil)
        SaffireUnitNames.save(jr, name: SaffireNickname.factory(modelId: 5, guid: jr), names)
        assert(SaffireUnitNames.load(names).isEmpty)
        names.removePersistentDomain(forName: "saffire-unit-names-tests")

        // Disconnected: nothing is read or written.
        connector.isConnected = false
        relaunched.refresh(connector)
        assert(relaunched.state == SaffireUnitGroupState())
        defaults.removePersistentDomain(forName: "saffire-unit-group-tests")
        print("saffire unit group: ok")
    }
}
