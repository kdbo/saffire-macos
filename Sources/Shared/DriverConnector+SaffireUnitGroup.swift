// The Saffire unit group (Dual Unit / FireWire Sync): which unit is the Sync
// Master, and what the other units lock to. Selectors 84/85 choose and read
// the master and the members; 86/87 the followers' sync source; 88/89 the
// combined device; 90 each unit's clock and lock; 91/92 a unit's name. The driver
// forgets both when it restarts, so the app keeps the choice and gives it back
// whenever it sees the group without it.
import Foundation
import Combine
import IOKit

nonisolated struct SaffireUnitGroupState: Equatable, Sendable {
    var master: UInt64 = 0
    /// nil until a master was ever chosen or resolved.
    var preferred: UInt64?
    /// In channel order.
    var members: [UInt64] = []
    var sync: UInt32 = SaffireUnitGroupSync.fireWire
    /// The sync sources every member offers (bits of the driver's AudioClockSource).
    var syncMask: UInt32 = 0
    /// Several units as one audio device; nil from a driver without selector 89.
    var combined: Bool?
    /// Each member's clock, from a driver with selector 90.
    var clocks: [UInt64: SaffireUnitClock] = [:]
    var isGroup: Bool { members.count > 1 }
    /// `guid` is a member whose audio settings its master's combined device carries.
    func follows(_ guid: UInt64) -> Bool {
        combined == true && isGroup && guid != master && members.contains(guid)
    }
}

/// What a unit runs on, and whether it is locked to it as last read.
nonisolated struct SaffireUnitClock: Equatable, Sendable {
    enum Lock: UInt32, Sendable { case unknown = 0, locked = 1, unlocked = 2 }
    var source: UInt32
    var lock: Lock
    var sourceName: String {
        source == 1 ? "Internal" : SaffireUnitGroupSync.name(source) ?? "Source \(source)"
    }
}

/// The driver's AudioClockSource values a follower can lock to.
nonisolated enum SaffireUnitGroupSync {
    static let fireWire: UInt32 = 7
    static func name(_ source: UInt32) -> String? {
        switch source {
        case 7: return "FireWire Sync"
        case 2: return "S/PDIF"
        case 5: return "Optical S/PDIF"
        case 3: return "ADAT"
        case 6: return "ADAT 2"
        case 4: return "Word Clock"
        default: return nil
        }
    }
    static func options(mask: UInt32) -> [UInt32] {
        [7, 2, 5, 3, 6, 4].filter { mask & (1 << $0) != 0 }
    }
}

/// The saved choice, and what of it the driver does not run yet.
nonisolated struct SaffireUnitGroupChoice: Equatable, Sendable {
    static let masterKey = "saffire.unitGroup.master"
    static let syncKey = "saffire.unitGroup.sync"
    static let combinedKey = "saffire.unitGroup.combined"
    var master: UInt64?
    var sync: UInt32?
    var combined: Bool?

    init(master: UInt64? = nil, sync: UInt32? = nil, combined: Bool? = nil) {
        self.master = master
        self.sync = sync
        self.combined = combined
    }
    init(defaults: UserDefaults) {
        master = defaults.string(forKey: Self.masterKey).flatMap { UInt64($0, radix: 16) }
        let sync = defaults.integer(forKey: Self.syncKey)
        self.sync = SaffireUnitGroupSync.name(UInt32(clamping: sync)) != nil ? UInt32(sync) : nil
        combined = defaults.object(forKey: Self.combinedKey) as? Bool
    }
    func save(to defaults: UserDefaults) {
        if let master { defaults.set(String(master, radix: 16), forKey: Self.masterKey) }
        else { defaults.removeObject(forKey: Self.masterKey) }
        if let sync { defaults.set(Int(sync), forKey: Self.syncKey) }
        else { defaults.removeObject(forKey: Self.syncKey) }
        if let combined { defaults.set(combined, forKey: Self.combinedKey) }
        else { defaults.removeObject(forKey: Self.combinedKey) }
    }

    /// The saved master, while it is a member of a group of several that runs
    /// another master.
    func pendingMaster(_ state: SaffireUnitGroupState) -> UInt64? {
        guard let master, state.isGroup, state.members.contains(master), state.master != master else { return nil }
        return master
    }
    /// The saved switch, while the driver has it the other way.
    func pendingCombined(_ state: SaffireUnitGroupState) -> Bool? {
        guard let combined, let running = state.combined, running != combined else { return nil }
        return combined
    }
    /// The saved sync source, while every member offers it and the driver runs another.
    func pendingSync(_ state: SaffireUnitGroupState) -> UInt32? {
        guard let sync, !state.members.isEmpty, sync < 32, state.syncMask & (1 << sync) != 0,
              state.sync != sync else { return nil }
        return sync
    }
}

