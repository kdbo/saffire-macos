import SwiftUI
import AppKit
import UniformTypeIdentifiers
import Combine

// File commands follow the selected editor in the active native window. This
// does not depend on SwiftUI finding a keyboard-focused mixer control.
@MainActor final class SaffireSnapshotCommandContext: ObservableObject {
    @Published private(set) var editor: SaffireMixerViewModel?
    private struct Entry {
        weak var window: NSWindow?
        weak var editor: SaffireMixerViewModel?
    }
    private var entries: [ObjectIdentifier: Entry] = [:]
    private var windowObservers: [AnyCancellable] = []
    private var editorObserver: AnyCancellable?
    init() {
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didBecomeMainNotification,
                     NSWindow.didResignKeyNotification, NSWindow.willCloseNotification] {
            windowObservers.append(NotificationCenter.default.publisher(for: name)
                .receive(on: DispatchQueue.main).sink { [weak self] _ in self?.updateEditor() })
        }
    }
    func register(_ editor: SaffireMixerViewModel, window: NSWindow) {
        entries[ObjectIdentifier(window)] = Entry(window: window, editor: editor)
        updateEditor()
    }
    func unregister(_ editor: SaffireMixerViewModel, window: NSWindow) {
        let key = ObjectIdentifier(window)
        guard entries[key]?.editor === editor else {return}
        entries[key] = nil
        updateEditor()
    }
    private func updateEditor() {
        entries = entries.filter { $0.value.window != nil && $0.value.editor != nil }
        let keyEditor = NSApp.keyWindow.flatMap { entries[ObjectIdentifier($0)]?.editor }
        let mainEditor = NSApp.mainWindow.flatMap { entries[ObjectIdentifier($0)]?.editor }
        let next = keyEditor ?? mainEditor
        guard editor !== next else {return}
        editorObserver = nil
        editor = next
        // Forward object changes, including initial read completion and busy
        // flags, rather than observing only changes of the editor reference.
        editorObserver = next?.objectWillChange.sink { [weak self,weak next] _ in
            guard next?.publishingMonitorOnly==false else {return}
            self?.objectWillChange.send()
        }
    }
}
private struct SaffireSnapshotCommandContextKey: EnvironmentKey {
    static let defaultValue: SaffireSnapshotCommandContext? = nil
}
extension EnvironmentValues {
    var saffireSnapshotCommands: SaffireSnapshotCommandContext? {
        get {self[SaffireSnapshotCommandContextKey.self]}
        set {self[SaffireSnapshotCommandContextKey.self] = newValue}
    }
}
extension View {
    func saffireSnapshotEditor(_ editor: SaffireMixerViewModel) -> some View {
        modifier(SaffireSnapshotEditorSource(editor: editor))
    }
}
private struct SaffireSnapshotEditorSource: ViewModifier {
    let editor: SaffireMixerViewModel
    @Environment(\.saffireSnapshotCommands) private var commandContext
    func body(content: Content) -> some View {
        content.background {
            if let commandContext {
                SaffireSnapshotWindowBinding(editor: editor, commandContext: commandContext)
                    .frame(width: 0, height: 0)
            }
        }
    }
}
private struct SaffireSnapshotWindowBinding: NSViewRepresentable {
    let editor: SaffireMixerViewModel
    let commandContext: SaffireSnapshotCommandContext
    func makeNSView(context: Context) -> SaffireSnapshotWindowView {
        let view = SaffireSnapshotWindowView(frame: .zero)
        view.configure(editor: editor, context: commandContext)
        return view
    }
    func updateNSView(_ view: SaffireSnapshotWindowView, context: Context) {
        view.configure(editor: editor, context: commandContext)
    }
    static func dismantleNSView(_ view: SaffireSnapshotWindowView, coordinator: ()) {view.stop()}
}
private final class SaffireSnapshotWindowView: NSView {
    private var editor: SaffireMixerViewModel?
    private var commandContext: SaffireSnapshotCommandContext?
    private weak var registeredWindow: NSWindow?
    private weak var registeredEditor: SaffireMixerViewModel?
    private weak var registeredContext: SaffireSnapshotCommandContext?
    private var scheduled = false
    private var stopped = false
    func configure(editor: SaffireMixerViewModel, context: SaffireSnapshotCommandContext) {
        guard self.editor !== editor || commandContext !== context || registeredWindow !== window else {return}
        self.editor = editor;commandContext = context
        scheduleBinding()
    }
    override func viewDidMoveToWindow() {super.viewDidMoveToWindow();scheduleBinding()}
    private func scheduleBinding() {
        guard !scheduled, !stopped else {return}
        scheduled = true
        // Updating command state during a SwiftUI render is not permitted.
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.stopped else {return}
            self.scheduled = false
            if self.registeredWindow === self.window, self.registeredEditor === self.editor,
               self.registeredContext === self.commandContext {return}
            self.removeRegistration()
            guard let window = self.window, let editor = self.editor, let context = self.commandContext else {return}
            self.registeredWindow = window;self.registeredEditor = editor;self.registeredContext = context
            context.register(editor, window: window)
        }
    }
    private func removeRegistration() {
        if let window = registeredWindow, let editor = registeredEditor, let context = registeredContext {
            context.unregister(editor, window: window)
        }
        registeredWindow = nil;registeredEditor = nil;registeredContext = nil
    }
    func stop() {
        stopped = true
        let window = registeredWindow, editor = registeredEditor, context = registeredContext
        registeredWindow = nil;registeredEditor = nil;registeredContext = nil
        DispatchQueue.main.async {
            if let window, let editor, let context {context.unregister(editor, window: window)}
        }
    }
}

