// SPDX-License-Identifier: Apache-2.0
import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// Help ▸ Save Driver Log… writes the driver's own log ring to a file. The ring
/// also holds trace records that never reach the unified log, and it survives
/// unified-log throttling, so it shows what the driver did around a failure.
struct SaffireDriverLogCommands:Commands {
    let connector:ASFWDriverConnector
    var body:some Commands {
        CommandGroup(after:.help) {
            Divider()
            Button("Save Driver Log…") {SaffireDriverLogExport.save(connector)}
        }
    }
}

@MainActor enum SaffireDriverLogExport {
    private static var running=false

    static func save(_ connector:ASFWDriverConnector) {
        guard !running else {return}
        let stamp=Date().formatted(.iso8601.year().month().day().time(includingFractionalSeconds:false)
            .dateSeparator(.dash).timeSeparator(.omitted).dateTimeSeparator(.standard))
        let panel=NSSavePanel()
        panel.nameFieldStringValue="Saffire-driver-\(stamp).log"
        panel.allowedContentTypes=[.log]
        guard panel.runModal() == .OK,let url=panel.url else {return}
        running=true
        Task {
            defer {running=false}
            do {
                guard connector.isConnected,let text=await collect(connector) else {
                    throw CocoaError(.fileReadUnknown,userInfo:[NSLocalizedDescriptionKey:"The driver log could not be read. Make sure the Safwire driver is running and try again."])
                }
                try Data(text.utf8).write(to:url,options:.atomic)
            } catch {
                let alert=NSAlert(error:error)
                alert.messageText="Driver log not saved"
                alert.runModal()
            }
        }
    }

    /// Reads every retained record, oldest first, at all levels and categories.
    static func collect(_ connector:ASFWDriverConnector) async -> String? {
        guard let stats=await connector.logRingStatsAsync() else {return nil}
        let catalog=await connector.logCategoryCatalogAsync()
        var cursor=stats.oldestSequence>0 ? stats.oldestSequence-1:0
        var records:[ASFWLogRingRecord]=[]
        while cursor<stats.latestSequence {
            guard let page=await connector.queryLogRecordsAsync(.init(afterSequence:cursor,maxLevel:4,maxRecords:5000)) else {
                if records.isEmpty {return nil}
                break
            }
            records.append(contentsOf:page.records)
            guard page.nextSequence>cursor else {break}
            cursor=page.nextSequence
        }
        let header=[
            "# Safwire driver log ring",
            "# savedUTC=\(Date().ISO8601Format()) records=\(records.count) oldest=\(stats.oldestSequence) latest=\(stats.latestSequence)",
            "# emitted=\(stats.totalEmitted) dropped=\(stats.droppedRecords) capacity=\(stats.capacityRecords)",
            "# timestamps are seconds of host uptime"
        ]
        let lines=records.map { record in
            let category=catalog?.name(for:record.category) ?? ASFWLogRingCategories.name(for:record.category)
            return "#\(record.sequence) \(String(format:"%.6f",Double(record.timestampNs)/1_000_000_000)) [\(category)] \(record.levelName.uppercased()) \(record.message)"
        }
        return (header+lines).joined(separator:"\n")+"\n"
    }
}
