import SwiftUI
import AppKit

@MainActor final class SnapshotMenuRig: ObservableObject {
    @Published var selected = 0
    let commands = SaffireSnapshotCommandContext()
    let buses = [ASFWDriverConnector(), ASFWDriverConnector()]
    let editors: [SaffireMixerViewModel]
    var started = false
    var checks = 0
    init() {
        buses[1].device.guid += 1
        for bus in buses {bus.word(bus.ext + 0x54, 2)}
        editors = buses.map {SaffireMixerViewModel(connector: $0)}
    }
    func wait(_ condition: @escaping () -> Bool, _ message: String) async {
        for _ in 0..<200 {
            if condition() {return}
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        print("WINDOW FAILURE: active=\(NSApp.isActive), key=\(String(describing:NSApp.keyWindow)), main=\(String(describing:NSApp.mainWindow))")
        for window in NSApp.windows {print("WINDOW \(window.title) number=\(window.windowNumber) visible=\(window.isVisible) mini=\(window.isMiniaturized) key=\(window.isKeyWindow) main=\(window.isMainWindow) canKey=\(window.canBecomeKey) canMain=\(window.canBecomeMain) style=\(window.styleMask.rawValue)")}
        fputs("FAIL: \(message)\n", stderr);exit(1)
    }
    func settle() async {try? await Task.sleep(nanoseconds: 100_000_000)}
    private var trackedItems: [String: Bool] = [:]
    private var trackedMenu: NSMenu?
    func menuItems() -> [String: Bool] {
        guard let menu = NSApp.mainMenu?.items.first(where: {$0.title == "File"})?.submenu else {return [:]}
        trackedItems = [:]
        trackedMenu = menu
        let timer = Timer(timeInterval: 0.06, repeats: false) { [self] _ in
            MainActor.assumeIsolated {
                guard let menu = trackedMenu else {return}
                for item in menu.items {trackedItems[item.title] = item.isEnabled}
                menu.cancelTrackingWithoutAnimation()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        menu.popUp(positioning: nil, at: NSPoint(x: 20, y: 20), in: nil)
        timer.invalidate()
        trackedMenu = nil
        return trackedItems
    }
    func checkMenus(files: Bool, hardware: Bool, _ message: String) {
        let items = menuItems()
        for name in ["Open…", "Save", "Save As…", "Save To Hardware"] {
            let expected = name == "Save To Hardware" ? hardware : files
            guard items[name] == expected else {
                fputs("FAIL: \(message), \(name): expected \(expected), actual \(String(describing: items[name])); editor ready=\(editors[selected].canUseSnapshotFile)\n", stderr)
                exit(1)
            }
            checks += 1
        }
    }
    func run() async {
        guard !started else {return};started = true
        await settle()
        guard let window = NSApp.windows.first(where: {$0.title == "Snapshot menu regression"}) else {fputs("No test window\n", stderr);exit(1)}
        window.setFrameOrigin(NSPoint(x: 40, y: 40))
        window.deminiaturize(nil)
        window.makeMain()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        await wait({NSApp.mainWindow === window || NSApp.keyWindow === window}, "The test scene must become the main or key window")
        window.setFrameOrigin(NSPoint(x: -8000, y: -8000))
        await settle()
        await wait({self.commands.editor === self.editors[0]}, "The selected editor must reach the window command context before reading")
        checkMenus(files: false, hardware: false, "Before device read")
        editors[0].refresh()
        await wait({self.editors[0].canUseSnapshotFile}, "First device read")
        await settle()
        checkMenus(files: true, hardware: true, "Ready device must enable menus without clicking a mixer control")
        editors[0].isSaving = true
        await settle();checkMenus(files: false, hardware: false, "Saving must disable menus")
        editors[0].isSaving = false
        await settle();checkMenus(files: true, hardware: true, "Finishing save must re-enable menus")
        editors[0].isLoading = true
        await settle();checkMenus(files: false, hardware: false, "Reading must disable menus")
        editors[0].isLoading = false
        await settle();checkMenus(files: true, hardware: true, "Finishing reads must re-enable menus")
        editors[0].pendingCount = 1
        await settle();checkMenus(files: false, hardware: false, "Pending writes must disable menus")
        editors[0].pendingCount = 0
        await settle();checkMenus(files: true, hardware: true, "Finishing writes must re-enable menus")
        selected = 1
        await settle();checkMenus(files: false, hardware: false, "Switching to an unread second device")
        editors[1].refresh()
        await wait({self.editors[1].canUseSnapshotFile}, "Second device read")
        await settle();checkMenus(files: true, hardware: true, "The selected second device must drive menus")
        buses[0].isConnected = false
        await settle();checkMenus(files: true, hardware: true, "Disconnecting the old device must not disable the selected device")
        buses[1].word(buses[1].ext + 0x54, 0)
        editors[1].refresh()
        await wait({self.editors[1].canUseSnapshotFile && self.editors[1].snapshot?.caps.storageAvailable == false}, "Storage capability read")
        await settle();checkMenus(files: true, hardware: false, "Storage support must gate only Save To Hardware")
        buses[1].isConnected = false
        await wait({self.editors[1].snapshot == nil}, "Selected device disconnect")
        await settle();checkMenus(files: false, hardware: false, "Disconnecting the selected device must disable menus")
        print("Native File menu passed \(checks) checks: initial load, save/write reactivity, device switching, storage capability and disconnect.")
        exit(0)
    }
}
struct SnapshotMenuEditor: View {
    @ObservedObject var editor: SaffireMixerViewModel
    var body: some View {
        Text(editor.canUseSnapshotFile ? "Connected" : "Waiting")
            .frame(width: 240, height: 100)
            .saffireSnapshotEditor(editor)
    }
}
@main struct SnapshotMenuTestApp: App {
    @StateObject private var rig = SnapshotMenuRig()
    var body: some Scene {
        WindowGroup("Snapshot menu regression") {
            SnapshotMenuEditor(editor: rig.editors[rig.selected]).id(rig.selected)
                .environment(\.saffireSnapshotCommands, rig.commands)
                .onAppear {Task {@MainActor in await rig.run()}}
        }.commands {SaffireSnapshotCommands(context: rig.commands)}
    }
}
