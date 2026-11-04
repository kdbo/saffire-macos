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
