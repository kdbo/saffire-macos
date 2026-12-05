import Foundation

@main
struct DriverTransactionCompletionsTests {
    static func main() {
        // Without a listener the wait keeps the caller's poll interval.
        let idle = DriverTransactionCompletions(listeningPoll: 5)
        var attempts = 0
        var start = Date()
        let polled = idle.await(timeout: 2, idlePoll: 0.001) { () -> Int? in
            attempts += 1
            return attempts == 3 ? 7 : nil
        }
        assert(polled == 7 && attempts == 3 && Date().timeIntervalSince(start) < 1)

        // With a listener a completion wakes the waiter long before the
        // fallback poll would.
        let listening = DriverTransactionCompletions(listeningPoll: 5)
        listening.setListening(true)
        let ready = NSLock()
        var done = false
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.05) {
            ready.lock(); done = true; ready.unlock()
            listening.signal()
        }
        start = Date()
        let woken = listening.await(timeout: 3) { () -> Bool? in
            ready.lock(); defer { ready.unlock() }
            return done ? true : nil
        }
        let elapsed = Date().timeIntervalSince(start)
        assert(woken == true && elapsed < 1, "A completion must wake the waiter: \(elapsed) s")

        // A completion that lands while the result is being fetched is not lost.
        var first = true
        start = Date()
        let raced = listening.await(timeout: 3) { () -> Int? in
            if first { first = false; listening.signal(); return nil }
            return 1
        }
        assert(raced == 1 && Date().timeIntervalSince(start) < 1)

        // The fallback poll still finds a result whose notice never arrives.
        let lost = DriverTransactionCompletions(listeningPoll: 0.02)
        lost.setListening(true)
        var calls = 0
        start = Date()
        let found = lost.await(timeout: 2) { () -> Int? in
            calls += 1
            return calls == 3 ? 3 : nil
        }
        assert(found == 3 && Date().timeIntervalSince(start) < 1)

        // A missing result times out.
        start = Date()
        assert(lost.await(timeout: 0.1) { () -> Int? in nil } == nil)
        assert(Date().timeIntervalSince(start) >= 0.1)
        print("Transaction completions passed: idle polling, wake on notice, notice during fetch, lost notice and timeout.")
    }
}
