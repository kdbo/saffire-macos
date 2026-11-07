import SwiftUI
import AppKit
import Combine

// Retain shared services without forwarding their high-frequency publications
// to the entire window. Each leaf subscribes only to the values it presents.
@MainActor private final class SaffireControlPanelSession:ObservableObject {
    let connector=ASFWDriverConnector()
    let snapshotCommands=SaffireSnapshotCommandContext()
}

@main
struct SaffireControlPanelApp: App {
    @StateObject private var session=SaffireControlPanelSession()
    private var snapshotCommands:SaffireSnapshotCommandContext {session.snapshotCommands}

    private var releaseVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "SaffireReleaseVersion") as? String
            ?? Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "Development"
    }

    var body: some Scene {
        let connector=session.connector
        Window("Saffire Control Panel", id: "mixer") {
            VStack(spacing: 0) {
                if Bundle.main.object(forInfoDictionaryKey: "SaffireUIPreview") as? Bool == true {
                    Text("Interface preview — hardware control requires the signed build")
                        .font(.caption).foregroundStyle(.cyan).padding(.top, 10)
                }
                SaffireDriverConnectionBanner(connector:connector)
                SaffireHardwareDevicesView(connector: connector)
            }
            .background(Color(red: 0.031, green: 0.075, blue: 0.153))
            .frame(minWidth: 1020, minHeight: 760)
            .environment(\.saffireSnapshotCommands, snapshotCommands)
        }
        .defaultSize(width: 1420, height: 1000)
        .commands {
            SaffireSnapshotCommands(context: snapshotCommands)
            SaffireDriverLogCommands(connector: connector)
            CommandGroup(replacing: .appInfo) {
                Button("About Saffire Control Panel") {
                    NSApplication.shared.orderFrontStandardAboutPanel(options: [.applicationVersion: releaseVersion])
                }
            }
        }
    }
}

private struct SaffireDriverConnectionBanner:View {
    let connector:ASFWDriverConnector
    @State private var connected:Bool
    init(connector:ASFWDriverConnector) {
        self.connector=connector
        _connected=State(initialValue:connector.isConnected)
    }
    var body:some View {
        Group {
            if !connected {
                HStack(spacing:10) {
                    Label("Waiting for the Saffire driver",systemImage:"cable.connector")
                    Spacer()
                    Button("Reconnect") {connector.connect(forceAttempt:true)}
                        .help(connector.lastError ?? "Connect to the installed Saffire driver")
                }.font(.caption).padding(.horizontal,22).padding(.vertical,10)
                    .foregroundStyle(SaffireTheme.secondary)
            }
        }.onReceive(connector.$isConnected.removeDuplicates()) {connected=$0}
    }
}

// A distinct view-model lifetime for each selected GUID prevents queued edits,
// saved layouts and CoreAudio clock selections from crossing device boundaries.
@MainActor private final class SaffireHardwareDevices: ObservableObject {
    @Published var devices: [FWDeviceInfo] = []
    @Published var selectedGUID: UInt64?
    private let connector: ASFWDriverConnector
    private let queue = DispatchQueue(label: "be.kdbo.saffire.devices")
    private var reading = false
    init(connector: ASFWDriverConnector) { self.connector = connector }
    func refresh() {
        guard !reading else { return }
        guard connector.isConnected else { devices = []; return }
        reading = true
        let connector = connector
        queue.async { [weak self] in
            let devices = (connector.getDiscoveredDevices(reportActivity: false) ?? []).filter {
                $0.vendorId == 0x130e && SaffireHardwareModel.find($0.modelId) != nil
            }.sorted { $0.guid < $1.guid }
            DispatchQueue.main.async {
                guard let self else { return }
                self.reading = false
                if self.devices.map(\.guid) != devices.map(\.guid) { self.devices = devices }
                if !devices.contains(where: { $0.guid == self.selectedGUID }) {
                    self.selectedGUID = devices.first?.guid
                }
            }
        }
    }
}
private struct SaffireHardwareDevicesView: View {
    let connector: ASFWDriverConnector
    @StateObject private var selection: SaffireHardwareDevices
    private let timer = Timer.publish(every: 2, on: .main, in: .common).autoconnect()
    init(connector: ASFWDriverConnector) {
        self.connector = connector
        _selection = StateObject(wrappedValue: SaffireHardwareDevices(connector: connector))
    }
    private var deviceOptions: [(UInt64?, String)] {
        guard !selection.devices.isEmpty else { return [(nil, "No Saffire detected")] }
        return selection.devices.map { device in
            let name = SaffireHardwareModel.find(device.modelId)?.name ?? device.modelName
            return (Optional(device.guid), name + String(format: " · %016llX", device.guid))
        }
    }
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Device").font(.caption.weight(.semibold))
                SaffireChoice(title: "Device", selection: $selection.selectedGUID,
                              options: deviceOptions)
                    .frame(maxWidth: 440)
                Spacer()
                Button("Scan") { selection.refresh() }
            }.padding(.horizontal, 22).padding(.vertical, 10)
                .foregroundStyle(SaffireTheme.secondary)
            if let guid = selection.selectedGUID {
                SaffireMixerView(connector: connector, deviceGUID: guid).id(guid)
            } else {
                ContentUnavailableView("Connect a Saffire interface", systemImage: "cable.connector",
                    description: Text("Connected Saffire interfaces appear in the Device menu."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }.onAppear { selection.refresh() }
            .onReceive(timer) { _ in selection.refresh() }
    }
}
