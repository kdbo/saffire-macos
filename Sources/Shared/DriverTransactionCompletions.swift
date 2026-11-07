// SPDX-License-Identifier: Apache-2.0
import Foundation

/// Wakes threads that wait for a user-client transaction result when the
/// driver reports a completion. Polling every millisecond for each meter and
/// control transaction kept the Control Panel at ~200 wakes/s. A notification
/// only says that some transaction finished, so a waiter still fetches its own
/// result; the bounded wait keeps polling as the fallback for a listener that
/// is unavailable or a message that never arrives.
final class DriverTransactionCompletions: @unchecked Sendable {
    private let condition = NSCondition()
    private var completions: UInt64 = 0
    private var listening = false
    /// Fallback poll while the listener is registered.
    let listeningPoll: TimeInterval

    init(listeningPoll: TimeInterval = 0.05) {
        self.listeningPoll = listeningPoll
    }

    func setListening(_ value: Bool) {
        condition.lock()
        listening = value
        completions &+= 1
        condition.broadcast()
        condition.unlock()
    }

    func signal() {
        condition.lock()
        completions &+= 1
        condition.broadcast()
        condition.unlock()
    }

    /// Calls `poll` until it returns a value or `timeout` passes. Between
    /// attempts it sleeps until a completion arrives, or for `idlePoll` when no
    /// listener is registered.
    func await<T>(timeout: TimeInterval, idlePoll: TimeInterval = 0.001, _ poll: () -> T?) -> T? {
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            condition.lock()
            let seen = completions
            let interval = listening ? listeningPoll : max(0.001, idlePoll)
            condition.unlock()
            if let value = poll() { return value }
            let now = Date()
            guard now < deadline else { return nil }
            condition.lock()
            // A completion that arrived during `poll` already changed the count.
            if completions == seen {
                _ = condition.wait(until: min(deadline, now.addingTimeInterval(interval)))
            }
            condition.unlock()
        }
    }
}
