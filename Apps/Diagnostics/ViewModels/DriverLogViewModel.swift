import Combine
import Foundation

@MainActor
final class DriverLogViewModel: ObservableObject {
    static let capacityOptions = [512, 1_024, 4_096, 8_192, 16_384]

    @Published private(set) var records: [ASFWLogRingRecord] = []
    @Published private(set) var filteredRecords: [ASFWLogRingRecord] = []
    @Published private(set) var categories: [ASFWLogCategoryDescriptor] = []
    @Published private(set) var presets: [ASFWLogCategoryPreset] = []
    @Published var searchText = ""
    @Published private(set) var maximumLevel: UInt8 = 4
    @Published private(set) var selectedCategories: Set<UInt8> = []
    @Published private(set) var capacity: Int
    @Published private(set) var localEvictedCount: UInt64 = 0
    @Published private(set) var cursorResetCount: UInt64 = 0
    @Published private(set) var driverStats: ASFWLogRingStats?
    @Published private(set) var latestSequence: UInt64 = 0
    @Published private(set) var lastPollError: String?
    @Published var isPaused = false
    @Published private(set) var isPreparingExport = false
    @Published private(set) var exportProgressText = ""

    private static let capacityDefaultsKey = "driverLogViewer.capacity"
    private static let defaultCapacity = 4_096
    private static let recordsPerPoll = 1_024
    private static let pollIntervalNs: UInt64 = 500_000_000
    private static let statsPollDivisor = 4

    private let connector: ASFWDriverConnector
    private let defaults: UserDefaults
    private let pauseBetweenExportBatches: @MainActor () async throws -> Void
    private var buffer: BoundedDeque<ASFWLogRingRecord>
    private var cursor: UInt64 = 0
    private var cursorInitialized = false
    private var lastQueryDate: Date?
    private var pollCount = 0
    private var pollingLoopActive = false
    private var catalogLoaded = false
    private var categoryNamesByID: [UInt8: String] = [:]
    private var allCategoryIDs: Set<UInt8> = []
    private var searchCancellable: AnyCancellable?

    init(connector: ASFWDriverConnector, defaults: UserDefaults = .standard,
         exportBatchPause: (@MainActor () async throws -> Void)? = nil) {
        self.connector = connector
        self.defaults = defaults
        pauseBetweenExportBatches = exportBatchPause ?? {
            try await Task.sleep(nanoseconds: Self.pollIntervalNs)
        }

        let persistedCapacity = defaults.integer(forKey: Self.capacityDefaultsKey)
        let initialCapacity = Self.normalizedCapacity(persistedCapacity)
        capacity = initialCapacity
        buffer = BoundedDeque(capacity: initialCapacity)

        searchCancellable = $searchText
            .removeDuplicates()
            .debounce(for: .milliseconds(180), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.rebuildFilteredRecords()
            }
    }

    func runPolling() async {
        guard pollingLoopActive == false else { return }
        pollingLoopActive = true
        defer { pollingLoopActive = false }

        while Task.isCancelled == false {
            if connector.isConnected, isPaused == false {
                await pollOnce()
            }

            do {
                try await Task.sleep(nanoseconds: Self.pollIntervalNs)
            } catch {
                return
            }
        }
    }

    func setMaximumLevel(_ level: UInt8) {
        maximumLevel = min(level, 4)
        rebuildFilteredRecords()
    }

    func toggleCategory(_ category: UInt8) {
        if selectedCategories.contains(category) {
            selectedCategories.remove(category)
        } else {
            selectedCategories.insert(category)
        }
        rebuildFilteredRecords()
    }

    func selectAllCategories() {
        selectedCategories = allCategoryIDs
        rebuildFilteredRecords()
    }

    func clearCategorySelection() {
        selectedCategories.removeAll()
        rebuildFilteredRecords()
    }

