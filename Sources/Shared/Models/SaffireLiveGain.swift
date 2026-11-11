import Foundation

// Main/UI publishes destinations; only the serial mixer queue performs I/O.
// Updating a destination never waits for an earlier coefficient/readback.
nonisolated final class SaffireLiveGainTarget: @unchecked Sendable {
    struct Snapshot: Sendable {
        let cells: [SaffireGainChange]
        let revision: UInt64
        let updatedAt: TimeInterval
        let acceptingUpdates: Bool
        let cancelled: Bool
        let held: Bool
    }
    private let lock = NSLock()
    private var cells: [Int: SaffireGainChange]
    private var revision: UInt64 = 0
    private var updatedAt = ProcessInfo.processInfo.systemUptime
    private var acceptingUpdates = true
    private var cancelled = false
    private var held = false

    init(_ initial: [SaffireGainChange]) throws {
        try SaffireGainChange.validate(initial)
        cells = Dictionary(uniqueKeysWithValues: initial.map { ($0.offset, $0) })
    }
    func update(_ incoming: [SaffireGainChange]) throws -> [SaffireGainChange]? {
        try SaffireGainChange.validate(incoming)
        lock.lock(); defer { lock.unlock() }
        guard acceptingUpdates, !cancelled else { return nil }
        for cell in incoming { cells[cell.offset] = cell }
        revision &+= 1
        updatedAt = ProcessInfo.processInfo.systemUptime
        return cells.values.sorted { $0.offset < $1.offset }
    }
    func snapshot() -> Snapshot {
        lock.lock(); defer { lock.unlock() }
        return Snapshot(cells: cells.values.sorted { $0.offset < $1.offset },
                        revision: revision, updatedAt: updatedAt,
                        acceptingUpdates: acceptingUpdates, cancelled: cancelled, held: held)
    }
    // A fader drag pauses whenever the hand does. Closing the stream at every
    // pause made each new pointer move start a fresh stream and republish the
    // whole console, which blocked the UI, the meters and the audible gain
    // until the drag ended. Hold keeps the stream open until release.
    func hold() {
        lock.lock(); defer { lock.unlock() }
        held = true
    }
    func release() {
        lock.lock(); defer { lock.unlock() }
        held = false
    }
    // Stop accepting targets before routing/mute/another mix takes its turn.
    // The last accepted destination is still reached and verified.
    func freeze() {
        lock.lock(); defer { lock.unlock() }
        acceptingUpdates = false
    }
    func cancel() {
        lock.lock(); defer { lock.unlock() }
        cancelled = true
        acceptingUpdates = false
    }
    func close(ifRevision expected: UInt64) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard !cancelled, revision == expected else { return false }
        acceptingUpdates = false
        return true
    }
}

// Host-side coefficient dezippering, not an invented device register. Rebase
// from the last sent value when the pointer reverses; never run an old ramp out.
nonisolated struct SaffireGainSlew: Sendable {
    private(set) var current: Double
    private var destination: UInt16
    private var remaining: TimeInterval = 0
    init(_ coefficient: UInt16) {
        current = Double(coefficient)
        destination = coefficient
    }
    var value: UInt16 { UInt16(max(0, min(65535, current.rounded()))) }
    mutating func advance(toward target: UInt16, elapsed: TimeInterval) -> UInt16 {
        if destination != target {
            destination = target
            remaining = 0.004
        }
        guard remaining > 0 else { return value }
        // Finish a short transition in real elapsed time. An exponential tail
        // plus a per-frame time cap kept chasing old targets over many ACKs.
        // After slow I/O, follow the latest destination rather than stretching
        // the transition further. All arithmetic stays within both endpoints.
        let duration = elapsed.isFinite ? min(remaining, max(0, elapsed)) : 0
        current += (Double(target) - current) * (duration / remaining)
        remaining -= duration
        if remaining <= 0 { current = Double(target) }
        return value
    }
}

