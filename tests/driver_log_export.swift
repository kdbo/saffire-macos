// Real log view model with a memory-only connector; never opens a user client.
import Foundation
import Combine

@MainActor final class ASFWDriverConnector: ObservableObject {
    @Published var isConnected = true
    var latest: UInt64 = 17338
    var oldest: UInt64 = 1
    var calls = 0
    var failingCall: Int?
    var stall = false
    var reset = false
    var advanceFrontier = false
    var overwritten = false
    var statsUnavailable = false
    var onFirstQuery: (() async -> Void)?
    func logCategoryCatalogAsync() async -> ASFWLogCategoryCatalog? { nil }
    func logRingStatsAsync() async -> ASFWLogRingStats? {
        guard !statsUnavailable else { return nil }
        return ASFWLogRingStats(totalEmitted: latest, droppedRecords: 0, latestSequence: latest,
                        oldestSequence: oldest, capacityRecords: 40000, perCategory: [:])
    }
    func queryLogRecordsAsync(_ query: ASFWLogRingQuery) async -> ASFWLogRingQueryResponse? {
        await Task.yield()
        if let hook = onFirstQuery { onFirstQuery = nil; await hook() }
        calls += 1
        if failingCall == calls { return nil }
        if advanceFrontier { latest += 100 }
        let end = min(latest, query.afterSequence + UInt64(min(512, query.maxRecords)))
        let records = end > query.afterSequence ? ((query.afterSequence + 1)...end).map {
            ASFWLogRingRecord(sequence: $0, timestampNs: $0 * 1000, category: 17,
                              level: UInt8($0 % 5), message: "record-\($0)")
        } : []
        return ASFWLogRingQueryResponse(records: records,
            nextSequence: stall ? query.afterSequence : end, latestSequence: latest,
            oldestSequence: overwritten ? latest : oldest, scannedCount: UInt32(records.count), cursorReset: reset)
    }
}

@main struct LogExportChecks {
    @MainActor static func main() async throws {
        let defaults = UserDefaults(suiteName: "saffire.log-export.tests.\(UUID().uuidString)")!
        defaults.set(16384, forKey: "driverLogViewer.capacity")
        let bus = ASFWDriverConnector()
        let vm = DriverLogViewModel(connector: bus, defaults: defaults, exportBatchPause: { await Task.yield() })
        let saved = try await vm.prepareLogExport()
        precondition(bus.calls == 32, "Must drain all batches, not just the GUI's first six")
        precondition(vm.records.count == 16384 && vm.records.first?.sequence == 955)
        precondition(vm.records.last?.sequence == 17338)
        precondition(saved.contains("historyCaughtUp=true"))
        precondition(saved.contains("cursor=17338 queriedLatest=17338"))
        precondition(!vm.isPreparingExport && vm.isPaused)
        precondition(vm.historyProgressText == "Loaded through #17338")

        let retained = ASFWDriverConnector(); retained.oldest = 16000
        let retainedVM = DriverLogViewModel(connector: retained, defaults: defaults, exportBatchPause: { await Task.yield() })
        _ = try await retainedVM.prepareLogExport()
        precondition(retainedVM.records.first?.sequence == 16000 && retainedVM.records.count == 1339)

        let moving = ASFWDriverConnector(); moving.advanceFrontier = true
        let movingVM = DriverLogViewModel(connector: moving, defaults: defaults, exportBatchPause: { await Task.yield() })
        let frozen = try await movingVM.prepareLogExport()
        precondition(moving.latest > 17338)
        precondition(movingVM.records.last?.sequence == 17338 && frozen.contains("queriedLatest=17338"),
                     "An active writer must not move the export frontier indefinitely")

        for failure in 0..<6 {
            let broken = ASFWDriverConnector()
            if failure == 0 { broken.failingCall = 7 }
            if failure == 1 { broken.stall = true }
            if failure == 2 { broken.reset = true }
            if failure == 3 { broken.isConnected = false }
            if failure == 4 { broken.overwritten = true }
            if failure == 5 { broken.statsUnavailable = true }
            let brokenVM = DriverLogViewModel(connector: broken, defaults: defaults, exportBatchPause: { await Task.yield() })
            do {
                _ = try await brokenVM.prepareLogExport()
                fatalError("Must reject incomplete exports")
            } catch {
                precondition(!brokenVM.isPreparingExport)
                precondition(brokenVM.records.isEmpty, "Failure must not publish a partial snapshot")
            }
        }
        let busy = ASFWDriverConnector()
        let busyVM = DriverLogViewModel(connector: busy, defaults: defaults, exportBatchPause: { await Task.yield() })
        var rejectedBusy = false
        busy.onFirstQuery = {
            do {
                _ = try await busyVM.prepareLogExport()
                fatalError("Must reject a concurrent export")
            } catch { rejectedBusy = true; precondition(busyVM.isPreparingExport) }
        }
        _ = try await busyVM.prepareLogExport()
        precondition(rejectedBusy && !busyVM.isPreparingExport)

        let cancelledVM = DriverLogViewModel(connector: ASFWDriverConnector(), defaults: defaults, exportBatchPause: { await Task.yield() })
        let cancelled = Task { try await cancelledVM.prepareLogExport() }
        cancelled.cancel()
        do { _ = try await cancelled.value; fatalError("Cancelled export must not succeed") }
        catch is CancellationError { precondition(!cancelledVM.isPreparingExport) }

        let empty = ASFWDriverConnector(); empty.latest = 0
        let emptyVM = DriverLogViewModel(connector: empty, defaults: defaults, exportBatchPause: { await Task.yield() })
        let emptyText = try await emptyVM.prepareLogExport()
        precondition(emptyText.contains("retained=0 shown=0"))
        precondition(empty.calls == 0)

        let filtered = ASFWDriverConnector(); filtered.latest = 10
        let filteredVM = DriverLogViewModel(connector: filtered, defaults: defaults, exportBatchPause: { await Task.yield() })
        filteredVM.setMaximumLevel(0)
        let filteredText = try await filteredVM.prepareLogExport()
        precondition(filteredVM.records.count == 10 && filteredVM.filteredRecords.count == 2)
        precondition(filteredText.contains("record-5") && filteredText.contains("record-10"))
        precondition(!filteredText.contains("record-6"))
        let changing = ASFWDriverConnector(); changing.latest = 10
        let changingVM = DriverLogViewModel(connector: changing, defaults: defaults, exportBatchPause: { await Task.yield() })
        changingVM.setMaximumLevel(0)
        changing.onFirstQuery = {
            changingVM.setCapacity(512)
            changingVM.setMaximumLevel(4)
            changingVM.searchText = "does-not-match"
        }
        let stableFilters = try await changingVM.prepareLogExport()
        precondition(changingVM.capacity == 16384)
        precondition(stableFilters.contains("maxLevel=0") && stableFilters.contains("shown=2"))
        precondition(stableFilters.contains("record-5") && !stableFilters.contains("record-6"))

        print("Driver log export: complete tail, frozen frontier, 6 failure paths, busy/cancellation, empty ring and frozen filters passed")
    }
}
