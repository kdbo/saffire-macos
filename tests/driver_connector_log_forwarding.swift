import Foundation

private func message(_ text: String) -> DriverConnectorLogMessage {
    DriverConnectorLogMessage(timestamp: Date(), level: .info, message: text)
}

private func checkCursorForwardsOnlyNewLines() {
    let store = DriverConnectorLogStore(maxEntries: 100)
    var cursor = DriverConnectorLogCursor()
    var forwarded: [String] = []
    for index in 0..<100 {
        forwarded += cursor.newMessages(in: store.append(message("line \(index)"))).map(\.message)
    }
    precondition(forwarded == (0..<100).map { "line \($0)" },
                 "Each line must be forwarded exactly once, not the whole buffer per line")

    // A full buffer that rolls over still yields only the line just added.
    let fresh = cursor.newMessages(in: store.append(message("line 100")))
    precondition(fresh.map(\.message) == ["line 100"], "A rolled buffer must forward only its new tail")

    // Republishing an unchanged buffer forwards nothing.
    precondition(cursor.newMessages(in: store.messages).isEmpty, "An unchanged buffer must forward nothing")
}

private func checkCursorRecoversAfterClear() {
    let store = DriverConnectorLogStore(maxEntries: 4)
    var cursor = DriverConnectorLogCursor()
    _ = cursor.newMessages(in: store.append(message("before")))
    store.clear()
    precondition(cursor.newMessages(in: store.messages).isEmpty, "A cleared buffer has nothing to forward")
    let fresh = cursor.newMessages(in: store.append(message("after")))
    precondition(fresh.map(\.message) == ["after"], "Lines after a clear must still be forwarded")
}

private func checkCursorForwardsBacklogWhenItsLastLineIsGone() {
    // When more lines arrive than the buffer holds between two publications,
    // the cursor's last line is evicted; the whole buffer is then new.
    let store = DriverConnectorLogStore(maxEntries: 3)
    var cursor = DriverConnectorLogCursor()
    _ = cursor.newMessages(in: store.append(message("seen")))
    for index in 0..<5 { _ = store.append(message("burst \(index)")) }
    let fresh = cursor.newMessages(in: store.messages)
    precondition(fresh.map(\.message) == ["burst 2", "burst 3", "burst 4"], "An evicted cursor must forward the buffer")
}

private func checkBurstOfStatusUpdatesRunsOneFetchAndOneTrailingFetch() {
    var refresh = RefreshCoalescer(interval: 0.25)
    precondition(refresh.request(at: 10.0) == .run, "The first update must fetch immediately")
    for step in 1...200 {
        precondition(refresh.request(at: 10.0 + Double(step) * 0.0005) == .ignore,
                     "Updates during a running fetch must not start another")
    }
    // The fetch took 0.1 s; the updates it absorbed need one trailing fetch,
    // delayed until the interval has passed.
    guard case .wait(let delay) = refresh.finished(at: 10.1) else {
        preconditionFailure("Updates absorbed by a running fetch need a trailing fetch")
    }
    precondition(abs(delay - 0.15) < 1e-9, "The trailing fetch must wait out the interval, got \(delay)")
    precondition(refresh.request(at: 10.2) == .ignore, "A waiting refresh must not schedule a second timer")
    precondition(refresh.timerFired(at: 10.25) == .run, "The timer must start the trailing fetch")
    precondition(refresh.finished(at: 10.3) == .ignore, "Nothing new arrived, so no further fetch")
}

private func checkQuietUpdatesFetchEachTime() {
    var refresh = RefreshCoalescer(interval: 0.25)
    for second in 0..<5 {
        let now = Double(second)
        precondition(refresh.request(at: now) == .run, "Updates a second apart must each fetch")
        precondition(refresh.finished(at: now + 0.05) == .ignore, "A lone update needs no trailing fetch")
    }
}

private func checkStrayCallbacksAreIgnored() {
    var refresh = RefreshCoalescer(interval: 0.25)
    precondition(refresh.finished(at: 1) == .ignore, "Finishing without a running fetch is a no-op")
    precondition(refresh.timerFired(at: 1) == .ignore, "A timer without a waiting request is a no-op")
    precondition(refresh.request(at: 1) == .run, "A stray callback must not block the next fetch")
}

@main struct ConnectorLogForwardingChecks {
    static func main() {
        checkCursorForwardsOnlyNewLines()
        checkCursorRecoversAfterClear()
        checkCursorForwardsBacklogWhenItsLastLineIsGone()
        checkBurstOfStatusUpdatesRunsOneFetchAndOneTrailingFetch()
        checkQuietUpdatesFetchEachTime()
        checkStrayCallbacksAreIgnored()
        print("connector log forwarding checks passed")
    }
}