/// A Saffire's name: its DICE nickname, which the driver gives CoreAudio
/// unless it is the one the unit left the factory with ("Pro40-00b4c7", or the
/// model alone). The rules follow the driver's SaffireNicknameIsDefault.
nonisolated enum SaffireNickname {
    static let maxBytes = 63
    private static let factoryNames = ["Pro40", "Liquid56", "Pro24", "Pro24DSP", "Pro14", "Pro26",
                                       "Pro26Tracker", "Saffire"]
    static func isFactory(_ nickname: String) -> Bool {
        if nickname.isEmpty { return true }
        return factoryNames.contains { name in
            guard nickname.hasPrefix(name) else { return false }
            let rest = nickname.dropFirst(name.count)
            return rest.isEmpty || (rest.count == 7 && rest.first == "-" && rest.dropFirst().allSatisfy(\.isHexDigit))
        }
    }
    /// The name a user gave the unit; nil while it has its factory name.
    static func given(_ nickname: String?) -> String? {
        guard let nickname, !isFactory(nickname) else { return nil }
        return nickname
    }
    /// What the unit is called again when its name is cleared: its model and
    /// serial number (GUID bits 0-21), as the factory names it.
    static func factory(modelId: UInt32, guid: UInt64) -> String {
        let model: String
        switch modelId {
        case 9: model = "Pro14"
        case 7: model = "Pro24"
        case 8: model = "Pro24DSP"
        case 0x12: model = "Pro26"
        case 5, 0xde: model = "Pro40"
        case 6: model = "Liquid56"
        default: model = "Saffire"
        }
        return model + String(format: "-%06llx", guid & 0x3fffff)
    }
    /// A typed name as the unit can hold it: trimmed, without control
    /// characters, at most 63 UTF-8 bytes, never cut inside a character.
    static func sanitized(_ name: String) -> String {
        var out = ""
        for character in name.trimmingCharacters(in: .whitespacesAndNewlines)
            where !character.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) {
            guard out.utf8.count + String(character).utf8.count <= maxBytes else { break }
            out.append(character)
        }
        return out.trimmingCharacters(in: .whitespaces)
    }
}

/// The names given to units, kept on this Mac by GUID. A Saffire holds its
/// nickname only until it is switched off (hardware, build 1171: renamed, saved
/// to hardware, back with its factory name after a power cycle), so the name is
/// given back whenever the unit runs another, as Saffire.kext's daemon did with
/// its nickname table (Saffire.startup).
nonisolated enum SaffireUnitNames {
    static let key = "saffire.unitNames"
    static func load(_ defaults: UserDefaults = .standard) -> [UInt64: String] {
        let stored = defaults.dictionary(forKey: key) as? [String: String] ?? [:]
        return Dictionary(stored.compactMap { guid, name in
            UInt64(guid, radix: 16).map { ($0, name) }
        }, uniquingKeysWith: { first, _ in first })
    }
    /// A factory name forgets the unit's given one.
    static func save(_ guid: UInt64, name: String, _ defaults: UserDefaults = .standard) {
        var stored = defaults.dictionary(forKey: key) as? [String: String] ?? [:]
        stored[String(guid, radix: 16)] = SaffireNickname.given(name)
        defaults.set(stored, forKey: key)
    }
    /// The saved name, while the unit (read) runs another.
    static func pending(saved: String?, running: String?) -> String? {
        guard let saved, let running, running != saved else { return nil }
        return saved
    }
}

