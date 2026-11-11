//
//  DiagnosticsStore.swift
//  ASFW
//
//  Created by ASFireWire Project on 29.05.2026.
//

import Foundation
import Combine

final class DiagnosticsStore: ObservableObject {
    @Published var isRefreshing = false
    @Published var error: String?
    @Published var reportText: String = "No diagnostics report loaded yet. Click Refresh to query the driver."
    @Published var lastSnapshot: ASFWDiagnosticsSnapshot?
    @Published var isClearingTrace = false
    
    private let client: ASFWDiagnosticsClient
    private let connector: ASFWDriverConnector
    private var statusCancellable: AnyCancellable?
    // The driver publishes status on every async interrupt; a full snapshot per
    // status kept the driver reading PHY registers back to back, which held off
    // asynchronous transmit until a Saffire start timed out (build 1103).
    private var statusRefresh = RefreshCoalescer(interval: 2.0)

    init(connector: ASFWDriverConnector) {
        self.connector = connector
        self.client = ASFWDiagnosticsClient(connector: connector)

        // Refresh diagnostics as the driver status changes, at most every 2 s.
        statusCancellable = connector.statusPublisher
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self else { return }
                self.performStatusRefresh(self.statusRefresh.request(at: ProcessInfo.processInfo.systemUptime))
            }
    }

    private func performStatusRefresh(_ step: RefreshCoalescer.Step) {
        switch step {
        case .run:
            refresh { [weak self] in
                guard let self else { return }
                self.performStatusRefresh(self.statusRefresh.finished(at: ProcessInfo.processInfo.systemUptime))
            }
        case .wait(let delay):
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self else { return }
                self.performStatusRefresh(self.statusRefresh.timerFired(at: ProcessInfo.processInfo.systemUptime))
            }
        case .ignore:
            break
        }
    }

    /// `completion` runs on the main queue once this request is done (also when
    /// it did not query the driver).
    func refresh(completion: (() -> Void)? = nil) {
        guard connector.isConnected else {
            self.error = "Not connected to ASFW driver. Check connection status."
            self.reportText = "ASFW driver is not connected. Connect the driver using the controls in the toolbar, then try refreshing diagnostics."
            completion?()
            return
        }

        guard !isRefreshing else {
            completion?()
            return
        }
        isRefreshing = true
        error = nil
        
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self = self else { return }
            
            do {
                print("[DiagStore] 🔍 Querying driver diagnostics selectors...")
                let snapshot = try self.client.fetchSnapshot()
                print("[DiagStore] ✅ Successfully retrieved diagnostic snapshot.")

                // Loaded-driver build, so the report shows which dext is actually
                // running (build-freshness check). Best-effort; nil just omits the row.
                let version = self.connector.getDriverVersion()
                let text = DiagnosticsTextFormatter.format(snapshot: snapshot, version: version)
                
                DispatchQueue.main.async {
                    self.lastSnapshot = snapshot
                    self.reportText = text
                    self.isRefreshing = false
                    completion?()
                }
            } catch {
                print("[DiagStore] ❌ Failed to fetch diagnostics: \(error)")
                let errorDescription = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                
                DispatchQueue.main.async {
                    self.error = errorDescription
                    self.reportText = "ERROR: Failed to fetch diagnostics.\n\nDetails: \(errorDescription)"
                    self.isRefreshing = false
                    completion?()
                }
            }
        }
    }
    
    func clearTrace() {
        guard connector.isConnected else { return }
        guard !isClearingTrace else { return }
        isClearingTrace = true
        
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self = self else { return }
            
            do {
                print("[DiagStore] 🧹 Clearing async transactions trace...")
                try self.client.clearAsyncTrace()
                print("[DiagStore] ✅ Cleared async transactions trace.")
                
                DispatchQueue.main.async {
                    self.isClearingTrace = false
                    // Re-fetch snapshot immediately to show the cleared trace state
                    self.refresh()
                }
            } catch {
                print("[DiagStore] ❌ Failed to clear async trace: \(error)")
                let errorDescription = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                
                DispatchQueue.main.async {
                    self.error = "Failed to clear trace: \(errorDescription)"
                    self.isClearingTrace = false
                }
            }
        }
    }
    
    deinit {
        statusCancellable = nil
    }
}
