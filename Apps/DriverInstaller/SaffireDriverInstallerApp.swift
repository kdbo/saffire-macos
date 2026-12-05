import SwiftUI
import AppKit

@main
struct SaffireDriverInstallerApp: App {
    var body: some Scene {
        Window("Safwire Driver Installer", id: "installer") {
            DriverInstallerView()
        }
        .defaultSize(width: 580, height: 440)
        .windowResizability(.contentSize)
        .commands { CommandGroup(replacing: .newItem) { } }
    }
}

private struct DriverInstallerView: View {
    @State private var busy = false
    @State private var status = "Copy both apps to Applications, then install the driver here."
    @State private var confirmRemoval = false
    private let preview = Bundle.main.object(forInfoDictionaryKey: "SaffireUIPreview") as? Bool ?? false
    private var build: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?" }

    private var releaseVersion: String? { Bundle.main.object(forInfoDictionaryKey: "SaffireReleaseVersion") as? String }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 16) {
                Image(nsImage: NSApplication.shared.applicationIconImage)
                    .resizable().frame(width: 76, height: 76)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Safwire Driver Installer").font(.title2.bold())
                    if let releaseVersion { Text(releaseVersion).foregroundStyle(.cyan) }
                    Text("Driver build \(build)").font(.caption).foregroundStyle(.secondary)
                }
            }
            Text("Install or update the Safwire driver, then use Safwire Control Panel to mix and route your audio.")
            if preview {
                Label("Interface preview — driver installation is disabled.", systemImage: "eye")
                    .foregroundStyle(.cyan)
            }
            Text(status).font(.callout).textSelection(.enabled).frame(minHeight: 60, alignment: .topLeading)
            HStack {
                Button("Install / Update Driver") { perform(removing: false) }
                    .buttonStyle(.borderedProminent)
                Button("Remove Driver", role: .destructive) { confirmRemoval = true }
                if busy { ProgressView().controlSize(.small) }
            }
            .disabled(busy || preview)
            Divider()
            Button("Open Safwire Control Panel") { openControlPanel() }
            Text("Keep this installer in Applications to manage future driver updates.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(28).frame(width: 550)
        .foregroundStyle(.white)
        .background(Color(red: 0.031, green: 0.075, blue: 0.153))
        .preferredColorScheme(.dark)
        .confirmationDialog("Remove the Safwire driver?", isPresented: $confirmRemoval) {
            Button("Remove Driver", role: .destructive) { perform(removing: true) }
        } message: {
            Text("Audio using this driver will stop. You can reinstall it using this app.")
        }
        .interactiveDismissDisabled(busy)
    }

    private func perform(removing: Bool) {
        let app = Bundle.main.bundleURL.resolvingSymlinksInPath()
        let folders = FileManager.default.urls(for: .applicationDirectory, in: [.localDomainMask, .userDomainMask])
        guard folders.contains(where: { app.path.hasPrefix($0.resolvingSymlinksInPath().path + "/") }) else {
            status = "Copy Safwire Driver Installer to Applications and open that copy before installing."
            return
        }
        busy = true
        status = removing ? "Removing the driver…" : "Requesting driver installation…"
        let progress: DriverInstallManager.ProgressHandler = { status = $0 }
        let completion: DriverInstallManager.CompletionHandler = { result in
            busy = false
            switch result {
            case .success(let message): status = message
            case .failure(let error):
                status = [error.localizedDescription, (error as? LocalizedError)?.recoverySuggestion]
                    .compactMap { $0 }.joined(separator: "\n")
            }
        }
        if removing {
            DriverInstallManager.shared.deactivate(progress: progress, completion: completion)
        } else {
            DriverInstallManager.shared.activate(requireNewerBuild: true, progress: progress, completion: completion)
        }
    }

    private func openControlPanel() {
        let app = Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("Safwire Control Panel.app")
        guard FileManager.default.fileExists(atPath: app.path) else {
            status = "Copy Safwire Control Panel.app to the same Applications folder as this installer."
            return
        }
        NSWorkspace.shared.open(app)
    }
}