extension ASFWDriverConnector {
    enum UnitGroupMethod: UInt32 {
        case setMaster = 84, getState = 85, setSync = 86, getSync = 87
        case setCombined = 88, getCombined = 89, getUnitClock = 90
        case setNickname = 91, getNickname = 92
    }

    /// The unit's DICE nickname as the driver holds it; nil from a driver
    /// without selector 92, or before the unit has been read.
    func getSaffireNickname(_ guid: UInt64) -> String? {
        guard isConnected, connection != 0, guid != 0 else { return nil }
        var input = guid
        var bytes = [UInt8](repeating: 0, count: 64)
        var size = bytes.count
        let status = bytes.withUnsafeMutableBytes { buffer in
            IOConnectCallMethod(connection, UnitGroupMethod.getNickname.rawValue, &input, 1, nil, 0,
                                nil, nil, buffer.baseAddress, &size)
        }
        guard status == KERN_SUCCESS else { return nil }
        return String(decoding: bytes.prefix(min(size, bytes.count)), as: UTF8.self)
    }

    /// Renames the unit. The driver writes the name and then publishes the
    /// unit's audio device again under it, so its audio stops briefly.
    func setSaffireNickname(_ guid: UInt64, name: String) -> kern_return_t {
        guard isConnected, connection != 0, guid != 0 else { return kIOReturnNotReady }
        let bytes = Array(name.utf8)
        guard bytes.count <= SaffireNickname.maxBytes else { return kIOReturnBadArgument }
        var input = guid
        return bytes.withUnsafeBytes { buffer in
            IOConnectCallMethod(connection, UnitGroupMethod.setNickname.rawValue, &input, 1,
                                buffer.baseAddress, bytes.count, nil, nil, nil, nil)
        }
    }

    /// nil without a connection. A driver without selectors 86/87 reports no
    /// sync sources.
    func getSaffireUnitGroup() -> SaffireUnitGroupState? {
        guard isConnected, connection != 0 else { return nil }
        var output = [UInt64](repeating: 0, count: 8)
        var count = UInt32(output.count)
        guard IOConnectCallScalarMethod(connection, UnitGroupMethod.getState.rawValue, nil, 0,
                                        &output, &count) == KERN_SUCCESS, count >= 3 else { return nil }
        var state = SaffireUnitGroupState()
        state.master = output[0]
        state.preferred = output[1] == UInt64.max ? nil : output[1]
        let members = Int(min(output[2], UInt64(count - 3)))
        state.members = Array(output[3..<(3 + members)])
        var sync = [UInt64](repeating: 0, count: 2)
        var syncCount = UInt32(sync.count)
        if IOConnectCallScalarMethod(connection, UnitGroupMethod.getSync.rawValue, nil, 0,
                                     &sync, &syncCount) == KERN_SUCCESS, syncCount >= 2 {
            state.sync = UInt32(truncatingIfNeeded: sync[0])
            state.syncMask = UInt32(truncatingIfNeeded: sync[1])
        }
        var combined: UInt64 = 0
        var combinedCount: UInt32 = 1
        if IOConnectCallScalarMethod(connection, UnitGroupMethod.getCombined.rawValue, nil, 0,
                                     &combined, &combinedCount) == KERN_SUCCESS, combinedCount >= 1 {
            state.combined = combined != 0
        }
        for guid in state.members {
            if let clock = getSaffireUnitClock(guid) { state.clocks[guid] = clock }
        }
        return state
    }

    /// nil from a driver without selector 90, or for a unit it has no clock for.
    func getSaffireUnitClock(_ guid: UInt64) -> SaffireUnitClock? {
        guard isConnected, connection != 0, guid != 0 else { return nil }
        var input = guid
        var output = [UInt64](repeating: 0, count: 2)
        var count = UInt32(output.count)
        guard IOConnectCallScalarMethod(connection, UnitGroupMethod.getUnitClock.rawValue, &input, 1,
                                        &output, &count) == KERN_SUCCESS, count >= 2 else { return nil }
        return SaffireUnitClock(source: UInt32(truncatingIfNeeded: output[0]),
                                lock: SaffireUnitClock.Lock(rawValue: UInt32(truncatingIfNeeded: output[1])) ?? .unknown)
    }