// Queue-confined state machine. Each frame yields the serial mixer queue so a
// bounded meter read can run, but UI/main-queue delivery is not in the gain loop.
nonisolated final class SaffireLiveGainWriter: @unchecked Sendable {
    typealias Completion = @Sendable (Result<SaffireMixerSnapshot, Error>) -> Void
    private let target: SaffireLiveGainTarget
    private let queue: DispatchQueue
    private let read: @Sendable (Range<Int>) throws -> Data
    private let write: @Sendable (Range<Int>, Data) throws -> Void
    private let completion: Completion
    private var result: SaffireMixerSnapshot
    private var ramps: [Int: SaffireGainSlew] = [:]
    private var advancedAt: [Int: TimeInterval] = [:]
    private var settledRevision: UInt64?
    private var completed = false
    private let startedAt = ProcessInfo.processInfo.systemUptime
    private var progressedAt = ProcessInfo.processInfo.systemUptime
    private var writeCount = 0
    private var maxWriteTime: TimeInterval = 0
    private var maxReadTime: TimeInterval = 0
    private var maxFrameGap: TimeInterval = 0
    private var lastStepAt: TimeInterval?

    init(target: SaffireLiveGainTarget, snapshot: SaffireMixerSnapshot, queue: DispatchQueue,
         read: @escaping @Sendable (Range<Int>) throws -> Data,
         write: @escaping @Sendable (Range<Int>, Data) throws -> Void,
         completion: @escaping Completion) {
        self.target = target; self.result = snapshot; self.queue = queue
        self.read = read; self.write = write; self.completion = completion
    }
    func start() { queue.async { self.step() } }

    private func later() {
        // The 2 ms frame period includes I/O time. Do not add another 2 ms
        // after every ACK, and do not queue missed frames to catch up later.
        let now = ProcessInfo.processInfo.systemUptime
        let delay = max(0, (lastStepAt ?? now) + 0.002 - now)
        queue.asyncAfter(deadline: .now() + delay) { self.step() }
    }
    private func step() {
        guard !completed else { return }
        let tick = ProcessInfo.processInfo.systemUptime
        if let lastStepAt { maxFrameGap = max(maxFrameGap, tick - lastStepAt) }
        lastStepAt = tick
        do {
            let requested = target.snapshot()
            guard !requested.cancelled else {
                throw SaffireMixerError.unavailable("The live gain update was cancelled.")
            }
            try SaffireGainChange.validate(requested.cells)
            try result.validateReverbSends(requested.cells)
            guard requested.cells.allSatisfy({ $0.output < Int(result.caps.mixerOutputCount) }) else {
                throw SaffireMixerError.unavailable("This mix is unavailable on the selected model at the active sample rate.")
            }
            if settledRevision == requested.revision {
                // A held stream outlives drag pauses; a pointer that has not
                // moved for a second (a lost release) still closes it.
                let idle = ProcessInfo.processInfo.systemUptime - requested.updatedAt
                if !requested.acceptingUpdates || idle >= (requested.held ? 1.0 : 0.05) {
                    if target.close(ifRevision: requested.revision) {
                        try verify(requested.cells)
                        finish(.success(result))
                        return
                    }
                }
                later()
                return
            }
            let now = ProcessInfo.processInfo.systemUptime
            // A slow ACK still represents forward progress. Pointer age alone
            // incorrectly cancels a valid multi-frame ramp on a loaded host.
            // Bound both inactivity and the total time for an unchanged goal;
            // individual connector reads/writes retain their own deadlines.
            guard now - max(progressedAt, requested.updatedAt) < 0.75,
                  now - requested.updatedAt < 5 else {
                throw SaffireMixerError.unavailable("Live gain update did not settle in time. Refresh before retrying.")
            }

            for range in try SaffireGainChange.windows(requested.cells) {
                // Preserve every unrelated gain and reserved bit, including
                // cells between the left/right entries of a stereo control.
                let beforeRead = ProcessInfo.processInfo.systemUptime
                var fresh = try read(range)
                maxReadTime = max(maxReadTime, ProcessInfo.processInfo.systemUptime - beforeRead)
                guard fresh.count == range.count else {
                    throw SaffireMixerError.unavailable("Incomplete live mixer read.")
                }
                result.mixer.replaceSubrange(range, with: fresh)
                // Read the pointer destination after I/O. Discarding a valid
                // read whenever the pointer moved can starve writes during a
                // continuous drag. Newly added cells outside this window get
                // their fresh window on the next frame.
                let latest = target.snapshot()
                guard !latest.cancelled else {
                    throw SaffireMixerError.unavailable("The live gain update was cancelled.")
                }
                let now = ProcessInfo.processInfo.systemUptime
                var proposed: [Int: SaffireGainSlew] = [:]
                var changed = false
                for cell in latest.cells where range.contains(cell.offset) {
                    let actual = UInt16(truncatingIfNeeded: SaffireWire.word(fresh, cell.offset - range.lowerBound))
                    var ramp = ramps[cell.offset] ?? SaffireGainSlew(actual)
                    // This fresh read also verifies the preceding frame, so
                    // eliminating its separate readback never hides a failure.
                    guard ramp.value == actual else {
                        throw SaffireMixerError.unavailable("Live gain readback mismatch. Some changes may have applied; refresh before retrying.")
                    }
                    let elapsed = now - (advancedAt[cell.offset] ?? (now - 0.002))
                    let next = ramp.advance(toward: cell.value, elapsed: elapsed)
                    proposed[cell.offset] = ramp
                    if next != actual {
                        changed = true
                        SaffireWire.replace(&fresh, at: cell.offset - range.lowerBound,
                                            mask: 0xffff, value: UInt32(next))
                    }
                }
                guard !target.snapshot().cancelled else {
                    throw SaffireMixerError.unavailable("The live gain update was cancelled.")
                }
                if changed {
                    let beforeWrite = ProcessInfo.processInfo.systemUptime
                    try write(range, fresh)
                    progressedAt = ProcessInfo.processInfo.systemUptime
                    maxWriteTime = max(maxWriteTime, progressedAt - beforeWrite)
                    writeCount += 1
                    result.mixer.replaceSubrange(range, with: fresh)
                }
                for (offset, ramp) in proposed { ramps[offset] = ramp; advancedAt[offset] = now }
            }
            let final = target.snapshot()
            if final.cells.allSatisfy({ ramps[$0.offset]?.value == $0.value }) {
                settledRevision = final.revision
            }
            later()
        } catch {
            target.cancel()
            finish(.failure(error))
        }
    }
    private func verify(_ cells: [SaffireGainChange]) throws {
        for range in try SaffireGainChange.windows(cells) {
            guard !target.snapshot().cancelled else {
                throw SaffireMixerError.unavailable("The live gain update was cancelled.")
            }
            let actual = try read(range)
            guard actual.count == range.count, cells.filter({ range.contains($0.offset) }).allSatisfy({ cell in
                SaffireWire.word(actual, cell.offset - range.lowerBound) & 0xffff == UInt32(cell.value)
            }) else {
                throw SaffireMixerError.unavailable("Live gain readback mismatch. Refresh before retrying.")
            }
            result.mixer.replaceSubrange(range, with: actual)
        }
    }
    private func finish(_ result: Result<SaffireMixerSnapshot, Error>) {
        guard !completed else { return }
        completed = true
        if ProcessInfo.processInfo.environment["SAFFIRE_CONTROL_TIMING"] == "1" {
            print(String(format: "[SaffireControl] gain stream: writes=%d elapsed=%.1fms maxRead=%.1fms maxWrite=%.1fms maxGap=%.1fms result=%@",
                         writeCount, (ProcessInfo.processInfo.systemUptime - startedAt) * 1000,
                         maxReadTime * 1000, maxWriteTime * 1000, maxFrameGap * 1000,
                         String(describing: result.map { _ in "verified" })))
        }
        completion(result)
    }
}