    func selectPreset(_ preset: ASFWLogCategoryPreset) {
        selectedCategories = Set(categories.lazy.filter {
            preset.contains(category: $0.id)
        }.map(\.id))
        rebuildFilteredRecords()
    }

    func isPresetSelected(_ preset: ASFWLogCategoryPreset) -> Bool {
        selectedCategories == Set(categories.lazy.filter {
            preset.contains(category: $0.id)
        }.map(\.id))
    }

    func categoryName(for category: UInt8) -> String {
        categoryNamesByID[category] ?? "Unknown(\(category))"
    }

    /// A single plain-text clipboard item keeps multi-row pastes ordered and
    /// useful in terminals, issue trackers, and analysis prompts.
    func clipboardPayload(for selectedSequences: Set<UInt64>) -> [String] {
        Self.clipboardPayload(
            records,
            selectedSequences: selectedSequences,
            categoryNames: categoryNamesByID
        )
    }

    func visibleLogText() -> String {
        Self.formattedText(filteredRecords, categoryNames: categoryNamesByID)
    }

    var historyProgressText: String {
        cursor < latestSequence
            ? "Loading history: #\(cursor) / #\(latestSequence)"
            : "Loaded through #\(cursor)"
    }

    /// Save a complete bounded snapshot, not a partly loaded GUI buffer.
    /// Freeze the frontier once so an active driver cannot extend the export forever.
    func prepareLogExport() async throws -> String {
        guard !isPreparingExport else { throw LogExportError.busy }
        guard connector.isConnected else { throw LogExportError.disconnected }
        isPreparingExport = true
        isPaused = true
        exportProgressText = "Preparing export…"
        defer { isPreparingExport = false; exportProgressText = "" }
        let selectedCapacity = capacity
        let selectedSearch = searchText
        let selectedLevel = maximumLevel
        let selectedCategoryIDs = selectedCategories
        let selectedNames = categoryNamesByID
        let queriedAt = Date()
        guard let stats = await connector.logRingStatsAsync() else {
            throw LogExportError.unavailable
        }
        let frontier = stats.latestSequence
        let requestedStart = frontier > UInt64(selectedCapacity) ? frontier - UInt64(selectedCapacity) : 0
        var next = max(requestedStart, stats.oldestSequence > 0 ? stats.oldestSequence - 1 : 0)
        var snapshot = BoundedDeque<ASFWLogRingRecord>(capacity: selectedCapacity)
        while next < frontier {
            try Task.checkCancellation()
            exportProgressText = "Preparing export: \(snapshot.elements.count.formatted()) records…"
            guard let response = await connector.queryLogRecordsAsync(ASFWLogRingQuery(
                afterSequence: next, categoryMask: 0xFFFF_FFFF, maxLevel: 4,
                contains: "", maxRecords: min(Self.recordsPerPoll, Int(frontier - next))
            )) else { throw LogExportError.unavailable }
            guard !response.cursorReset else { throw LogExportError.restarted }
            guard response.nextSequence > next else { throw LogExportError.stalled }
            guard next == 0 || response.oldestSequence <= next + 1 else {
                throw LogExportError.overwritten
            }
            _ = snapshot.append(contentsOf: response.records.filter { $0.sequence <= frontier })
            next = min(response.nextSequence, frontier)
            // Keep the established viewer's read budget while catching up.
            if next < frontier { try await pauseBetweenExportBatches() }
        }
        // A paused poll already in flight cannot overwrite this snapshot:
        // pollOnce rechecks isPaused after every await.
        buffer = snapshot
        cursor = frontier
        cursorInitialized = true
        latestSequence = frontier
        driverStats = stats
        lastQueryDate = queriedAt
        localEvictedCount = 0
        lastPollError = nil
        publishBuffer()
        return exportLogText(search: selectedSearch, level: selectedLevel,
                             categories: selectedCategoryIDs, names: selectedNames)
    }

