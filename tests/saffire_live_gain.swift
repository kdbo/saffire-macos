import Foundation

nonisolated private final class GainReply: @unchecked Sendable {
    private let lock = NSLock()
    private var result: Result<SaffireMixerSnapshot, Error>?
    private let ready = DispatchSemaphore(value: 0)
    func complete(_ value: Result<SaffireMixerSnapshot, Error>) {
        lock.lock(); result = value; lock.unlock()
        ready.signal()
    }
    func wait() -> Result<SaffireMixerSnapshot, Error> {
        precondition(ready.wait(timeout: .now() + 5) == .success,
                     "Gain progress must not depend on the blocked main queue")
        lock.lock(); defer { lock.unlock() }
        return result!
    }
}

@main struct LiveGainTests {
    private static func begin(_ bus: ASFWDriverConnector, _ cells: [SaffireGainChange],
                      cancelled: Bool = false) throws -> (SaffireLiveGainTarget, GainReply) {
        let snapshot = try bus.readSaffireMixer()
        let target = try SaffireLiveGainTarget(cells)
        if cancelled { target.cancel() }
        let reply = GainReply()
        bus.streamSaffireGains(target, cached: snapshot,
                              on: DispatchQueue(label: "saffire.live-gain.test")) { reply.complete($0) }
        return (target, reply)
    }
    static func fails(_ result: Result<SaffireMixerSnapshot, Error>) {
        guard case .failure = result else { fatalError("Expected a failed/aborted gain stream") }
    }
    static func main() throws {
        var slew = SaffireGainSlew(0)
        let first = slew.advance(toward: 16384, elapsed: 0.002)
        assert(first > 0 && first < 16384, "A gain jump must pass through intermediate coefficients")
        let reversed = slew.advance(toward: 0, elapsed: 0.002)
        assert(reversed < first, "Reversal follows the new destination immediately")
        var previous = slew.value
        for _ in 0..<100 {
            let next = slew.advance(toward: 16384, elapsed: 0.002)
            assert(next >= previous && next <= 16384, "The envelope must be monotonic and never overshoot")
            previous = next
        }
        assert(slew.value == 16384, "Settling must reach the exact hardware coefficient")

        var smallGesture = SaffireGainSlew(16384)
        let smallTarget = SaffireConsole.coefficient(pow(10, 0.1 / 20))
        let smallStep = smallGesture.advance(toward: smallTarget, elapsed: 0.001)
        assert(smallStep > 16384 && smallStep < smallTarget,
               "Fast I/O must still pass through intermediate coefficients")
        assert(smallGesture.advance(toward: smallTarget, elapsed: 0.003) == smallTarget,
               "A small gesture must reach the exact destination within the short transition, without a long tail")
        var delayed = SaffireGainSlew(0)
        _ = delayed.advance(toward: 16384, elapsed: 0.001)
        assert(delayed.advance(toward: 16384, elapsed: 0.008) == 16384,
               "A hardware delay must not stretch a transition across additional stale frames")
        var fineCadence = SaffireGainSlew(0)
        for _ in 0..<4 { _ = fineCadence.advance(toward: 40000, elapsed: 0.001) }
        var coarseCadence = SaffireGainSlew(0)
        for _ in 0..<2 { _ = coarseCadence.advance(toward: 40000, elapsed: 0.002) }
        assert(fineCadence.value == 40000 && coarseCadence.value == fineCadence.value,
               "The destination must be reached in elapsed time, independent of frame subdivision")

        let movingBus = ASFWDriverConnector()
        movingBus.device.modelId=5
        // Make early settling deterministic: an ACK takes longer than the
        // finite envelope, so the fourth read can be final verification.
        movingBus.writeDelay = 0.008
        let movingSnapshot = try movingBus.readSaffireMixer()
        let movingTarget = try SaffireLiveGainTarget([.init(output: 0, input: 0, value: 16000)])
        let movingReply = GainReply()
        var movingReads = 0 // worker queue only
        var acceptedUpdates = 0
        var rejectedUpdates = 0
        var lastAccepted: UInt16 = 16000
        var firstWriteAfterReads: Int?
        var firstApplied: UInt16?
        let destinations: [UInt16] = [8000, 4000, 12000, 6000]
        movingBus.onRead = { address, _ in
            guard address == movingBus.ext + 0x68 else { return }
            movingReads += 1
            if movingReads <= destinations.count {
                let destination = destinations[movingReads - 1]
                let update = try! movingTarget.update([
                    .init(output: 0, input: 0, value: destination),
                    .init(output: 15, input: 17, value: 2048),
                ])
                if update != nil {
                    lastAccepted = destination
                    acceptedUpdates += 1
                } else {
                    rejectedUpdates += 1
                }
            }
        }
        movingBus.onWrite = { _, data in
            if firstWriteAfterReads == nil {
                firstWriteAfterReads = movingReads
                firstApplied = UInt16(truncatingIfNeeded: SaffireWire.word(data, 0))
            }
        }
        movingBus.streamSaffireGains(movingTarget, cached: movingSnapshot,
                                    on: DispatchQueue(label: "saffire.moving-read.test")) { movingReply.complete($0) }
        let movingResult = try movingReply.wait().get()
        assert(firstWriteAfterReads == 1,
               "Pointer changes during reads must not discard fresh reads and starve the first gain write")
        assert(firstApplied! > 0 && firstApplied! < destinations[0],
               "The first frame must use the destination that arrived during its read, not the old 16000 destination")
        assert(acceptedUpdates >= 2 && rejectedUpdates == 1,
               "The fixture must cover both live retargeting and a late update during closed final verification")
        assert(movingResult.gain(output: 0, input: 0) == lastAccepted,
               "The latest accepted destination must win; an update rejected after closure belongs to a new stream")
        assert(movingResult.gain(output: 15, input: 17) == 2048,
               "A newly added cell outside the current window must complete before final verification")
        movingBus.onRead = nil
        movingBus.onWrite = nil

        let bus = ASFWDriverConnector()
        let leftOffset = 4 + 2 * 4
        let rightOffset = 4 + (18 + 3) * 4
        let neighbourOffset = 4 + 9 * 4
        bus.word(bus.ext + 0x64 + UInt64(leftOffset), 0xabcd0000)
        bus.word(bus.ext + 0x64 + UInt64(neighbourOffset), 0xbeef1234)
        let firstWrite = DispatchSemaphore(value: 0)
        let releaseWrite = DispatchSemaphore(value: 0)
        var paused = false // writer queue only
        bus.onWrite = { _, _ in
            if !paused {
                paused = true
                // An unrelated controller changes a gap cell during the drag.
                bus.word(bus.ext + 0x64 + UInt64(neighbourOffset), 0xbeef4321)
                firstWrite.signal()
                precondition(releaseWrite.wait(timeout: .now() + 2) == .success)
            }
        }
        let (target, reply) = try begin(bus, [.init(output: 0, input: 2, value: 16384),
                                            .init(output: 1, input: 3, value: 16384)])
        precondition(firstWrite.wait(timeout: .now() + 2) == .success)
        // The simulated ACK is blocked. Target publication must still finish;
        // both a reversal and a different fader merge into the active stream.
        let merged = try target.update([.init(output: 0, input: 2, value: 4096),
                                        .init(output: 0, input: 5, value: 8192)])
        assert(merged?.count == 3)
        releaseWrite.signal()
        let result = try reply.wait().get()
        assert(result.gain(output: 0, input: 2) == 4096 && result.gain(output: 1, input: 3) == 16384)
        assert(result.gain(output: 0, input: 5) == 8192, "Updating one fader must preserve the other fader's target")
        assert(SaffireWire.word(result.mixer, leftOffset) == 0xabcd1000, "Reserved coefficient bits must survive every frame")
        assert(SaffireWire.word(result.mixer, neighbourOffset) == 0xbeef4321, "Fresh window reads must preserve a concurrently changed neighbour")
        let values = bus.writes.compactMap { address, data -> UInt32? in
            let start = Int(address - bus.ext) - 0x64
            guard start <= leftOffset, leftOffset + 4 <= start + data.count else { return nil }
            return SaffireWire.word(data, leftOffset - start) & 0xffff
        }
        assert(values.count >= 2 && values.count <= 6 && values.max()! < 16384,
               "The obsolete endpoint must never be completed before following the reversed target")
        assert(bus.writes.allSatisfy { $0.0 != bus.ext + 0x5c && $0.0 != bus.ext + 0x6dcc },
               "A live fader must never save flash or send a router/application command")
        let late = try target.update([.init(output: 0, input: 2, value: 0)])
        assert(late == nil,
               "A completed stream must reject late targets so the caller can queue a new stream")

        let bad = ASFWDriverConnector(); bad.corruptReadback = true
        let (badTarget, badReply) = try begin(bad, [.init(output: 0, input: 0, value: 16384)])
        fails(badReply.wait())
        assert(badTarget.snapshot().cancelled && bad.writes.count == 1,
               "A mismatched frame must stop immediately, not retry indefinitely")
        let reset = ASFWDriverConnector(); reset.resetAfterWrite = true
        let (_, resetReply) = try begin(reset, [.init(output: 0, input: 0, value: 16384)])
        fails(resetReply.wait())
        assert(reset.writes.count == 1, "A bus reset must stop subsequent ramp frames")
        let cancelled = ASFWDriverConnector()
        let (_, cancelledReply) = try begin(cancelled, [.init(output: 0, input: 0, value: 16384)], cancelled: true)
        fails(cancelledReply.wait())
        assert(cancelled.writes.isEmpty, "A cancelled session must not issue a gain write")
        assert(SaffireWire.word(result.mixer, rightOffset) == 16384)
        bus.onWrite = nil
        print("Live gain: bounded transition time, slow-frame following, moving reads, new windows, ACK-independent reversal, fresh neighbours, final verification and cancellation passed")
    }
}
