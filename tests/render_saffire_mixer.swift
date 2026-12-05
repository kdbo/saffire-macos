// Developer-only renderer: uses the memory transport from the test fixtures.
// This file is outside the app sources; it never connects to a driver/device.
import AppKit
import SwiftUI

@MainActor @main struct MixerPreview {
    static func main() throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        let bus = ASFWDriverConnector()
        bus.device.guid = 0x5052455649455701 // PREVIEW: isolate UI preferences
        bus.word(DiceWire.generalBase + 40 + 0x4c, 0x20c)
        bus.word(DiceWire.generalBase + 40 + 0x5c, 48000)
        bus.word(bus.ext + 0x54, 6) // storage available
        bus.word(bus.ext + 0x6d64 + 0x58, 2)
        for pair in 0..<3 { bus.word(bus.ext + 0x6d64 + 0x0c + 8 + UInt64(pair * 4), 0x00002525) }
        var routes: [UInt32] = []
        for input in 0..<18 {
            let sources: [UInt8] = [0x42, 0x43, 0x40, 0x41, 0x10, 0x11, 0x12, 0x13, 0x14,
                                    0x15, 0x16, 0x17, 0x06, 0x07, 0xf0, 0xf0, 0xb0, 0xb1]
            routes.append(UInt32(sources[input]) << 8 | UInt32(SaffireConsole.inputDestination(input)))
        }
        for output in 0..<6 { routes.append(UInt32(0x20 + output % 2) << 8 | UInt32(0x40 + output)) }
        routes += [0x2006, 0x2107, 0xf0be, 0xf0bf]
        bus.word(bus.ext + 0xd24, UInt32(routes.count))
        for (index, route) in routes.enumerated() {
            bus.word(bus.ext + 0xd28 + UInt64(index * 4), route)
            let level: UInt32 = [1800, 42, 850, 950, 0, 0, 0, 0, 0, 0, 0, 0, 550, 650, 0, 0, 2100, 2300][index % 18]
            bus.word(bus.ext + 0x4e8 + UInt64(index * 4), level << 16 | route)
        }
        for (inputs, db, pan) in [([0], -4.6, -0.1), ([1], -4.8, 0.1), ([2, 3], 0.0, 0.0), ([12, 13], -8.0, 0.0), ([16, 17], -2.0, 0.0)] {
            for cell in SaffireConsole.cells(outputs: [0, 1], inputs: inputs, level: db, pan: pan) {
                bus.word(bus.ext + 0x64 + UInt64(cell.offset), UInt32(cell.value))
            }
        }
        let model = SaffireMixerViewModel(connector: bus)
        let width = max(1020, Double(ProcessInfo.processInfo.environment["SAFFIRE_RENDER_WIDTH"] ?? "1820") ?? 1820)
        let content = VStack(spacing: 0) {
            Text("INTERFACE PREVIEW · SAMPLE DATA")
                .font(.system(size: 9, weight: .medium, design: .monospaced)).tracking(2)
                .foregroundStyle(Color.white.opacity(0.45)).padding(.top, 10)
            SaffireMixerView(viewModel: model)
        }.background(Color(red: 0.031, green: 0.075, blue: 0.153)).frame(width: width, height: 1030)
        let host = NSHostingView(rootView: content)
        let standaloneWindow = CommandLine.arguments.contains("--window")
        let window = NSWindow(contentRect: NSRect(x: -5000, y: -5000, width: width, height: 1030),
                              styleMask: standaloneWindow ? [.titled, .closable, .miniaturizable, .resizable] : [.borderless],
                              backing: .buffered, defer: false)
        window.title = "Safwire Control Panel"
        window.contentView = host
        window.orderFront(nil)
        let deadline = Date().addingTimeInterval(2)
        while Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        host.layoutSubtreeIfNeeded()
        host.displayIfNeeded()
        let captureView = standaloneWindow ? (host.superview ?? host) : host
        guard let rep = captureView.bitmapImageRepForCachingDisplay(in: captureView.bounds) else { fatalError("No render bitmap") }
        captureView.cacheDisplay(in: captureView.bounds, to: rep)
        guard let data = rep.representation(using: .png, properties: [:]) else { fatalError("No PNG") }
        let destination = CommandLine.arguments.dropFirst().first ?? "/private/tmp/saffire-mixcontrol-preview.png"
        try data.write(to: URL(fileURLWithPath: destination))
        print("Rendered \(Int(host.bounds.width)) × \(Int(host.bounds.height)): \(destination)")
        model.stopAutoRefresh()
        window.orderOut(nil)
    }
}
