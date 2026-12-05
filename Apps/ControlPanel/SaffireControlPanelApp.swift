import SwiftUI
import AppKit
import Combine

// Retain shared services without forwarding their high-frequency publications
// to the entire window. Each leaf subscribes only to the values it presents.
@MainActor private final class SaffireControlPanelSession:ObservableObject {
    let snapshotCommands=SaffireSnapshotCommandContext()
    let devices = SaffireHardwareDevices()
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
        Window("Safwire Control Panel", id: "mixer") {
            VStack(spacing: 0) {
                if Bundle.main.object(forInfoDictionaryKey: "SaffireUIPreview") as? Bool == true {
                    Text("Interface preview — hardware control requires the signed build")
                        .font(.caption).foregroundStyle(.cyan).padding(.top, 10)
                }
                SaffireHardwareDevicesView(selection: session.devices)
            }
            .background(Color(red: 0.031, green: 0.075, blue: 0.153))
            .frame(minWidth: 1020, minHeight: 760)
            .environment(\.saffireSnapshotCommands, snapshotCommands)
        }
        .defaultSize(width: 1420, height: 1000)
        .commands {
            SaffireSnapshotCommands(context: snapshotCommands)
            SaffireSelectedDriverLogCommands(devices: session.devices)
            SaffireDeviceCommands(devices: session.devices)
            CommandGroup(replacing: .appInfo) {
                Button("About Safwire Control Panel") {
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
                    Label("Waiting for the Safwire driver",systemImage:"cable.connector")
                    Spacer()
                    Button("Reconnect") {connector.connect(forceAttempt:true)}
                        .help(connector.lastError ?? "Connect to the installed Safwire driver")
                }.font(.caption).padding(.horizontal,22).padding(.vertical,10)
                    .foregroundStyle(SaffireTheme.secondary)
            }
        }.onReceive(connector.$isConnected.removeDuplicates()) {connected=$0}
    }
}

// SaffireHardwareDevices is shared with the Diagnostics app (SaffireMixerView.swift).
// The device choice lives in the menu bar and appears only when there is a
// choice to make, so a single interface leaves the window to the mixer.
private struct SaffireDeviceCommands: Commands {
    @ObservedObject var devices: SaffireHardwareDevices
    var body: some Commands {
        if devices.hasChoice {
            CommandMenu("Device") {
                Picker("Device", selection: $devices.selectedGUID) {
                    ForEach(devices.devices, id: \.guid) { device in
                        Text(devices.name(device)).tag(Optional(device.guid))
                    }
                }.pickerStyle(.inline).labelsHidden()
                Divider()
                Button("Scan") { devices.refresh() }
            }
        }
    }
}
private struct SaffireSelectedDriverLogCommands: Commands {
    @ObservedObject var devices: SaffireHardwareDevices
    var body: some Commands {
        if let connector = devices.statusConnector {
            SaffireDriverLogCommands(connector: connector)
        }
    }
}
private struct SaffireHardwareDevicesView: View {
    @ObservedObject var selection: SaffireHardwareDevices
    private let timer = Timer.publish(every: 2, on: .main, in: .common).autoconnect()
    private var subtitle: String {
        guard selection.hasChoice, let device = selection.devices.first(where: { $0.guid == selection.selectedGUID })
        else { return "" }
        return selection.name(device)
    }
    var body: some View {
        VStack(spacing: 0) {
            if let connector = selection.statusConnector {
                SaffireDriverConnectionBanner(connector: connector)
                    .id(ObjectIdentifier(connector))
            }
            if let guid = selection.selectedGUID, let connector = selection.selectedConnector {
                SaffireMixerView(connector: connector, deviceGUID: guid)
                    .environment(\.saffireUnitGroup, selection.selectedUnitGroup)
                    .id(guid)
                    .id(ObjectIdentifier(connector))
            } else {
                ContentUnavailableView("Connect a Saffire interface", systemImage: "cable.connector",
                    description: Text("The Control Panel opens the mixer as soon as the interface is detected."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }.navigationSubtitle(subtitle)
            .onAppear { selection.refresh() }
            .onReceive(timer) { _ in selection.refresh() }
    }
}
