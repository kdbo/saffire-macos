import Foundation

/// Transport failures are readable immediately by their caller, but may only
/// invalidate SwiftUI/AppKit on the main queue. No hardware I/O runs here.
nonisolated final class DriverConnectorErrorState: @unchecked Sendable {
    private let lock = NSLock()
    private var storedValue: String?

    var value: String? {
        lock.lock()
        defer { lock.unlock() }
        return storedValue
    }

    func set(_ value: String?, publish: @escaping @MainActor (String?) -> Void) {
        lock.lock()
        guard storedValue != value else {
            lock.unlock()
            return
        }
        storedValue = value
        lock.unlock()

        // Never sync onto main: the UI can be waiting for a transport operation.
        // Read the latest value when delivered so queued failures cannot replace
        // a newer error or a successful reconnect's clear.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            publish(self.value)
        }
    }
}
