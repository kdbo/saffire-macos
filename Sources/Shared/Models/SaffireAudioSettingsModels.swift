import Foundation

nonisolated struct SaffireClockOption: Equatable, Sendable, Identifiable {
    let id: UInt32
    let name: String
}

nonisolated struct SaffireAudioSettingsState: Equatable, Sendable {
    var available = false
    var sampleRate: Double?
    var sampleRates: [Double] = []
    var canSetRate = false
    var clockSource: UInt32?
    var clockSources: [SaffireClockOption] = []
    var canSetClockSource = false
    var bufferFrames: UInt32?
    var bufferChoices: [UInt32] = []
    var defaultBufferFrames: UInt32?
    var canSetBuffer = false
    var running = false
    var pendingDescription: String?
}

// A saved default is applied once on binding an idle device or on an explicit
// idle selection. A client notification never causes it to be reasserted.
nonisolated struct SaffireBufferDefaultPolicy {
    private(set) var frames: UInt32?
    init(frames: UInt32? = nil) { self.frames = frames }
    func onBind(running: Bool) -> UInt32? { running ? nil : frames }
    mutating func choose(_ frames: UInt32, running: Bool) -> UInt32? {
        self.frames = frames
        return running ? nil : frames
    }
}

extension Notification.Name {
    static let saffireAudioDeviceDirectoryChanged = Notification.Name("SaffireAudioDeviceDirectoryChanged")
}

/// Which Core Audio device carries a Saffire's audio settings: its own
/// ("ASFW-<GUID>"), its unit group's combined device on the master's page
/// ("ASFW-Saffire-<lowest member GUID>", as the driver names it), or none on a
/// follower's page, which the master's device carries.
nonisolated final class SaffireAudioDeviceDirectory: @unchecked Sendable {
    static let shared = SaffireAudioDeviceDirectory()
    enum Role: Equatable { case own, groupMaster, follower(master: UInt64) }
    private struct Group: Equatable {
        let members: [UInt64]
        let master: UInt64
    }

    private let lock = NSLock()
    private var groups: [UInt64: Group] = [:]

    func update(members: [UInt64], master: UInt64, combined: Bool, registryEntryID: UInt64? = nil) {
        let key = registryEntryID ?? 0
        let group = combined && members.count > 1 ? Group(members: members, master: master) : nil
        lock.lock()
        let changed = groups[key] != group
        groups[key] = group
        lock.unlock()
        guard changed else { return }
        let post = { NotificationCenter.default.post(name: .saffireAudioDeviceDirectoryChanged, object: nil) }
        if Thread.isMainThread { post() } else { DispatchQueue.main.async(execute: post) }
    }

    private func group(for guid: UInt64) -> Group? {
        lock.lock()
        defer { lock.unlock() }
        return groups.values.first { $0.members.contains(guid) }
    }

    func role(for guid: UInt64) -> Role {
        guard let group = group(for: guid) else { return .own }
        return guid == group.master ? .groupMaster : .follower(master: group.master)
    }

    func uid(for guid: UInt64) -> String? {
        guard let group = group(for: guid) else { return String(format: "ASFW-%016llX", guid) }
        guard group.master == guid else { return nil }
        return String(format: "ASFW-Saffire-%016llX", group.members.min() ?? guid)
    }
}