    private enum LogExportError: LocalizedError {
        case busy, disconnected, unavailable, restarted, stalled, overwritten
        var errorDescription: String? {
            switch self {
            case .busy: return "A log export is already being prepared."
            case .disconnected: return "Connect to the driver before saving logs."
            case .unavailable: return "Unable to read the complete driver log history. Try Save Logs again."
            case .restarted: return "The driver restarted while reading logs. Try Save Logs again."
            case .stalled: return "The log cursor did not advance. Try Save Logs again."
            case .overwritten: return "The requested history was overwritten during export. Try Save Logs again."
            }
        }
    }

    private func exportLogText(search: String, level: UInt8, categories: Set<UInt8>,
                               names: [UInt8: String]) -> String {
        let visible = Self.matchingRecords(records, searchText: search, maximumLevel: level,
                                           selectedCategories: categories, categoryNames: names)
        let header = [
            "# ASFW Driver Log Ring",
            "# exportedUTC=\(Date().ISO8601Format()) queriedUTC=\(lastQueryDate?.ISO8601Format() ?? "never")",
            "# cursor=\(cursor) queriedLatest=\(latestSequence) statsLatest=\(driverStats?.latestSequence ?? 0) historyCaughtUp=\(cursor >= latestSequence)",
            "# capacity=\(capacity) retained=\(records.count) shown=\(visible.count) locallyEvicted=\(localEvictedCount)",
            "# maxLevel=\(level) categories=\(categories.sorted()) search=\(String(reflecting: search))"
        ].joined(separator: "\n")
        return header + "\n" + Self.formattedText(visible, categoryNames: names)
    }

    func setCapacity(_ requestedCapacity: Int) {
        guard !isPreparingExport else { return }
        let newCapacity = Self.normalizedCapacity(requestedCapacity)
        guard newCapacity != capacity else { return }

        let discarded = buffer.resize(to: newCapacity)
        localEvictedCount &+= UInt64(discarded)
        capacity = newCapacity
        defaults.set(newCapacity, forKey: Self.capacityDefaultsKey)
        publishBuffer()
    }

    /// Clears only the GUI buffer. The cursor remains at the current frontier.
    func clear() {
        guard !isPreparingExport else { return }
        buffer.removeAll()
        records.removeAll(keepingCapacity: true)
        filteredRecords.removeAll(keepingCapacity: true)
        localEvictedCount = 0
    }

    /// Clears the GUI and reloads a bounded tail of retained driver history.
    func reloadRetainedHistory() {
        guard !isPreparingExport else { return }
        clear()
        cursor = 0
        cursorInitialized = false
        lastPollError = nil
    }

    var selectedCategorySummary: String {
        if categories.isEmpty {
            return "Categories"
        }
        if selectedCategories == allCategoryIDs {
            return "All Categories"
        }
        if let preset = presets.first(where: { isPresetSelected($0) }) {
            return preset.name
        }
        if selectedCategories.isEmpty {
            return "No Categories"
        }
        return "\(selectedCategories.count) Categories"
    }

    var maximumLevelName: String {
        ASFWLogRingCategories.levelName(for: maximumLevel).capitalized
    }

    static func matchingRecords(
        _ records: [ASFWLogRingRecord],
        searchText: String,
        maximumLevel: UInt8,
        selectedCategories: Set<UInt8>,
        categoryNames: [UInt8: String]
    ) -> [ASFWLogRingRecord] {
        let needle = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let knownCategoryIDs = Set(categoryNames.keys)
        let catalogAvailable = knownCategoryIDs.isEmpty == false
        let allKnownCategoriesSelected = selectedCategories == knownCategoryIDs

        return records.filter { record in
            guard record.level <= maximumLevel else { return false }
            guard catalogAvailable == false || allKnownCategoriesSelected ||
                    selectedCategories.contains(record.category) else {
                return false
            }
            guard needle.isEmpty == false else { return true }

            return record.message.localizedStandardContains(needle)
                || (categoryNames[record.category] ?? "Unknown(\(record.category))")
                    .localizedStandardContains(needle)
                || record.levelName.localizedStandardContains(needle)
                || String(record.sequence).localizedStandardContains(needle)
        }
    }

