import Foundation

struct DriverConnectorLogMessage: Identifiable, Equatable {
    let id = UUID()
    let timestamp: Date
    let level: Level
    let message: String

    enum Level {
        case info, warning, error, success

        var emoji: String {
            switch self {
            case .info: return "ℹ️"
            case .warning: return "⚠️"
            case .error: return "❌"
            case .success: return "✅"
            }
        }

        var color: String {
            switch self {
            case .info: return "blue"
            case .warning: return "orange"
            case .error: return "red"
            case .success: return "green"
            }
        }
    }
}

final class DriverConnectorLogStore {
    private var buffer: BoundedDeque<DriverConnectorLogMessage>

    init(maxEntries: Int = 100) {
        buffer = BoundedDeque(capacity: maxEntries)
    }

    func append(_ message: DriverConnectorLogMessage) -> [DriverConnectorLogMessage] {
        buffer.append(message)
        return buffer.elements
    }

    var messages: [DriverConnectorLogMessage] {
        buffer.elements
    }

    func clear() {
        buffer.removeAll()
    }
}

/// Every connector log line republishes the whole buffer. Observers that keep
/// their own history must take only the lines after the last one they saw;
/// replaying the full buffer per line multiplies the main-thread work by the
/// buffer size and froze the app once two units drove the log rate up.
struct DriverConnectorLogCursor {
    private var lastForwarded: UUID?

    mutating func newMessages(in messages: [DriverConnectorLogMessage]) -> ArraySlice<DriverConnectorLogMessage> {
        defer { if let last = messages.last { lastForwarded = last.id } }
        guard let lastForwarded, let index = messages.lastIndex(where: { $0.id == lastForwarded }) else {
            return messages[...]
        }
        return messages[(index + 1)...]
    }
}

/// Collapses a burst of refresh requests. The driver publishes status on every
/// asynchronous interrupt, so with meters polling several units requests arrive
/// far faster than a snapshot fetch completes. One fetch runs at a time, fetches
/// start at most once per `interval`, and requests that arrive meanwhile fold
/// into a single trailing fetch so the last state is never missed.
struct RefreshCoalescer {
    enum Step: Equatable {
        case run
        case wait(TimeInterval)
        case ignore
    }

    private enum State {
        case idle
        case running(again: Bool)
        case waiting
    }

    let interval: TimeInterval
    private var state = State.idle
    private var lastRun = -TimeInterval.infinity

    init(interval: TimeInterval) {
        self.interval = interval
    }

    mutating func request(at now: TimeInterval) -> Step {
        switch state {
        case .idle: return schedule(at: now)
        case .running: state = .running(again: true); return .ignore
        case .waiting: return .ignore
        }
    }

    mutating func finished(at now: TimeInterval) -> Step {
        guard case .running(let again) = state else { return .ignore }
        state = .idle
        return again ? schedule(at: now) : .ignore
    }

    mutating func timerFired(at now: TimeInterval) -> Step {
        guard case .waiting = state else { return .ignore }
        state = .idle
        return schedule(at: now)
    }

    private mutating func schedule(at now: TimeInterval) -> Step {
        let delay = lastRun + interval - now
        guard delay <= 0 else {
            state = .waiting
            return .wait(delay)
        }
        state = .running(again: false)
        lastRun = now
        return .run
    }
}