struct SaffireSnapshotCommands: Commands {
    @ObservedObject private var context: SaffireSnapshotCommandContext
    init(context: SaffireSnapshotCommandContext) {_context = ObservedObject(wrappedValue: context)}
    private var editor: SaffireMixerViewModel? {context.editor}
    var body:some Commands {
        CommandGroup(replacing:.newItem) {
            Button("Open…") {SaffireSnapshotPanels.open(editor)}.keyboardShortcut("o").disabled(editor?.canUseSnapshotFile != true)
        }
        CommandGroup(replacing:.saveItem) {
            Button("Save") {SaffireSnapshotPanels.save(editor,as:false)}.keyboardShortcut("s").disabled(editor?.canUseSnapshotFile != true)
            Button("Save As…") {SaffireSnapshotPanels.save(editor,as:true)}.keyboardShortcut("s",modifiers:[.command,.shift]).disabled(editor?.canUseSnapshotFile != true)
            Divider()
            Button("Save To Hardware") {editor?.saveToDevice()}.disabled(editor?.canUseSnapshotFile != true || editor?.snapshot?.caps.storageAvailable != true)

        }
    }
}
@MainActor enum SaffireSnapshotPanels {
    static func open(_ editor:SaffireMixerViewModel?) {
        guard let editor,let model=editor.snapshot?.device.modelId,let format=try? SaffireSnapshotFormat.model(model) else {return}
        let panel=NSOpenPanel();panel.allowedContentTypes=[UTType(filenameExtension:format.suffix) ?? .data,.xml];panel.allowsMultipleSelection=false
        panel.message="Open a MixControl snapshot for the selected Saffire."
        if panel.runModal() == .OK,let url=panel.url {editor.openSnapshot(from:url)}
    }
    static func save(_ editor:SaffireMixerViewModel?,as saveAs:Bool) {
        guard let editor,let model=editor.snapshot?.device.modelId,let format=try? SaffireSnapshotFormat.model(model) else {return}
        if !saveAs,let url=editor.snapshotFileURL {editor.saveSnapshot(to:url);return}
        let panel=NSSavePanel();panel.allowedContentTypes=[UTType(filenameExtension:format.suffix) ?? .data]
        panel.nameFieldStringValue=editor.snapshotFileURL?.lastPathComponent ?? "Untitled.\(format.suffix)"
        panel.title="Save the current Snapshot";panel.canCreateDirectories=true;panel.allowsOtherFileTypes=true
        if panel.runModal() == .OK,let url=panel.url {editor.saveSnapshot(to:url.pathExtension.lowercased()==format.suffix ? url:url.appendingPathExtension(format.suffix))}
    }
}