    static func clipboardPayload(
        _ records: [ASFWLogRingRecord],
        selectedSequences: Set<UInt64>,
        categoryNames: [UInt8: String]
    ) -> [String] {
        guard selectedSequences.isEmpty == false else { return [] }

        let text = formattedText(
            records.filter { selectedSequences.contains($0.sequence) },
            categoryNames: categoryNames
        )
        return text.isEmpty ? [] : [text]
    }

    static func formattedText(
        _ records: [ASFWLogRingRecord],
        categoryNames: [UInt8: String]
    ) -> String {
        records.lazy.map { record in
            let timestamp = String(
                format: "%.6f s",
                Double(record.timestampNs) / 1_000_000_000
            )
            let category = categoryNames[record.category]
                ?? "Unknown(\(record.category))"
            return "#\(record.sequence) \(timestamp) [\(category)] "
                + "\(record.levelName.uppercased()) \(record.message)"
        }.joined(separator: "\n")
    }

    private func pollOnce() async {
        if catalogLoaded == false {
            let catalog = await connector.logCategoryCatalogAsync()
            guard Task.isCancelled == false, isPaused == false else { return }
            if let catalog {
                apply(catalog: catalog)
            }
        }

        if cursorInitialized == false {
            let stats = await connector.logRingStatsAsync()
            guard Task.isCancelled == false, isPaused == false else { return }

            driverStats = stats
            if let stats {
                let historyDepth = UInt64(capacity)
                cursor = stats.latestSequence > historyDepth
                    ? stats.latestSequence - historyDepth
                    : 0
            }
            cursorInitialized = true
        }

        let response = await connector.queryLogRecordsAsync(ASFWLogRingQuery(
            afterSequence: cursor,
            categoryMask: 0xFFFF_FFFF,
            maxLevel: 4,
            contains: "",
            maxRecords: Self.recordsPerPoll
        ))
        guard Task.isCancelled == false, isPaused == false else { return }
        guard let response else {
            lastPollError = "Unable to read the driver log ring."
            return
        }

        if response.cursorReset {
            buffer.removeAll()
            cursorResetCount &+= 1
        }

        lastQueryDate = Date()
        cursor = response.nextSequence
        latestSequence = response.latestSequence
        let evicted = buffer.append(contentsOf: response.records)
        localEvictedCount &+= UInt64(evicted)
        publishBuffer()
        lastPollError = catalogLoaded
            ? nil
            : "Unable to read driver log categories (selector 1014)."

        pollCount &+= 1
        if pollCount % Self.statsPollDivisor == 0 {
            driverStats = await connector.logRingStatsAsync()
        }
    }

    private func publishBuffer() {
        records = buffer.elements
        rebuildFilteredRecords()
    }

    private func rebuildFilteredRecords() {
        filteredRecords = Self.matchingRecords(
            records,
            searchText: searchText,
            maximumLevel: maximumLevel,
            selectedCategories: selectedCategories,
            categoryNames: categoryNamesByID
        )
    }

    private func apply(catalog: ASFWLogCategoryCatalog) {
        categories = catalog.categories
        presets = catalog.presets
        categoryNamesByID = Dictionary(
            uniqueKeysWithValues: catalog.categories.map { ($0.id, $0.name) })
        allCategoryIDs = catalog.categoryIDs
        selectedCategories = allCategoryIDs
        catalogLoaded = true
        rebuildFilteredRecords()
    }

    private static func normalizedCapacity(_ requestedCapacity: Int) -> Int {
        guard requestedCapacity > 0 else { return defaultCapacity }
        return min(max(requestedCapacity, 256), 32_768)
    }
}