    func setSaffireUnitGroupMaster(_ guid: UInt64) -> kern_return_t {
        guard isConnected, connection != 0, guid != 0 else { return kIOReturnNotReady }
        var input = guid
        return IOConnectCallScalarMethod(connection, UnitGroupMethod.setMaster.rawValue, &input, 1, nil, nil)
    }

    func setSaffireCombinedDevice(_ enabled: Bool) -> kern_return_t {
        guard isConnected, connection != 0 else { return kIOReturnNotReady }
        var input: UInt64 = enabled ? 1 : 0
        return IOConnectCallScalarMethod(connection, UnitGroupMethod.setCombined.rawValue, &input, 1, nil, nil)
    }

    func setSaffireUnitGroupSync(_ source: UInt32) -> kern_return_t {
        guard isConnected, connection != 0 else { return kIOReturnNotReady }
        var input = UInt64(source)
        return IOConnectCallScalarMethod(connection, UnitGroupMethod.setSync.rawValue, &input, 1, nil, nil)
    }
}

/// The group as the driver runs it, and the saved choice it is given back.
/// Refreshed with the device list; a change of master or sync source restarts
/// the group's audio.
@MainActor final class SaffireUnitGroupSettings: ObservableObject {
    @Published private(set) var state = SaffireUnitGroupState()
    @Published private(set) var choice: SaffireUnitGroupChoice
    @Published private(set) var error: String?
    /// Unit names by GUID, from the device list.
    @Published var names: [UInt64: String] = [:]
    private let defaults: UserDefaults
    private let queue = DispatchQueue(label: "be.kdbo.saffire.unitgroup")
    private var reading = false
    private weak var connector: ASFWDriverConnector?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        choice = SaffireUnitGroupChoice(defaults: defaults)
    }

    func name(_ guid: UInt64) -> String {
        names[guid] ?? String(format: "%016llX", guid)
    }

    func reset() {
        if state != SaffireUnitGroupState() { state = SaffireUnitGroupState() }
        SaffireAudioDeviceDirectory.shared.update(members: [], master: 0, combined: false)
    }

    /// Reads the group and gives the driver whatever of the saved choice it lacks.
    func refresh(_ connector: ASFWDriverConnector) {
        self.connector = connector
        guard !reading else { return }
        guard connector.isConnected else { reset(); return }
        reading = true
        let choice = choice
        queue.async { [weak self] in
            var failure: String?
            var state = connector.getSaffireUnitGroup()
            if var current = state {
                if let combined = choice.pendingCombined(current) {
                    let status = connector.setSaffireCombinedDevice(combined)
                    if status == KERN_SUCCESS { current.combined = combined }
                    else { failure = "Could not change how the units are published (\(connector.interpretIOReturn(status)))" }
                }
                if let master = choice.pendingMaster(current) {
                    let status = connector.setSaffireUnitGroupMaster(master)
                    if status == KERN_SUCCESS { current.master = master }
                    else { failure = "Could not make \(String(format: "%016llX", master)) the Sync Master (\(connector.interpretIOReturn(status)))" }
                }
                if let sync = choice.pendingSync(current) {
                    let status = connector.setSaffireUnitGroupSync(sync)
                    if status == KERN_SUCCESS { current.sync = sync }
                    else { failure = "Could not change the sync source (\(connector.interpretIOReturn(status)))" }
                }
                state = current
            }
            DispatchQueue.main.async {
                guard let self else { return }
                self.reading = false
                if let state, self.state != state { self.state = state }
                if self.error != failure { self.error = failure }
                if let state {
                    SaffireAudioDeviceDirectory.shared.update(members: state.members, master: state.master,
                                                              combined: state.combined ?? false)
                }
            }
        }
    }

    func chooseMaster(_ guid: UInt64) {
        choice.master = guid
        choice.save(to: defaults)
        if let connector { refresh(connector) }
    }

    func chooseCombined(_ combined: Bool) {
        choice.combined = combined
        choice.save(to: defaults)
        if let connector { refresh(connector) }
    }

    func chooseSync(_ source: UInt32) {
        choice.sync = source
        choice.save(to: defaults)
        if let connector { refresh(connector) }
    }
}
