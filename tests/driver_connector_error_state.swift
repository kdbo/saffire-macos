import Foundation
import Combine

@MainActor private final class ErrorObserver: ObservableObject {
    @Published var message: String?
    let state = DriverConnectorErrorState()

    func publish(_ value: String?) {
        precondition(Thread.isMainThread, "UI publication escaped the main thread")
        if message != value { message = value }
    }
}

@main struct ConnectorErrorChecks {
    @MainActor static func main() {
        let observer = ErrorObserver()
        var notifications = 0
        let subscription = observer.objectWillChange.sink {
            precondition(Thread.isMainThread, "Combine notified AppKit off main")
            notifications += 1
        }
        let state = observer.state
        let finished = DispatchSemaphore(value: 0)
        DispatchQueue(label: "be.kdbo.saffire.mixer.test").async {
            state.set("transaction pending", publish: observer.publish)
            precondition(state.value == "transaction pending", "Caller must see its error synchronously")
            state.set(nil, publish: observer.publish)
            state.set("read timed out", publish: observer.publish)
            for _ in 0..<100 { state.set("read timed out", publish: observer.publish) }
            finished.signal()
        }
        precondition(finished.wait(timeout: .now() + 2) == .success,
                     "A worker must not block waiting for the main queue")
        precondition(notifications == 0, "Worker mutated the UI publisher")
        let deadline = Date().addingTimeInterval(2)
        while notifications == 0 && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
        precondition(observer.message == "read timed out" && notifications == 1,
                     "Queued stale errors must coalesce to the latest value")

        DispatchQueue.concurrentPerform(iterations: 1000) { index in
            state.set("failure \(index)", publish: observer.publish)
            _ = state.value
        }
        state.set(nil, publish: observer.publish)
        let clearDeadline = Date().addingTimeInterval(2)
        while observer.message != nil && Date() < clearDeadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
        precondition(state.value == nil && observer.message == nil,
                     "A reconnect clear must survive queued older failures")
        withExtendedLifetime(subscription) {}
        print("Connector errors: worker reads, main-thread publication and reconnect ordering passed")
    }
}
