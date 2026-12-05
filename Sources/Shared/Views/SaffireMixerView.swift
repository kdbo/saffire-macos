// Native Pro 24 console. All controls use the verified mixer transaction queue.
import SwiftUI
import AppKit
import Combine

enum SaffireTheme {
    static let background = Color(red: 0.031, green: 0.075, blue: 0.153)
    static let surface = Color(red: 0.055, green: 0.141, blue: 0.282)
    static let raised = Color(red: 0.102, green: 0.255, blue: 0.451)
    static let accent = Color(red: 0.322, green: 0.867, blue: 1.0)
    static let border = Color(red: 0.35, green: 0.65, blue: 1).opacity(0.25)
    static let secondary = Color(red: 0.651, green: 0.741, blue: 0.851)
    static let meterLow = Color(red: 0.08, green: 0.57, blue: 0.98)
    static let panel = LinearGradient(
        colors: [Color(red: 0.075, green: 0.192, blue: 0.365), surface],
        startPoint: .topLeading, endPoint: .bottomTrailing)
}

// Knobs and faders are drawn as lit console hardware in the style of a Neve
// desk: one key light from the upper left, a knurled grip around a turned
// aluminium face, and scooped fader caps that cast a shadow on the panel.
enum SaffireHardware {
    struct RGB { var r, g, b: Double }
    static func rgb(_ hex: UInt32) -> RGB {
        RGB(r: Double((hex >> 16) & 0xff) / 255, g: Double((hex >> 8) & 0xff) / 255, b: Double(hex & 0xff) / 255)
    }
    static func mix(_ a: RGB, _ b: RGB, _ t: Double) -> RGB {
        RGB(r: a.r + (b.r - a.r) * t, g: a.g + (b.g - a.g) * t, b: a.b + (b.b - a.b) * t)
    }
    static func shade(_ c: RGB, _ t: Double) -> RGB {
        t >= 0 ? mix(c, RGB(r: 1, g: 1, b: 1), t) : mix(c, RGB(r: 0, g: 0, b: 0), -t)
    }
    static func color(_ c: RGB, _ opacity: Double = 1) -> Color {
        Color(.sRGB, red: c.r, green: c.g, blue: c.b, opacity: opacity)
    }
    /// Anodised face colours for the FX knobs, one per function.
    enum Tint {
        static let aluminium = rgb(0xa3a9b0), grey = rgb(0x8a8e92), blue = rgb(0x3f6fa6), green = rgb(0x4f7d57)
        static let red = rgb(0x9b2f27), brown = rgb(0x6d5038), cyan = rgb(0x3f8fa9), yellow = rgb(0xbf9a3c)
        static func function(_ title: String) -> RGB {
            switch title {
            case "Threshold": return blue
            case "Ratio", "Q": return green
            case "Attack", "Harmonics": return brown
            case "Release": return grey
            case "Gain", "Input", "Output": return red
            case "Freq": return yellow
            default: return cyan // Reverb and VRM parameters
            }
        }
    }
    private static let light = -Double.pi * 0.75

    static func circle(_ r: CGFloat) -> Path { Path(ellipseIn: CGRect(x: -r, y: -r, width: r * 2, height: r * 2)) }
    private static func point(_ angle: Double, _ r: CGFloat) -> CGPoint {
        CGPoint(x: CGFloat(sin(angle)) * r, y: -CGFloat(cos(angle)) * r)
    }

    /// Scale printed on the panel around a knob; `angle` 0 points up.
    static func scale(_ c: GraphicsContext, count: Int, majorEvery: Int, inner: CGFloat, outer: CGFloat, width: CGFloat) {
        for i in 0..<count {
            let a = (-135 + Double(i) * 270 / Double(count - 1)) * .pi / 180
            let major = i % majorEvery == 0
            var tick = Path()
            tick.move(to: point(a, major ? inner : inner + (outer - inner) * 0.45))
            tick.addLine(to: point(a, outer))
            c.stroke(tick, with: .color(Color(red: 0.91, green: 0.94, blue: 0.98).opacity(major ? 0.88 : 0.5)),
                     style: StrokeStyle(lineWidth: major ? width : width * 0.65, lineCap: .round))
        }
    }

    /// Complete knob: shadow, knurled grip, collar, turned face and pointer.
    /// `value` 0...1 maps to -135°...135°.
    static func knob(_ c: GraphicsContext, radius R: CGFloat, value: Double, face: RGB,
                     pointer: RGB, teeth: Int) {
        let k = R / 22
        // cast shadow on the panel
        c.drawLayer { layer in
            layer.addFilter(.shadow(color: .black.opacity(0.75), radius: 1.6 * k, x: 1.1 * k, y: 2.6 * k))
            layer.fill(circle(R), with: .color(Color(red: 0.02, green: 0.03, blue: 0.04)))
        }
        c.fill(circle(R * 1.22), with: .radialGradient(Gradient(colors: [.black.opacity(0.45), .clear]),
                                                       center: CGPoint(x: 0.8 * k, y: 1.6 * k), startRadius: R, endRadius: R * 1.22))
        // knurled grip: every tooth is two facets, one turned toward the light
        let rIn = R * 0.86, dark = rgb(0x101318), lit = rgb(0x7a838e)
        for i in 0..<teeth {
            let t0 = Double(i) * 2 * .pi / Double(teeth), step = .pi / Double(teeth)
            for (side, a0) in [(1.0, t0), (-1.0, t0 + step)] {
                // facet angles are screen angles (0 = right), like `light`
                let mid = a0 + step / 2, d = mid - light
                let b = max(0, min(1, 0.42 + 0.34 * cos(d) + side * 0.2 * sin(d)))
                var facet = Path()
                facet.move(to: point(a0 + .pi / 2, R))
                for j in 1...2 { facet.addLine(to: point(a0 + step * Double(j) / 2 + .pi / 2, R)) }
                for j in (0...2).reversed() { facet.addLine(to: point(a0 + step * Double(j) / 2 + .pi / 2, rIn)) }
                facet.closeSubpath()
                c.fill(facet, with: .color(color(mix(dark, lit, b))))
            }
        }
        var gripRing = circle(R); gripRing.addPath(circle(rIn))
        c.fill(gripRing, with: .radialGradient(Gradient(stops: [
            .init(color: .black.opacity(0.45), location: 0), .init(color: .clear, location: 0.25),
            .init(color: .clear, location: 0.8), .init(color: .black.opacity(0.55), location: 1)]),
            center: .zero, startRadius: rIn, endRadius: R), style: FillStyle(eoFill: true))
        c.stroke(circle(R - 0.3), with: .linearGradient(Gradient(stops: [
            .init(color: .white.opacity(0.35), location: 0), .init(color: .clear, location: 0.5),
            .init(color: .black.opacity(0.4), location: 1)]),
            startPoint: CGPoint(x: -R, y: -R), endPoint: CGPoint(x: R, y: R)), lineWidth: 0.7)
        // collar
        c.fill(circle(rIn), with: .linearGradient(Gradient(colors: [color(rgb(0x454c56)), color(rgb(0x08090b))]),
                                                 startPoint: CGPoint(x: -R, y: -R), endPoint: CGPoint(x: R, y: R)))
        // turned (anodised) aluminium: conic sheen with two highlights, then turning marks
        let r = R * 0.8
        let hi = color(shade(face, 0.78)), mid = color(shade(face, 0.12)), lo = color(shade(face, -0.38))
        c.fill(circle(r), with: .conicGradient(Gradient(stops: [
            .init(color: mid, location: 0), .init(color: hi, location: 0.08), .init(color: mid, location: 0.18),
            .init(color: lo, location: 0.32), .init(color: mid, location: 0.5), .init(color: hi, location: 0.58),
            .init(color: mid, location: 0.68), .init(color: lo, location: 0.82), .init(color: mid, location: 1)]),
            center: .zero, angle: .radians(light + .pi / 2)))
        var turning = CGFloat(1.2), band = 0
        while turning < r {
            c.stroke(circle(turning), with: .color(band % 3 == 0 ? .black.opacity(0.07) : .white.opacity(0.05)), lineWidth: 0.35)
            turning += 0.55; band += 1
        }
        c.fill(circle(r), with: .radialGradient(Gradient(colors: [.clear, .black.opacity(0.35)]),
                                               center: .zero, startRadius: r * 0.7, endRadius: r))
        // painted pointer with its engraving shadow
        let a = (-135 + max(0, min(1, value)) * 270) * .pi / 180
        let w = max(1.4, R * 0.075)
        for (offset, paint) in [(CGFloat(0.35), Color.black.opacity(0.55)), (0, color(pointer))] {
            var line = Path()
            let shift = CGPoint(x: offset, y: offset)
            let p1 = point(a, R * 0.45), p2 = point(a, R * 0.74)
            line.move(to: CGPoint(x: p1.x + shift.x, y: p1.y + shift.y))
            line.addLine(to: CGPoint(x: p2.x + shift.x, y: p2.y + shift.y))
            c.stroke(line, with: .color(paint), style: StrokeStyle(lineWidth: offset > 0 ? w + 0.8 : w, lineCap: .round))
        }
    }

    /// Recessed fader slot along x = cx between y0 and y1.
    static func faderSlot(_ c: GraphicsContext, cx: CGFloat, y0: CGFloat, y1: CGFloat) {
        let outer = Path(roundedRect: CGRect(x: cx - 3.2, y: y0, width: 6.4, height: y1 - y0), cornerRadius: 3.2)
        c.fill(outer, with: .linearGradient(Gradient(stops: [
            .init(color: color(rgb(0x02050a)), location: 0), .init(color: color(rgb(0x1b2533)), location: 0.25),
            .init(color: color(rgb(0x3f4b5b)), location: 0.75), .init(color: color(rgb(0xa7b3c2)), location: 1)]),
            startPoint: CGPoint(x: cx - 3.2, y: 0), endPoint: CGPoint(x: cx + 3.2, y: 0)))
        let gap = Path(roundedRect: CGRect(x: cx - 2, y: y0 + 1.2, width: 4, height: y1 - y0 - 2.4), cornerRadius: 2)
        c.fill(gap, with: .linearGradient(Gradient(stops: [
            .init(color: .black, location: 0), .init(color: color(rgb(0x05080d)), location: 0.7),
            .init(color: color(rgb(0x1d2735)), location: 1)]),
            startPoint: CGPoint(x: cx - 2, y: 0), endPoint: CGPoint(x: cx + 2, y: 0)))
    }

    /// 20 × 28 pt fader cap centred on (cx, cy): two finger scoops around an index groove.
    static func faderCap(_ c: GraphicsContext, cx: CGFloat, cy: CGFloat, master: Bool) {
        let top = master ? rgb(0x4a4f57) : rgb(0xd3d7dc), mid = master ? rgb(0x24282e) : rgb(0x9da3aa)
        let low = master ? rgb(0x0d0f12) : rgb(0x5f656c), index = master ? rgb(0xe0463a) : rgb(0x15181c)
        let x = cx - 10, y = cy - 14
        let body = Path(roundedRect: CGRect(x: x, y: y, width: 20, height: 28), cornerRadius: 2.4)
        c.drawLayer { layer in
            layer.addFilter(.shadow(color: .black.opacity(0.8), radius: 2.5, x: 1.2, y: 4))
            layer.fill(body, with: .color(color(low)))
        }
        var cap = c
        cap.clip(to: body)
        for (a, b) in [(y + 0.8, y + 12.6), (y + 15.4, y + 24.6)] {
            cap.fill(Path(CGRect(x: x, y: a, width: 20, height: b - a)), with: .linearGradient(Gradient(stops: [
                .init(color: color(shade(top, 0.06)), location: 0), .init(color: color(low), location: 0.18),
                .init(color: color(mid), location: 0.62), .init(color: color(shade(top, 0.2)), location: 1)]),
                startPoint: CGPoint(x: 0, y: a), endPoint: CGPoint(x: 0, y: b)))
        }
        cap.fill(Path(CGRect(x: x, y: y + 24.6, width: 20, height: 3.4)), with: .linearGradient(
            Gradient(colors: [color(mid), .black]), startPoint: CGPoint(x: 0, y: y + 24.6), endPoint: CGPoint(x: 0, y: y + 28)))
        cap.fill(Path(CGRect(x: x, y: y + 12.6, width: 20, height: 2.8)), with: .color(color(shade(mid, 0.1))))
        cap.fill(Path(CGRect(x: x, y: y, width: 20, height: 28)), with: .linearGradient(Gradient(stops: [
            .init(color: .white.opacity(0.22), location: 0), .init(color: .clear, location: 0.12),
            .init(color: .clear, location: 0.85), .init(color: .black.opacity(0.45), location: 1)]),
            startPoint: CGPoint(x: x, y: 0), endPoint: CGPoint(x: x + 20, y: 0)))
        cap.fill(Path(CGRect(x: x + 0.6, y: y + 13.1, width: 18.8, height: 1.9)), with: .color(.black.opacity(0.6)))
        cap.fill(Path(CGRect(x: x + 0.9, y: y + 13.35, width: 18.2, height: 1.25)), with: .color(color(index)))
        var edge = Path(); edge.move(to: CGPoint(x: x + 2, y: y + 0.45)); edge.addLine(to: CGPoint(x: x + 18, y: y + 0.45))
        c.stroke(edge, with: .color(.white.opacity(0.18)), lineWidth: 0.5)
    }
}

/// Recessed level window, like the readout beside a console's master section.
struct SaffireLevelReadout: View {
    let text: String
    var compact = false
    @Environment(\.isEnabled) private var enabled
    var body: some View {
        Text(text).font(.system(size: compact ? 10 : 13, weight: .semibold, design: .monospaced)).monospacedDigit()
            .foregroundStyle(enabled ? SaffireTheme.accent : SaffireTheme.secondary)
            .lineLimit(1)
            .padding(.horizontal, compact ? 5 : 8).padding(.vertical, compact ? 2 : 3)
            .frame(minWidth: compact ? 42 : 76)
            .background(RoundedRectangle(cornerRadius: 4).fill(Color.black.opacity(0.55)))
            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Color.white.opacity(0.1), lineWidth: 0.5))
    }
}

/// A fader's level readout that also takes a typed level: click it, type
/// "-6", "+3 dB" or "-inf" and press Return. Escape leaves the level alone.
private struct SaffireLevelField: View {
    let db: Double
    let range: ClosedRange<Double>
    /// Channel readouts are compact and signed; the master's reads "dB".
    let signed: Bool
    let commit: (Double) -> Void
    @State private var draft: String?
    @FocusState private var focused: Bool
    @Environment(\.isEnabled) private var enabled
    private var text: String {
        if db <= range.lowerBound { return signed ? "−∞" : "−∞ dB" }
        return String(format: signed ? "%+.1f" : "%.1f dB", db)
    }
    var body: some View {
        if let typed = draft {
            TextField("dB", text: Binding(get: { typed }, set: { draft = $0 }))
                .textFieldStyle(.plain).focused($focused)
                .font(.system(size: signed ? 10 : 13, weight: .semibold, design: .monospaced))
                .multilineTextAlignment(.center).foregroundStyle(Color.black)
                .padding(.horizontal, signed ? 5 : 8).padding(.vertical, signed ? 2 : 3)
                .frame(width: signed ? 52 : 86)
                .background(RoundedRectangle(cornerRadius: 4).fill(Color.white))
                .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(SaffireTheme.accent, lineWidth: 2))
                .onSubmit {
                    guard let level = SaffireConsole.typedLevel(typed, range: range) else { NSSound.beep(); return }
                    draft = nil
                    commit(level)
                }
                .onExitCommand { draft = nil }
                .onChange(of: focused) { _, now in if !now { draft = nil } }
                .onAppear { DispatchQueue.main.async { focused = true } }
        } else {
            SaffireLevelReadout(text: text, compact: signed)
                .contentShape(Rectangle())
                .onTapGesture {
                    guard enabled else { return }
                    if NSEvent.modifierFlags.contains(.option) {
                        commit(min(range.upperBound, max(range.lowerBound, 0)))
                        return
                    }
                    draft = db <= range.lowerBound ? "-inf" : String(format: "%.1f", db)
                }
                .help("Click to type a level in dB; ⌥-click for 0 dB")
        }
    }
}

/// A name that reads as editable: a recessed well, outlined under the pointer,
/// white with black text while typing. Return or clicking elsewhere keeps the
/// new name; Escape puts the old one back.
private struct SaffireNameField: View {
    let placeholder: String
    let name: String
    var size: CGFloat = 10
    var weight: Font.Weight = .medium
    var alignment: TextAlignment = .center
    let commit: (String) -> Void
    @State private var draft: String?
    @State private var hovering = false
    @FocusState private var focused: Bool
    private var textColor: Color { focused ? .black : Color.white.opacity(0.92) }
    private var fill: Color { focused ? .white : Color.black.opacity(hovering ? 0.45 : 0.28) }
    private var outline: Color { focused ? SaffireTheme.accent : Color.white.opacity(hovering ? 0.35 : 0.14) }
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 4)
        TextField(placeholder, text: Binding(get: { draft ?? name }, set: { draft = $0 }))
            .textFieldStyle(.plain).font(.system(size: size, weight: weight))
            .multilineTextAlignment(alignment).lineLimit(1).focused($focused)
            .foregroundStyle(textColor)
            .padding(.horizontal, alignment == .center ? 4 : 7).padding(.vertical, 3)
            .background(shape.fill(fill))
            .overlay(shape.strokeBorder(outline, lineWidth: focused ? 2 : 0.6))
            .onHover { hovering = $0 }
            .onSubmit { finish(); focused = false }
            .onExitCommand { draft = nil; focused = false }
            .onChange(of: focused) { _, now in if !now { finish() } }
    }
    private func finish() {
        if let typed = draft, typed != name { commit(typed) }
        draft = nil
    }
}

/// The name a user gave the interface, kept on this Mac (SaffireUnitNames). It
/// is the Control Panel's only: Audio MIDI Setup and DAWs show the model.
@MainActor private final class SaffireDeviceName: ObservableObject {
    @Published private(set) var given: String?
    private let guid: UInt64
    init(guid: UInt64) {
        self.guid = guid
        given = SaffireUnitNames.load()[guid]
    }
    /// An empty name, or the model's, forgets the given one.
    func rename(_ typed: String, modelName: String) {
        var name = SaffireUnitNames.sanitized(typed)
        if name == modelName { name = "" }
        guard name != (given ?? "") else { return }
        SaffireUnitNames.save(guid, name: name)
        given = name.isEmpty ? nil : name
    }
}

private struct SaffireDeviceNameField: View {
    @StateObject private var name: SaffireDeviceName
    let modelName: String
    init(guid: UInt64, modelName: String) {
        _name = StateObject(wrappedValue: SaffireDeviceName(guid: guid))
        self.modelName = modelName
    }
    var body: some View {
        SaffireNameField(placeholder: modelName, name: name.given ?? modelName, size: 12, weight: .medium,
                         alignment: .trailing) {
            name.rename($0, modelName: modelName)
        }
        .frame(width: 230)
        .help("A name for this interface in the Control Panel. Audio MIDI Setup and your DAW keep the model's name; clear it to show the model here too.")
    }
}

/// The press that started a gesture is an ⌥-click, which resets a control
/// (0 dB, centre), as in Logic and Pro Tools. The drag gestures below see
/// every press first, so a separate tap gesture beside them never fires.
@MainActor private func saffireOptionClick() -> Bool {
    guard let event = NSApp.currentEvent, event.type == .leftMouseDown else { return false }
    return event.modifierFlags.contains(.option)
}

struct SaffireOutputPanel: Identifiable {
    var title: String
    var content: AnyView
    var onSelect: () -> Void = {}
    var id: String { title }
}

struct SaffireMixerAccessory {
    let title:String
    let sourceID:UInt8
    let content:AnyView
    var width:CGFloat=170
}

private struct SaffireMonitorHost<Content:View>:View {
    @ObservedObject var model:SaffireMixerViewModel
    let content:(SaffireMixerSnapshot)->Content
    var body:some View {
        if let state=model.snapshot {content(state)}
    }
}

// A distinct view-model lifetime for each selected GUID prevents queued edits,
// saved layouts and CoreAudio clock selections from crossing device boundaries.
@MainActor final class SaffireHardwareDevices: ObservableObject {
    @Published var devices: [FWDeviceInfo] = []
    @Published var selectedGUID: UInt64?
    /// The names users gave the units (SaffireUnitNames), by GUID.
    @Published private(set) var givenNames: [UInt64: String] = [:]
    var hasChoice: Bool { devices.count > 1 }
    /// "<given name or model> · <GUID>", in the Device menu and the device picker.
    func name(_ device: FWDeviceInfo) -> String {
        let model = SaffireHardwareModel.find(device.modelId)?.name ?? device.modelName
        return (givenNames[device.guid] ?? model) + String(format: " · %016llX", device.guid)
    }
    private struct Bus {
        let connector: ASFWDriverConnector
        let group: SaffireUnitGroupSettings
    }

    /// The Diagnostics view uses the connector from its own window.
    let unitGroup = SaffireUnitGroupSettings()
    private let connector: ASFWDriverConnector?
    private var buses: [UInt64: Bus] = [:]
    @Published private var deviceServices: [UInt64: UInt64] = [:]
    @Published private(set) var availableServices: [UInt64] = []
    private let queue = DispatchQueue(label: "be.kdbo.saffire.devices")
    private var reading = false

    init(connector: ASFWDriverConnector? = nil) { self.connector = connector }

    var selectedService: UInt64? { selectedGUID.flatMap { deviceServices[$0] } }
    var selectedConnector: ASFWDriverConnector? {
        selectedService.flatMap { buses[$0]?.connector }
    }
    var statusConnector: ASFWDriverConnector? {
        selectedConnector ?? availableServices.first.flatMap { buses[$0]?.connector }
    }
    var selectedUnitGroup: SaffireUnitGroupSettings? {
        selectedService.flatMap { buses[$0]?.group }
    }

    func refresh() {
        guard !reading else { return }
        if let connector {
            buses[0] = Bus(connector: connector, group: unitGroup)
        } else if let identifiers = ASFWDriverConnector.serviceIdentifiers() {
            for id in Set(buses.keys).subtracting(identifiers) {
                buses.removeValue(forKey: id)?.group.detach()
            }
            for id in identifiers where buses[id] == nil {
                buses[id] = Bus(connector: ASFWDriverConnector(registryEntryID: id),
                                group: SaffireUnitGroupSettings(registryEntryID: id))
            }
        }

        let services = buses.keys.sorted()
        if availableServices != services { availableServices = services }
        let connections = services.compactMap { id -> (UInt64, ASFWDriverConnector)? in
            guard let bus = buses[id] else { return nil }
            bus.group.refresh(bus.connector)
            return bus.connector.isConnected ? (id, bus.connector) : nil
        }
        let previous = Dictionary(grouping: devices) { deviceServices[$0.guid] ?? 0 }
        reading = true
        queue.async { [weak self] in
            let discovered = connections.map { id, connector in
                let devices = connector.getDiscoveredDevices(reportActivity: false) ?? previous[id] ?? []
                return (id, devices.filter {
                    $0.vendorId == 0x130e && SaffireHardwareModel.find($0.modelId) != nil
                })
            }
            DispatchQueue.main.async {
                guard let self else { return }
                self.reading = false
                self.updateDevices(discovered)
            }
        }
    }

    private func updateDevices(_ discovered: [(UInt64, [FWDeviceInfo])]) {
        let saved = SaffireUnitNames.load()
        var services: [UInt64: UInt64] = [:]
        var devices: [FWDeviceInfo] = []
        for (id, busDevices) in discovered {
            guard let group = buses[id]?.group else { continue }
            var names: [UInt64: String] = [:]
            var models: [UInt64: UInt32] = [:]
            for device in busDevices {
                let guid = device.guid
                if services[guid] == nil {
                    services[guid] = id
                    devices.append(device)
                }
                let model = SaffireHardwareModel.find(device.modelId)?.name ?? device.modelName
                names[guid] = saved[guid] ?? (model + String(format: " · %06llX", guid & 0xffffff))
                models[guid] = device.modelId
            }
            if group.models != models { group.models = models }
            if group.names != names { group.names = names }
        }
        devices.sort { $0.guid < $1.guid }
        let names = saved.filter { services[$0.key] != nil }
        if givenNames != names { givenNames = names }
        if deviceServices != services { deviceServices = services }
        if self.devices.map(\.guid) != devices.map(\.guid) { self.devices = devices }
        let nextSelection = selectedGUID.flatMap { services[$0] == nil ? nil : $0 } ?? devices.first?.guid
        if selectedGUID != nextSelection { selectedGUID = nextSelection }
    }
}

/// The mixer for one of several Saffires on the bus. The Control Panel app
/// chooses through its Device menu; this view, for an app without one, shows
/// the choice above the mixer when more than one interface is connected.
struct SaffireSelectableMixerView: View {
    let connector: ASFWDriverConnector
    @StateObject private var selection: SaffireHardwareDevices
    private let timer = Timer.publish(every: 2, on: .main, in: .common).autoconnect()
    init(connector: ASFWDriverConnector) {
        self.connector = connector
        _selection = StateObject(wrappedValue: SaffireHardwareDevices(connector: connector))
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if selection.hasChoice {
                Picker("Device", selection: $selection.selectedGUID) {
                    ForEach(selection.devices, id: \.guid) { device in
                        Text(selection.name(device)).tag(Optional(device.guid))
                    }
                }.pickerStyle(.menu).fixedSize().padding([.horizontal, .top])
            }
            SaffireMixerView(connector: connector, deviceGUID: selection.selectedGUID).id(selection.selectedGUID)
                .environment(\.saffireUnitGroup, selection.unitGroup)
        }
        .onAppear { selection.refresh() }
        .onReceive(timer) { _ in selection.refresh() }
    }
}

private struct SaffireUnitGroupKey: EnvironmentKey {
    static let defaultValue: SaffireUnitGroupSettings? = nil
}
extension EnvironmentValues {
    /// The unit group of the devices the mixer chooses from, when the app has one.
    var saffireUnitGroup: SaffireUnitGroupSettings? {
        get { self[SaffireUnitGroupKey.self] }
        set { self[SaffireUnitGroupKey.self] = newValue }
    }
}

/// Redraws `content` when `object` changes.
private struct SaffireObserved<Object: ObservableObject, Content: View>: View {
    @ObservedObject var object: Object
    @ViewBuilder let content: (Object) -> Content
    var body: some View { content(object) }
}

struct SaffireMixerView: View {
    @Environment(\.saffireUnitGroup) private var unitGroup
    @StateObject private var presentation:SaffireMixerPresentation
    private var viewModel:SaffireMixerViewModel {presentation.model}
    @State private var selectedMix = 0
    @State private var showSettings = false
    @State private var showMonitorHelp = false
    @State private var selectedOutputSection = "Routing"
    @State private var showMixerAccessory=false
    private var injectedMixerAccessory:SaffireMixerAccessory?
    private var outputPanels: [SaffireOutputPanel] = []
    init(connector: ASFWDriverConnector, deviceGUID: UInt64? = nil) {
        _presentation = StateObject(wrappedValue:SaffireMixerPresentation(SaffireMixerViewModel(connector:connector,deviceGUID:deviceGUID)))
    }
    // The same production view can be rendered by the hardware-free preview.
    init(viewModel: SaffireMixerViewModel, outputPanels: [SaffireOutputPanel] = [],
         initialOutputSection: String = "Routing", mixerAccessory:SaffireMixerAccessory?=nil,
         initialMixerAccessoryOpen:Bool=false) {
        _presentation = StateObject(wrappedValue:SaffireMixerPresentation(viewModel))
        self.outputPanels = outputPanels
        self.injectedMixerAccessory=mixerAccessory
        _showMixerAccessory=State(initialValue:initialMixerAccessoryOpen)
        _selectedOutputSection = State(initialValue: initialOutputSection)
    }
    private var mixerAccessory:SaffireMixerAccessory? {
        if injectedMixerAccessory==nil,!(viewModel.snapshot?.device.modelId==8 && selectedMix==8) {return nil}
        let source=viewModel.snapshot?.panelConfiguration?.sources.first(where:{$0.name=="FmRvb 0"})?.id ?? 0x4e
        return injectedMixerAccessory ?? (viewModel.snapshot?.device.modelId == 8 ? SaffireMixerAccessory(title:"Reverb",sourceID:source,content:AnyView(SaffireLiveReverbControls(state:viewModel.effects).disabled(!viewModel.effects.ready))) : nil)
    }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header
                if let error = viewModel.errorMessage { message(error, error: true) }
                if let saved = viewModel.saveMessage { message(saved, error: false) }
                if let state = viewModel.snapshot {
                    mixSelector
                    console(state)
                    HStack(alignment: .top, spacing: 16) {
                        VStack(spacing: 16) {
                            outputArea(state)
                        }.frame(maxWidth: .infinity)
                        SaffireMonitorHost(model:viewModel) {monitor($0)}.frame(width:246)
                    }
                    .disabled(viewModel.isSaving)
                } else {
                    VStack(spacing: 18) {
                        Image(systemName: "hifispeaker.and.homepod").font(.system(size: 44, weight: .ultraLight))
                            .foregroundStyle(SaffireTheme.accent)
                        Text(viewModel.isLoading ? "Reading your Saffire…" : "Your studio, connected.")
                            .font(.title2.weight(.medium))
                        Text("Connect a Focusrite Saffire Audio Interface and refresh to read its current mix.")
                            .foregroundStyle(SaffireTheme.secondary)
                        Button("Read from device") { viewModel.refresh() }.disabled(viewModel.isLoading)
                    }.frame(maxWidth: .infinity, minHeight: 400).saffirePanel()
                }
                footer
            }.padding(22)
        }
        .background(SaffireTheme.background)
        .foregroundStyle(Color.white.opacity(0.92))
        .tint(SaffireTheme.accent)
        .toggleStyle(SaffireLEDStyle())
        .preferredColorScheme(.dark)
        .navigationTitle("Safwire Control Panel")
        .saffireSnapshotEditor(viewModel)
        .onAppear { viewModel.startAutoRefresh() }
        .onDisappear { viewModel.stopAutoRefresh() }
        .onChange(of: viewModel.layout.stereoMixes) { _, _ in
            selectedMix = viewModel.layout.mix(selectedMix)[0]
        }
        .onChange(of: viewModel.layout.mixCountLimit) { _, _ in
            if !viewModel.layout.mixes.contains(where: { $0.contains(selectedMix) }) {
                selectedMix = 0
            }
        }
    }
    private var interfaceName: String {
        guard let device = viewModel.snapshot?.device else { return "Focusrite Saffire Audio Interface" }
        let model = device.modelName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !model.isEmpty else { return "Focusrite Saffire Audio Interface" }
        return model.localizedCaseInsensitiveContains("Focusrite") ? model : "Focusrite \(model)"
    }

    private var header: some View {
        HStack(spacing: 16) {
            Image("SaffireControlPanelMark")
                .resizable().interpolation(.high).scaledToFit()
                .frame(width: 48, height: 48)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text("SAFWIRE").font(.system(size: 11, weight: .bold, design: .rounded)).tracking(3)
                    .foregroundStyle(SaffireTheme.secondary)
                Text("Control Panel").font(.system(size: 27, weight: .semibold, design: .rounded))
            }
            Spacer(minLength: 12)
            if let state = viewModel.snapshot {
                VStack(alignment: .trailing, spacing: 7) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Circle().fill(SaffireTheme.accent).frame(width: 6, height: 6)
                        SaffireDeviceNameField(guid: state.device.guid, modelName: interfaceName)
                            .id(state.device.guid)
                    }
                    HStack(spacing: 5) {
                        let source = viewModel.clockSource ?? state.global.clockSourceIndex
                        let sourceName = viewModel.audioSettings.clockSources.first {
                            $0.id == viewModel.audioSettings.clockSource
                        }?.name ?? SaffireHardwareModel.find(state.device.modelId)?.clockSourceName(wire: source)
                            ?? (source == 12 ? "Internal" : DiceClockSource.name(source))
                        Text("\(viewModel.sampleRateText) kHz · \(sourceName) ·")
                            .foregroundStyle(SaffireTheme.secondary)
                        syncStatus
                    }.font(.system(size: 11))
                    Text(String(format: "GUID %016llX", state.device.guid))
                        .font(.system(size: 9, design: .monospaced))
                        .foregroundStyle(SaffireTheme.secondary).textSelection(.enabled)
                        .help("Unique FireWire device identifier")
                }
            }
            SaffireBusyGate(viewModel: viewModel) { busy in
                ZStack {
                    if busy { ProgressView().controlSize(.small) }
                }.frame(width:18,height:18)
                Button { viewModel.refresh() } label: { Image(systemName: "arrow.clockwise") }
                    .help("Read the current device settings").disabled(busy)
            }
            Button { showSettings.toggle() } label: { Image(systemName: "gearshape") }
                .popover(isPresented: $showSettings) {
                    settings.padding(20).frame(width: 480)
                        .foregroundStyle(Color.white.opacity(0.92))
                        .background(SaffireTheme.surface)
                        .preferredColorScheme(.dark)
                }
                .help("Device information")
            SaffireBusyGate(viewModel: viewModel) { busy in
                Button { viewModel.saveToDevice() } label: {
                    Label(viewModel.isSaving ? "Saving…" : "Save to Hardware", systemImage: "internaldrive")
                        .font(.system(size: 12, weight: .semibold))
                }.buttonStyle(.borderedProminent).foregroundStyle(SaffireTheme.background)
                    .disabled(busy || viewModel.snapshot?.caps.storageAvailable != true)
            }
        }
    }
    private var hasReverbSend:Bool {
        viewModel.snapshot?.device.modelId==8 && viewModel.layout.mixes.contains {$0.first==8}
    }
    private func mixTab(_ mix:Int)->some View {
        Button {selectedMix=mix} label: {
            HStack(spacing:6) {
                Text(viewModel.layout.mixName(mix))
                if viewModel.layout.mix(mix).count==2 {Image(systemName:"link").font(.system(size:9,weight:.bold))}
            }.font(.system(size:12,weight:.semibold))
                .padding(.horizontal,14).padding(.vertical,9)
                .background(selectedMix==mix ? SaffireTheme.accent:SaffireTheme.raised,in:RoundedRectangle(cornerRadius:8))
                .foregroundStyle(selectedMix==mix ? SaffireTheme.background:.white.opacity(0.7))
        }.buttonStyle(.plain).accessibilityAddTraits(selectedMix==mix ? [.isSelected]:[])
    }
    private var mixSelector: some View {
        HStack(spacing:12) {
            Text("MIXES").font(.system(size:10,weight:.bold)).tracking(2).foregroundStyle(SaffireTheme.secondary)
            ScrollView(.horizontal,showsIndicators:false) {
                HStack(spacing:6) {
                    ForEach(viewModel.layout.mixes.filter {!(hasReverbSend && $0.first==8)},id:\.first) {mixTab($0[0])}
                }
            }
            if hasReverbSend {mixTab(8).fixedSize()}
        }
    }
    private func console(_ state: SaffireMixerSnapshot) -> some View {
        return VStack(spacing: 14) {
            HStack(spacing: 10) {
                SaffireNameField(placeholder: "Mix name", name: viewModel.layout.mixName(selectedMix),
                                 size: 15, weight: .semibold, alignment: .leading) {
                    viewModel.renameMix(selectedMix, name: $0)
                }.frame(width: 160).id(selectedMix).help("Mix name")
                linkButton(linked: viewModel.layout.mix(selectedMix).count == 2,
                           title: "Link or split Mix \(selectedMix / 2 * 2 + 1) and Mix \(selectedMix / 2 * 2 + 2)") {
                    viewModel.toggleStereoMix(selectedMix)
                }
                .disabled(state.device.modelId==8 && selectedMix>=8)
                Text(viewModel.layout.mix(selectedMix).count == 2 ? "STEREO" : "MONO")
                    .font(.system(size: 9, weight: .bold)).tracking(1.4).foregroundStyle(SaffireTheme.secondary)
                    .fixedSize()
                if let configuration = state.panelConfiguration {
                    Text("\(state.caps.mixerInputCount) mixer slots · " + configuration.inputSourceSummary)
                        .font(.system(size: 10))
                        .foregroundStyle(SaffireTheme.secondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity)
                } else {
                    Spacer()
                }
                Menu {
                    ForEach(viewModel.layout.mixes.filter { !$0.contains(selectedMix) && !(state.device.modelId==8 && ($0.contains(8) || selectedMix>=8)) }, id: \.first) { outputs in
                        Button(viewModel.layout.mixName(outputs[0])) { viewModel.copyMix(selectedMix, to: outputs[0]) }
                    }
                } label: { Label("Copy mix", systemImage: "doc.on.doc") }
                    .fixedSize().menuStyle(.borderlessButton)
                Button("Clear mix") { viewModel.clearMix(selectedMix) }
                    .foregroundStyle(SaffireTheme.secondary)
                    .fixedSize()
            }
            HStack(alignment: .top, spacing: 12) {
                ScrollView(.horizontal,showsIndicators:true) {
                    HStack(alignment:.top,spacing:5) {
                        ForEach(viewModel.layout.inputs.filter { !(state.device.modelId==8 && selectedMix>=8) || $0.allSatisfy{$0<16} },id:\.first) {inputs in
                            channelStrip(state,inputs:inputs)
                        }
                    }.padding(.bottom,8)
                }
                if let accessory=mixerAccessory,(hasReverbSend && selectedMix==8) || showMixerAccessory {
                    accessory.content.frame(width:accessory.width,height:378)
                }
                Rectangle().fill(SaffireTheme.border).frame(width: 1, height: 390)
                masterStrip
            }
            .fixedSize(horizontal: false, vertical: true)
        }.saffirePanel()
            .disabled(viewModel.isSaving || state.caps.mixerReadOnly || (state.device.modelId==8 && selectedMix>=8 && state.effectsHardware?.mode != "FX"))
    }
    private func channelStrip(_ state:SaffireMixerSnapshot,inputs:[Int])->some View {
        let values=viewModel.strip(mix:selectedMix,inputs:inputs)
        let stripKey=viewModel.stripKey(mix:selectedMix,input:inputs[0])
        let key=SaffireStripPresentation(guid:state.device.guid,generation:state.device.generation,
            mix:selectedMix,mixOutputs:viewModel.layout.mix(selectedMix),inputs:inputs,
            sources:inputs.map{state.source(destination:SaffireConsole.inputDestination($0))},
            db:values.db,pan:values.pan,name:viewModel.inputName(inputs,state:state),
            muted:viewModel.mutedStrips.contains(stripKey),solo:viewModel.soloStrips.contains(stripKey),
            pfl:state.pflInputs == inputs,
            canRoute:state.canRoute,rateBank:state.rateBank,configuration:state.panelConfiguration,
            mixNames:viewModel.layout.mixNames)
        return SaffireCachedView(key:key,content:channelStripContents(state,inputs:inputs)).equatable()
    }
    private func channelStripContents(_ state: SaffireMixerSnapshot, inputs: [Int]) -> some View {
        let values = viewModel.strip(mix: selectedMix, inputs: inputs)
        let key = viewModel.stripKey(mix: selectedMix, input: inputs[0])
        let source = state.source(destination: SaffireConsole.inputDestination(inputs[0]))
        let category = state.panelConfiguration?.sources.first(where: { $0.id == source })?.kind
        return VStack(spacing: 10) {
            HStack {
                Text(category ?? (inputs[0] >= 16 ? "DAW" : (inputs[0] < 4 ? "ANALOGUE" : "DIGITAL")))
                    .font(.system(size: 8, weight: .bold)).tracking(1).foregroundStyle(SaffireTheme.secondary)
                Spacer(minLength: 0)
                Text(inputs.map { String($0 + 1) }.joined(separator: "/"))
                    .font(.system(size: 8, weight: .medium, design: .monospaced)).foregroundStyle(SaffireTheme.secondary)
            }
            sourcePicker(source: source, stereo: inputs.count == 2, includeMixes: false, title: SaffireConsole.inputName(inputs, state: state)) {
                viewModel.routeInput(inputs, source: $0)
            }.disabled(!state.canRoute)
            SaffireBalanceControl(value:Binding(get:{values.pan},set:{
                viewModel.setStrip(mix:selectedMix,inputs:inputs,db:values.db,pan:$0)
            }),stereo:inputs.count==2,live:{
                viewModel.setStrip(mix:selectedMix,inputs:inputs,db:values.db,pan:$0,editing:true)
            })
                .disabled(viewModel.layout.mix(selectedMix).count==1)
            HStack(spacing: 7) {
                SaffireFader(value: Binding(get: { values.db }, set: {
                    viewModel.setStrip(mix: selectedMix, inputs: inputs, db: $0, pan: values.pan)
                }), range: -60...12, live: {
                    viewModel.setStrip(mix: selectedMix, inputs: inputs, db: $0, pan: values.pan, editing: true)
                })
                HStack(spacing: 2) {
                    ForEach(inputs, id: \.self) { input in
                        SaffireMeter(state: viewModel.meterState, source: .input(input))
                    }
                }.frame(width: inputs.count == 2 ? 15 : 9)
            }.frame(height: 184)
            SaffireLevelField(db: values.db, range: -60...12, signed: true) {
                viewModel.setStrip(mix: selectedMix, inputs: inputs, db: $0, pan: values.pan)
            }
            HStack(spacing: 5) {
                stripButton("M", active: viewModel.mutedStrips.contains(key), color: .red) {
                    viewModel.toggleMute(mix: selectedMix, input: inputs[0])
                }.help("Mute this channel in the selected mix")
                stripButton("S", active: viewModel.soloStrips.contains(key), color: .yellow) {
                    viewModel.toggleSolo(mix: selectedMix, input: inputs[0])
                }.help("Solo in the selected mix")
                linkButton(linked: inputs.count == 2, title: "Link or split inputs \(inputs[0] / 2 * 2 + 1) and \(inputs[0] / 2 * 2 + 2)") {
                    viewModel.toggleStereoInput(inputs[0], mix: selectedMix)
                }
            }
            GeometryReader { geometry in
                stripButton("PFL", active: viewModel.snapshot?.pflInputs == inputs, color: .green) {
                    viewModel.togglePFL(inputs)
                }
                .frame(width: max(0, (geometry.size.width - 30) / 2))
                .frame(maxWidth: .infinity)
                .disabled(!state.canRoute)
                .accessibilityLabel("Pre-fade listen")
                .help("Pre-fade listen on monitor outputs 1/2; click again to restore routing")
            }.frame(height: 23)
            SaffireNameField(placeholder: "Channel", name: viewModel.inputName(inputs, state: state)) {
                viewModel.renameInput(inputs[0], name: $0)
            }.help("Channel name")
        }
        .padding(.horizontal, 9).padding(.vertical, 11)
        .frame(width: inputs.count == 2 ? 101 : 91)
        .background(inputs[0] >= 16 ? SaffireTheme.accent.opacity(0.045) : SaffireTheme.raised.opacity(0.46),
                    in: RoundedRectangle(cornerRadius: 9))
        .overlay(alignment: .top) {
            RoundedRectangle(cornerRadius: 1).fill(inputs[0] >= 16 ? SaffireTheme.accent : Color.blue.opacity(0.7))
                .frame(height: 2).padding(.horizontal, 10)
        }
    }
    private var masterStrip:some View {
        let key=SaffireMasterPresentation(mix:selectedMix,outputs:viewModel.layout.mix(selectedMix),
            name:viewModel.layout.mixName(selectedMix),db:viewModel.masterLevels[selectedMix] ?? 0,
            muted:viewModel.mutedMixes.contains(selectedMix),routes:viewModel.snapshot?.routes ?? Data(),
            canRoute:viewModel.snapshot?.canRoute ?? false,configuration:viewModel.snapshot?.panelConfiguration,
            pflOriginalRoutes:viewModel.snapshot?.pflOriginalRoutes ?? [:])
        return SaffireCachedView(key:key,content:masterStripContents).equatable()
    }
    private var masterStripContents: some View {
        VStack(spacing: 10) {
            Text("MIX OUTPUT").font(.system(size: 9, weight: .bold)).tracking(1.4).foregroundStyle(SaffireTheme.accent)
            Text(viewModel.layout.mixName(selectedMix)).font(.system(size: 14, weight: .semibold))
            HStack(spacing: 5) {
                let outputs = viewModel.layout.mix(selectedMix)
                ForEach(Array(outputs.enumerated()), id: \.element) { side, output in
                    VStack(spacing: 3) {
                        Text(outputs.count == 1 ? "MONO" : (side == 0 ? "LEFT" : "RIGHT"))
                            .font(.system(size: 8, weight: .medium)).foregroundStyle(SaffireTheme.secondary)
                        mixOutputMenu(output)
                    }
                }
            }
            HStack(spacing: 12) {
                SaffireFader(value: Binding(get: { viewModel.masterLevels[selectedMix] ?? 0 }, set: {
                    viewModel.setMaster(selectedMix, db: $0)
                }), range: -60...0, master: true, live: {
                    viewModel.setMaster(selectedMix, db: $0, editing: true)
                })
                HStack(spacing: 3) {
                    ForEach(viewModel.layout.mix(selectedMix), id: \.self) { output in
                        SaffireMeter(state: viewModel.meterState, source: .mix(output))
                    }
                }.frame(width: 19)
            }.frame(height: 188)
            SaffireLevelField(db: viewModel.masterLevels[selectedMix] ?? 0, range: -60...0, signed: false) {
                viewModel.setMaster(selectedMix, db: $0)
            }.accessibilityLabel("Mix level")
            stripButton("MUTE", active: viewModel.mutedMixes.contains(selectedMix), color: .red) {
                viewModel.toggleMixMute(selectedMix)
            }
            Text("MASTER").font(.system(size: 9, weight: .bold)).tracking(2).foregroundStyle(SaffireTheme.secondary)
        }.padding(11).frame(width: 148)
    }
    private func mixOutputMenu(_ output: Int) -> some View {
        let state = viewModel.snapshot
        let targets = state?.mixOutputTargets ?? []
        let source = state?.mixSource(output: output)
        let selected = targets.filter { source != nil && state?.mixOutputAssignment(destination: $0.id) == source }
        let title = selected.count > 1 ? "Many…" : (selected.first?.name ?? "Sel…")
        return Menu {
            ForEach(targets) { target in
                Toggle(target.name, isOn: Binding(
                    get: { guard let state = viewModel.snapshot, let source = state.mixSource(output: output) else { return false }; return state.mixOutputAssignment(destination: target.id) == source },
                    set: { viewModel.setMixOutput(output, destination: target.id, enabled: $0) }))
            }
        } label: { SaffireMenuLabel(title: title) }
         .menuStyle(.borderlessButton).menuIndicator(.hidden)
         .disabled(state?.canRoute != true || source == nil || targets.isEmpty)
         .accessibilityLabel("Mix \(output + 1) output destinations")
         .accessibilityValue(selected.map(\.name).joined(separator: ", "))
         .help("Send this mix channel to any checked hardware outputs")
    }
    private func outputArea(_ state: SaffireMixerSnapshot) -> some View {
        let hasBuiltinPreamps = [7,8,9].contains(state.device.modelId)
        let panelNames = outputPanels.map(\.title)
        let nativeSections = state.device.modelId==6 ? ["Preamps"] : (state.device.modelId==8 ? ["FX","VRM"]:[])
        let sections = ["Routing"] + nativeSections.filter{!panelNames.contains($0)} + (hasBuiltinPreamps && !panelNames.contains("Preamps") ? ["Preamps"] : []) + panelNames
        return VStack(alignment:.leading,spacing:10) {
            if sections.count>1 {
                SaffireChoice(title:"Section",selection:$selectedOutputSection,options:sections.map{($0,$0)})
                    .frame(width:240)
            }
            if let panel=outputPanels.first(where:{$0.title==selectedOutputSection}) {
                panel.content.id(panel.id).onAppear(perform:panel.onSelect)
            } else if nativeSections.contains(selectedOutputSection) {
                SaffireDSPPanel(state:viewModel.effects,section:selectedOutputSection,
                                headphone2:SaffireDSPRouting.headphoneLink(state).map { _ in Binding(
                                    get:{viewModel.snapshot.flatMap(SaffireDSPRouting.headphoneLink) ?? false},
                                    set:{viewModel.setVRMHeadphoneLink($0)}) }).id(selectedOutputSection)
            } else if selectedOutputSection=="Preamps" && hasBuiltinPreamps {
                SaffireSoftwarePreamps(viewModel:viewModel,name:interfaceName)
            } else {outputSection(state)}
        }
    }
    private func outputSection(_ state: SaffireMixerSnapshot) -> some View {
        HStack(alignment: .top, spacing: 12) {
            routing(state).frame(minWidth: 300, idealWidth: 360, maxWidth: 420, alignment: .leading)
            Rectangle().fill(SaffireTheme.border).frame(width: 1)
            outputLevels(state).frame(minWidth: 350, maxWidth: .infinity, alignment: .leading)
        }.fixedSize(horizontal: false, vertical: true).saffirePanel()
    }
    private func routing(_ state: SaffireMixerSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                sectionTitle("Output routing", symbol: "point.3.connected.trianglepath.dotted")
                Spacer()
                Menu("Presets") {
                    ForEach(SaffireRoutingPreset.allCases) { preset in
                        Button(preset.rawValue) { viewModel.routingPreset(preset) }
                    }
                }.fixedSize().menuStyle(.borderlessButton)
            }
            if let configuration = state.panelConfiguration {
                Text(configuration.summary).font(.system(size: 10)).foregroundStyle(SaffireTheme.secondary)
            }
            Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 11) {
                GridRow {
                    Text("DESTINATION"); Text("LEFT"); Text("RIGHT")
                }.font(.system(size: 8, weight: .bold)).foregroundStyle(SaffireTheme.secondary)
                if let configuration = state.panelConfiguration {
                    let analog = configuration.routingRows.filter(\.analog).map(\.name)
                    ForEach(configuration.routingRows, id: \.name) { row in
                        let pair = row.analog ? analog.firstIndex(of: row.name) : nil
                        routeRow(row.name, destinations: row.destinations, state: state,
                                 headphone: pair.flatMap { SaffireMonitorPreset.headphone(model: state.device.modelId, channel: $0 * 2) })
                    }
                } else {
                    routeRow("Monitor 1 / 2", destinations: [0x40, 0x41], state: state)
                    routeRow("Line 3 / 4 · Headphones", destinations: [0x42, 0x43], state: state)
                    routeRow("Line 5 / 6", destinations: [0x44, 0x45], state: state)
                    routeRow("S/PDIF", destinations: [0x06, 0x07], state: state)
                    if let bank = state.rateBank {
                        routeRow("Loopback", destinations: bank.loopbackDestinations, state: state)
                    }
                }
            }
        }.disabled(!state.canRoute)
    }
    private func routeRow(_ title: String, destinations: [UInt8], state: SaffireMixerSnapshot,
                          headphone: Int? = nil) -> some View {
        // The badge says it; the catalog's " · Headphones" would repeat it.
        let name = headphone == nil ? title : title.replacingOccurrences(of: " · Headphones", with: "")
        return GridRow {
            HStack(spacing: 5) {
                Text(name).font(.system(size: 11, weight: .medium)).lineLimit(1)
                if let headphone { SaffireHeadphoneBadge(number: headphone) }
            }.frame(maxWidth: 132, alignment: .leading).help(name)
            ForEach(destinations, id: \.self) { destination in
                let source = state.source(destination: destination)
                sourcePicker(source: source, stereo: false, title: routeSourceName(source)) {
                    viewModel.routeOutputs([destination], source: $0)
                }.disabled(source == nil)
            }
        }
    }
    private func routeSourceName(_ source: UInt8?) -> String {
        guard let source, (0x20...0x2f).contains(source) else {
            return viewModel.snapshot?.panelConfiguration?.sources.first(where: { $0.id == source })?.name ?? SaffireConsole.shortSource(source)
        }
        let output = Int(source - 0x20)
        let outputs = viewModel.layout.mix(output)
        return viewModel.layout.mixName(outputs[0]) + (outputs.count == 2 ? (output == outputs[0] ? " (L)" : " (R)") : "")
    }
    private func monitor(_ state: SaffireMixerSnapshot) -> some View {
        VStack(spacing: 16) {
            HStack {
                sectionTitle("Monitor", symbol: "speaker.wave.2")
                Spacer()
            }
            HStack(alignment: .top, spacing: 8) {
                ForEach(0..<((state.outputs.channelCount + 1) / 2), id: \.self) { pair in
                    VStack(spacing: 7) {
                        ForEach(0..<2, id: \.self) { side in
                            let channel = pair * 2 + side
                            if channel < state.outputs.channelCount {
                                SaffireMonitorOutputButton(channel: channel, mode: state.outputs.monitorMode(channel)) { fullLevel in
                                    viewModel.cycleMonitorOutput(channel, independent: fullLevel)
                                }
                            }
                        }
                        if let headphone = SaffireMonitorPreset.headphone(model: state.device.modelId, channel: pair * 2) {
                            SaffireHeadphoneBadge(number: headphone)
                        }
                    }
                }
            }
            HStack(spacing: 8) {
                Menu {
                    ForEach(SaffireMonitorPreset.presets(model: state.device.modelId)) { preset in
                        Button(preset.name) { viewModel.monitorPreset(preset) }
                    }
                } label: { SaffireMenuLabel(title: "Monitor Preset…") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).accessibilityLabel("Monitor preset")
                Button { showMonitorHelp = true } label: {
                    Image(systemName: "info.circle").font(.system(size: 14))
                        .frame(width: 22, height: 22).contentShape(Rectangle())
                }.buttonStyle(.plain).foregroundStyle(SaffireTheme.accent)
                    .help("Speaker connections for monitor presets")
                    .accessibilityLabel("Monitor preset connection guide")
                    .popover(isPresented: $showMonitorHelp, arrowEdge: .leading) {
                        SaffireMonitorHelp(modelID: state.device.modelId,
                            initialPresetName: SaffireMonitorPreset.presets(model: state.device.modelId)
                                .first(where: { $0.channels == state.outputs.monitorChannels })?.name ?? "Stereo")
                    }
            }
            SaffireMonitorKnob(value: Binding(
                get: { Double(viewModel.monitorValue(state)) },
                set: { viewModel.monitorLevel(Int($0)) }))
                .disabled(state.outputs.monitorChannels.isEmpty || ([5,6,222].contains(state.device.modelId) && state.outputs.monitorChannels.contains(where: { state.outputs.hardwareControlled($0) })))
            SaffireLevelReadout(text: state.outputs.monitorChannels.isEmpty ? "—" : "\(Int(Double(viewModel.monitorValue(state)) / 127 * 100))%")
                .disabled(state.outputs.monitorChannels.isEmpty)
                .accessibilityLabel("Monitor level")
            if [5,6,222].contains(state.device.modelId) {
                stripButton("H/W CONTROL", active: !state.outputs.monitorChannels.isEmpty && state.outputs.monitorChannels.allSatisfy { state.outputs.hardwareControlled($0) }, color: SaffireTheme.accent) {
                    viewModel.monitorHardwareControl()
                }.disabled(state.outputs.monitorChannels.isEmpty)
            }
            Text(state.outputs.monitorChannels.isEmpty ? "MONITOR OFF" : "OUTPUT " + state.outputs.monitorChannels.map { String($0 + 1) }.joined(separator: " / ")).font(.system(size: 9, weight: .bold)).tracking(1.4).foregroundStyle(SaffireTheme.secondary)
            HStack(spacing: 8) {
                stripButton("DIM", active: state.outputs.dim, color: .orange) { viewModel.change(.masterDim(!state.outputs.dim)) }
                stripButton("MUTE", active: state.outputs.mute, color: .red) { viewModel.change(.masterMute(!state.outputs.mute)) }
            }
            HStack(spacing: 8) {
                stripButton("L MUTE", active: state.outputs.monitorMuted(side: 0), color: .red) { viewModel.monitorSideMute(side: 0) }
                stripButton("R MUTE", active: state.outputs.monitorMuted(side: 1), color: .red) { viewModel.monitorSideMute(side: 1) }
            }
        }.saffirePanel()
    }
    private func outputLevels(_ state: SaffireMixerSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            sectionTitle("Output levels & groups", symbol: "slider.horizontal.3")
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
                ForEach(0..<((state.outputs.channelCount + 1) / 2), id: \.self) { pair in
                    GridRow {
                        ForEach(0..<2, id: \.self) { side in
                            if pair * 2 + side < state.outputs.channelCount {
                                outputLevel(state, output: pair * 2 + side)
                            }
                        }
                    }
                }
            }.frame(maxWidth: 460, alignment: .leading)
        }
    }
    private func outputLevel(_ state: SaffireMixerSnapshot, output: Int) -> some View {
        let title = output < 2 ? "Monitor \(output + 1)" : "Line \(output + 1)"
        return HStack(spacing: 8) {
            SaffireMonitorKnob(value: Binding(
                get: { Double(state.outputs.level(output)) },
                set: { viewModel.change(.level(output, Int($0))) }),
                diameter: 44, accessibilityName: "\(title) level")
                .disabled([5,6,222].contains(state.device.modelId) && state.outputs.hardwareControlled(output))
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(title).font(.system(size: 10, weight: .semibold)).lineLimit(1)
                    Spacer(minLength: 0)
                    SaffireLevelReadout(text: "\(Int(Double(state.outputs.level(output)) / 127 * 100))%", compact: true)
                        .accessibilityLabel("\(title) level")
                }
                Toggle("Mute", isOn: Binding(get: { state.outputs.muted(output) }, set: {
                    viewModel.change(.mute(output, $0))
                }))
                HStack(spacing: 8) {
                    Toggle("Group M", isOn: Binding(get: { state.outputs.assigned(output, dim: false) }, set: {
                        viewModel.change(.assignMute(output, $0))
                    })).help("Include \(title) in the monitor mute group")
                    Toggle("Dim", isOn: Binding(get: { state.outputs.assigned(output, dim: true) }, set: {
                        viewModel.change(.assignDim(output, $0))
                    })).help("Include \(title) in the monitor dim group")
                }
            }
        }.font(.system(size: 9)).toggleStyle(SaffireLEDStyle())
            .padding(6).frame(maxWidth: .infinity, alignment: .leading)
            .background(SaffireTheme.raised.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))
    }
    /// The unit's DICE chip: from its EAP capabilities, except the TCD3070
    /// (DICE III), which has no EAP space.
    private func chipset(_ state: SaffireMixerSnapshot) -> String {
        state.device.modelId == 222 ? "TCD3070 (DICE III)" : state.caps.asicLabel
    }
    private var appVersionDescription: String {
        let release = Bundle.main.object(forInfoDictionaryKey: "SaffireReleaseVersion") as? String
            ?? Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "Development"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        return "\(release) (build \(build))"
    }

    private var settings: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(interfaceName).font(.headline)
            LabeledContent("App version", value: appVersionDescription).textSelection(.enabled)
            if let state = viewModel.snapshot {
                LabeledContent("FireWire GUID") {
                    Text(String(format: "0x%016llX", state.device.guid))
                        .font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                }
                LabeledContent("Chipset", value: chipset(state))
                if let unitGroup {
                    SaffireObserved(object: unitGroup) { group in
                        if let prefix = group.channelPrefix(state.device.guid) {
                            LabeledContent("In your DAW") {
                                Text("Saffire Multi-Unit · \(prefix)").textSelection(.enabled)
                            }.help("The combined device's name, and what this unit's channels start with (\"\(prefix) Analogue 1\")")
                        }
                        if group.state.follows(state.device.guid) {
                            Text("This unit's sample rate and sync come from the Sync Master, \(group.name(group.state.master)). Change them on its page.")
                                .font(.caption).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                settingsMenu("Sample rate", selection: viewModel.audioSettings.sampleRate,
                             options: viewModel.audioSettings.sampleRates.map { hz in
                    (hz, "\((hz / 1000).formatted(.number.precision(.fractionLength(0...3)))) kHz")
                }, commit: viewModel.setSampleRate)
                    .disabled(!viewModel.audioSettings.canSetRate || viewModel.audioSettings.pendingDescription != nil)
                settingsMenu("Sync source", selection: viewModel.audioSettings.clockSource,
                             options: viewModel.audioSettings.clockSources.map { ($0.id, $0.name) },
                             commit: viewModel.setClockSource)
                    .disabled(!viewModel.audioSettings.canSetClockSource || viewModel.audioSettings.pendingDescription != nil)
                LabeledContent("Sync status") { syncStatus }
                if let configuration = state.panelConfiguration {
                    LabeledContent("Audio channels", value: "\(configuration.captureChannels) in · \(configuration.playbackChannels) out")
                    Text(configuration.summary).font(.caption).foregroundStyle(SaffireTheme.secondary)
                } else if let bank = state.rateBank {
                    LabeledContent("Audio channels", value: "\(bank.captureChannels) in · 8 out · \(bank.adatChannels) ADAT inputs")
                }
            }
            HStack(spacing: 12) {
                settingsMenu("Default audio buffer", selection: viewModel.audioSettings.defaultBufferFrames,
                             options: viewModel.audioSettings.bufferChoices.map { ($0, "\($0) samples") },
                             commit: viewModel.setDefaultBuffer)
                    .disabled(!viewModel.audioSettings.canSetBuffer || viewModel.audioSettings.pendingDescription != nil)
                if let frames = viewModel.audioSettings.bufferFrames {
                    Text("Current (Core Audio): \(frames) samples").font(.caption).foregroundStyle(.secondary)
                        .accessibilityLabel("Current Core Audio buffer: \(frames) samples")
                }
            }
            Text("Audio apps can choose their own stream buffer. Their choice takes precedence over this default. A default saved during active audio applies on the next idle connection.")
                .font(.caption).foregroundStyle(.secondary)
            if let pending = viewModel.audioSettings.pendingDescription {
                HStack { ProgressView().controlSize(.small); Text(pending) }.font(.caption)
            }
            if let error = viewModel.settingsError { Text(error).font(.caption).foregroundStyle(.red) }
            if let unitGroup {
                SaffireObserved(object: unitGroup) { group in unitGroupSettings(group) }
            }
            Divider()
            Button("Open Audio MIDI Setup") {
                NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Utilities/Audio MIDI Setup.app"))
            }
            Text("Stereo links and channel names are remembered on this Mac. Save to Hardware stores the device’s audio settings.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
    /// Several units run as one group: which is the Sync Master, and what the
    /// others lock to. Both are remembered and given back to the driver.
    @ViewBuilder private func unitGroupSettings(_ group: SaffireUnitGroupSettings) -> some View {
        if group.state.isGroup {
            Divider()
            Text("Unit group").font(.subheadline.weight(.semibold))
            if let combined = group.state.combined {
                Toggle("One audio device for all units", isOn: Binding(
                    get: { combined }, set: { group.chooseCombined($0) }))
                    .toggleStyle(.switch).controlSize(.small)
                    .help("On: the units appear as one audio device, the others synced to the Sync Master. Off: each unit is its own audio device with the sync source chosen on its own page.")
            }
            settingsMenu("Sync Master", selection: group.state.master,
                         options: group.state.members.map { ($0, group.name($0)) },
                         commit: { group.chooseMaster($0) })
            if group.state.combined == false {
                Text("Each unit runs on the sync source chosen on its own page. A unit set to FireWire Sync follows the Sync Master.")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                let syncOptions = SaffireUnitGroupSync.options(mask: group.state.syncMask)
                if !syncOptions.isEmpty {
                    settingsMenu("Other units sync to", selection: group.state.sync,
                                 options: syncOptions.map { ($0, SaffireUnitGroupSync.name($0) ?? "\($0)") },
                                 commit: { group.chooseSync($0) })
                }
                Text(group.state.sync == SaffireUnitGroupSync.fireWire
                     ? "The other units follow the Sync Master over FireWire. Changing either restarts the group's audio."
                     : "Cable the Sync Master's \(SaffireUnitGroupSync.name(group.state.sync) ?? "digital") output to the other units' input. Changing either restarts the group's audio.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            ForEach(group.state.members.filter { group.state.clocks[$0] != nil }, id: \.self) { guid in
                if let clock = group.state.clocks[guid] {
                    SaffireUnitClockRow(name: group.name(guid), clock: clock,
                                        master: guid == group.state.master)
                }
            }
            if let error = group.error { Text(error).font(.caption).foregroundStyle(.red) }
        }
    }
    private func settingsMenu<Value: Hashable>(_ label: String, selection: Value?,
                                               options: [(Value, String)],
                                               commit: @escaping (Value) -> Void) -> some View {
        let selectedTitle = options.first { $0.0 == selection }?.1 ?? "Unavailable"
        return LabeledContent(label) {
            Menu {
                ForEach(options, id: \.0) { value, title in
                    Button { commit(value) } label: {
                        HStack {
                            Text(title)
                            if selection == value { Image(systemName: "checkmark") }
                        }
                    }
                }
            } label: {
                HStack(spacing: 10) {
                    Text(selectedTitle).lineLimit(1)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold))
                }
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(SaffireTheme.background)
                .padding(.horizontal, 9).padding(.vertical, 6)
                .frame(minWidth: 112)
                .background(SaffireTheme.accent, in: RoundedRectangle(cornerRadius: 5))
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden)
            .fixedSize(horizontal: true, vertical: true)
            .accessibilityLabel(label).accessibilityValue(selectedTitle)
        }
    }
    private var syncStatus: some View {
        HStack(spacing: 5) {
            Circle().fill(viewModel.clockLocked == nil ? Color.secondary : (viewModel.clockLocked == true ? .green : .red)).frame(width: 7, height: 7)
            Text(viewModel.clockLocked.map { $0 ? "Locked" : "Unlocked" } ?? "Unknown")
                .foregroundStyle(viewModel.clockLocked == nil ? Color.secondary : (viewModel.clockLocked == true ? .green : .red))
        }
    }
    private var footer: some View {
        HStack(spacing: 8) {
            SaffireBusyGate(viewModel: viewModel) { busy in
                let applying = busy && viewModel.pendingCount > 0
                Circle().fill(applying ? Color.orange : SaffireTheme.accent).frame(width: 5, height: 5)
                Text(applying ? "Applying changes…" : "Live controls · Save to Hardware to keep device settings")
            }
            Spacer()
            SaffireMeterStatus(state: viewModel.meterState)
            if let date = viewModel.lastUpdateTime {
                Text(date.formatted(date: .omitted, time: .standard)).monospacedDigit()
            }
        }.font(.system(size: 10)).foregroundStyle(SaffireTheme.secondary)
    }
    private func sourcePicker(source: UInt8?, stereo: Bool, includeMixes: Bool = true, title: String, commit: @escaping (UInt8) -> Void) -> some View {
        Menu {
            let available = viewModel.snapshot?.panelConfiguration?.sources.map { ($0.id, $0.name) } ?? SaffireLabels.sources
            let options = available.filter { item in
                if viewModel.snapshot?.device.modelId==8,selectedMix>=8,
                   item.1.hasPrefix("FmRvb") {return false}
                if (0x20...0x2f).contains(item.0),
                   Int(item.0 - 0x20) >= (viewModel.layout.mixCountLimit ?? 16) { return false }
                if viewModel.snapshot?.panelConfiguration == nil && viewModel.snapshot?.rateBank?.allows(source: item.0) == false { return false }
                if !includeMixes && (0x20...0x2f).contains(item.0) { return false }
                guard stereo else { return true }
                if item.0 == 0xf0 { return true }
                if let configuration = viewModel.snapshot?.panelConfiguration {
                    guard let descriptor = configuration.sources.first(where: { $0.id == item.0 }) else { return false }
                    return descriptor.index.isMultiple(of: 2) && configuration.sources.contains(where: { $0.id == item.0 &+ 1 })
                }
                let firsts: Set<UInt8> = [0x42, 0x40, 0x06]
                return firsts.contains(item.0) || ((0x10...0x17).contains(item.0) ||
                    (0x20...0x2f).contains(item.0) || (0xb0...0xb7).contains(item.0)) && item.0.isMultiple(of: 2)
            }
            if let configuration = viewModel.snapshot?.panelConfiguration {
                if let off = options.first(where: { $0.0 == 0xf0 }) {
                    sourceChoice(off, selected: source, commit: commit)
                }
                ForEach(configuration.sourceGroups, id: \.name) { group in
                    let ids = Set(group.sources.map(\.id))
                    let choices = options.filter { ids.contains($0.0) }
                    if !choices.isEmpty {
                        Menu(group.name) {
                            ForEach(choices, id: \.0) { item in
                                sourceChoice(item, selected: source, commit: commit)
                            }
                        }
                    }
                }
            } else {
                ForEach(options, id: \.0) { item in
                    sourceChoice(item, selected: source, commit: commit)
                }
            }
        } label: {
            HStack(spacing: 3) {
                Text(title).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
                Image(systemName: "chevron.down").font(.system(size: 7, weight: .bold))
            }.font(.system(size: 10, weight: .medium)).padding(.horizontal, 7).padding(.vertical, 7)
                .background(SaffireTheme.background.opacity(0.65), in: RoundedRectangle(cornerRadius: 5))
        }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize(horizontal: false, vertical: true)
    }
    private func sourceChoice(_ item: (UInt8, String), selected: UInt8?, commit: @escaping (UInt8) -> Void) -> some View {
        Button { commit(item.0) } label: {
            HStack {
                Text(routeSourceName(item.0))
                if selected == item.0 { Image(systemName: "checkmark") }
            }
        }
    }
    private func linkButton(linked: Bool, title: String, action: @escaping () -> Void) -> some View {
        SaffireBusyGate(viewModel:viewModel) { busy in
            Button(action: action) {
                Image(systemName: linked ? "link" : "link.badge.plus")
                    .font(.system(size: 10, weight: .semibold)).frame(minWidth: 20, minHeight: 21)
                    .foregroundStyle(linked ? SaffireTheme.accent : SaffireTheme.secondary)
                    .background(linked ? SaffireTheme.accent.opacity(0.12) : SaffireTheme.background,
                                in: RoundedRectangle(cornerRadius: 4))
            }.buttonStyle(.plain).help(title).accessibilityLabel(title).accessibilityValue(linked ? "Stereo" : "Mono")
                .disabled(busy)
        }
    }
    private func stripButton(_ title: String, active: Bool, color: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.system(size: 9, weight: .bold)).frame(maxWidth: .infinity, minHeight: 23)
                .foregroundStyle(active ? SaffireTheme.background : SaffireTheme.secondary)
                .background(active ? color : SaffireTheme.background, in: RoundedRectangle(cornerRadius: 4))
        }.buttonStyle(.plain).accessibilityValue(active ? "On" : "Off")
    }
    private func sectionTitle(_ title: String, symbol: String) -> some View {
        Label(title, systemImage: symbol).font(.system(size: 12, weight: .semibold))
    }
    private func message(_ text: String, error: Bool) -> some View {
        Label(text, systemImage: error ? "exclamationmark.triangle" : "checkmark.circle")
            .font(.system(size: 11)).foregroundStyle(error ? Color.orange : SaffireTheme.accent)
            .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).saffirePanel()
    }
}

private struct SaffirePanel: ViewModifier {
    func body(content: Content) -> some View {
        content.padding(16).background(SaffireTheme.panel, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(SaffireTheme.border, lineWidth: 1))
    }
}
private extension View { func saffirePanel() -> some View { modifier(SaffirePanel()) } }

/// Pan (mono) or balance (stereo) pot: -1 left … 0 centre … 1 right. An
/// accent arc grows from the centre to the pointer, so the setting reads
/// at a glance; an ⌥-click returns it to the centre.
private struct SaffirePanKnob:View {
    @Binding var value:Double
    // As SaffireFader: called for every pointer move, `value` is committed
    // once when the drag ends, so turning the knob never waits for the
    // whole console to redraw.
    var live:((Double)->Void)?=nil
    @Environment(\.isEnabled) private var enabled
    @State private var dragStart:Double?
    @State private var dragValue:Double?
    @State private var resetting=false
    var body:some View {
        let shown=max(-1,min(1,dragValue ?? value))
        Canvas { context,size in
            var c=context
            let s:CGFloat=15, ring=s*1.13
            c.translateBy(x:size.width/2,y:size.height/2+2)
            // Path angles: 0 points right; the pot's 0 (centre) points up.
            let angle={(v:Double) in Angle.degrees(-90+v*135)}
            var track=Path()
            track.addArc(center:.zero,radius:ring,startAngle:angle(-1),endAngle:angle(1),clockwise:false)
            c.stroke(track,with:.color(.black.opacity(0.6)),style:StrokeStyle(lineWidth:4,lineCap:.round))
            if abs(shown)<0.01 {
                c.fill(Path(ellipseIn:CGRect(x:-2.4,y:-ring-2.4,width:4.8,height:4.8)),with:.color(SaffireTheme.accent))
            } else {
                var arc=Path()
                arc.addArc(center:.zero,radius:ring,startAngle:angle(min(0,shown)),endAngle:angle(max(0,shown)),clockwise:false)
                c.stroke(arc,with:.color(SaffireTheme.accent),style:StrokeStyle(lineWidth:4,lineCap:.round))
            }
            let legend={(t:String) in Text(t).font(.system(size:7.5,weight:.bold,design:.rounded)).foregroundColor(SaffireTheme.secondary)}
            c.draw(legend("L"),at:CGPoint(x:-ring*0.72-3,y:ring*0.72+3),anchor:.trailing)
            c.draw(legend("R"),at:CGPoint(x:ring*0.72+3,y:ring*0.72+3),anchor:.leading)
            let r=s*0.78
            SaffireHardware.knob(c,radius:r,value:(shown+1)/2,face:SaffireHardware.Tint.aluminium,
                                 pointer:SaffireHardware.rgb(0xf4f7fa),teeth:24)
            // A full-length pointer over the knob's own short one.
            let a=shown*135 * .pi/180
            let tip=CGPoint(x:sin(a)*r*0.98,y:-cos(a)*r*0.98), root=CGPoint(x:sin(a)*r*0.12,y:-cos(a)*r*0.12)
            var pointer=Path(); pointer.move(to:root); pointer.addLine(to:tip)
            c.stroke(pointer,with:.color(.black.opacity(0.75)),style:StrokeStyle(lineWidth:3.6,lineCap:.round))
            c.stroke(pointer,with:.color(.white),style:StrokeStyle(lineWidth:2,lineCap:.round))
        }.frame(width:54,height:40).contentShape(Rectangle()).opacity(enabled ? 1:0.45)
            .gesture(DragGesture(minimumDistance:0).onChanged { drag in
                if dragStart==nil {
                    dragStart=value
                    if saffireOptionClick() {
                        resetting=true
                        dragValue=nil
                        value=0
                    }
                }
                if resetting {return}
                var next=max(-1,min(1,(dragStart ?? value)-drag.translation.height/60))
                if abs(next)<0.02 {next=0}   // light centre detent
                if let live {
                    dragValue=next
                    live(next)
                } else {
                    value=next
                }
            }.onEnded {_ in
                if let final=dragValue {value=final}
                dragValue=nil
                dragStart=nil
                resetting=false
            })
            .accessibilityElement().accessibilityAddTraits(.allowsDirectInteraction)
            .accessibilityAdjustableAction { direction in
                value=max(-1,min(1,value+(direction == .increment ? 0.05:-0.05)))
            }
    }
}
private struct SaffireBalanceControl:View {
    @Binding var value:Double
    let stereo:Bool
    var live:((Double)->Void)?=nil
    @State private var shown:Double?
    private func centered(_ v:Double)->Bool {abs(v)<0.01}
    private func readout(_ v:Double)->String {
        if centered(v) {return stereo ? "L 100% · R 100%":"C"}
        return String(format:"%@ %.0f%%",v<0 ? "L":"R",abs(v)*100)
    }
    var body:some View {
        // The readout follows the pointer while it turns.
        let current=shown ?? value
        VStack(spacing:1) {
            SaffirePanKnob(value:Binding(get:{value},set:{shown=nil;value=$0}),
                           live:live.map {live in {shown=$0;live($0)}})
            Text(centered(current) ? "C":readout(current))
                .font(.system(size:9,weight:.semibold,design:.monospaced)).monospacedDigit()
                .foregroundStyle(centered(current) ? SaffireTheme.secondary:SaffireTheme.accent)
        }.frame(maxWidth:.infinity)
        .help((stereo ? "Stereo balance: ":"Pan: ")+readout(current)+". ⌥-click to centre.")
        .accessibilityElement(children:.contain)
        .accessibilityLabel(stereo ? "Stereo balance":"Pan")
        .accessibilityValue(readout(current))
        .accessibilityAction(named:Text(stereo ? "Reset left/right separation":"Reset to centre")) {value=0}
    }
}

private struct SaffireFader: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    var master = false
    // Called for every pointer move while dragging. The fader draws its own
    // position meanwhile and commits `value` once when the drag ends, so a
    // drag never waits for the whole console to redraw.
    var live: ((Double) -> Void)? = nil
    @State private var dragAnchor: Double?
    @State private var dragValue: Double?
    @State private var resetting = false
    var body: some View {
        GeometryReader { geometry in
            let height = max(1, geometry.size.height - 28)
            let shown = dragValue ?? value
            let fraction = max(0, min(1, (shown - range.lowerBound) / (range.upperBound - range.lowerBound)))
            Canvas { context, size in
                let span = range.upperBound - range.lowerBound
                let position = { (db: Double) in (1 - (db - range.lowerBound) / span) * height + 14 }
                // The slot sits right of centre to leave room for the printed scale.
                let cx = size.width / 2 + 5
                let legend = Color(red: 0.84, green: 0.89, blue: 0.95)
                for db in [-50.0, -40, -20, -9, -3, 3, 9] where db > range.lowerBound && db < range.upperBound {
                    let y = position(db)
                    context.fill(Path(CGRect(x: cx - 9, y: y - 0.35, width: 5, height: 0.7)), with: .color(legend.opacity(0.38)))
                    context.fill(Path(CGRect(x: cx + 4, y: y - 0.35, width: 5, height: 0.7)), with: .color(legend.opacity(0.38)))
                }
                for db in [-60, -30, -12, -6, 0, 6, 12] where range.contains(Double(db)) {
                    let y = position(Double(db)), unity = db == 0
                    context.draw(Text(db == -60 ? "∞" : (db > 0 ? "+\(db)" : "\(db)"))
                        .font(.system(size: 7, weight: .semibold, design: .rounded))
                        .foregroundColor(unity ? Color(red: 0.93, green: 0.96, blue: 0.98) : legend.opacity(0.8)),
                        at: CGPoint(x: cx - 11, y: y), anchor: .trailing)
                    context.fill(Path(CGRect(x: cx - (unity ? 10 : 8), y: y - (unity ? 0.7 : 0.45),
                                             width: unity ? 20 : 16, height: unity ? 1.4 : 0.9)),
                                 with: .color(Color(red: 0.93, green: 0.96, blue: 0.98).opacity(unity ? 0.92 : 0.55)))
                }
                SaffireHardware.faderSlot(context, cx: cx, y0: 9, y1: size.height - 9)
                SaffireHardware.faderCap(context, cx: cx, cy: (1 - fraction) * height + 14, master: master)
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                    let span = range.upperBound - range.lowerBound
                    if dragAnchor == nil, saffireOptionClick() {
                        // An ⌥-click anywhere on the fader sets 0 dB.
                        resetting = true
                        dragAnchor = value
                        dragValue = nil
                        value = min(range.upperBound, max(range.lowerBound, 0))
                    }
                    if resetting { return }
                    if dragAnchor == nil {
                        let capCenter = (1 - fraction) * height + 14
                        let trackFraction = max(0, min(1, 1 - (drag.startLocation.y - 14) / height))
                        // Grabbing the cap keeps the exact gain under the cursor;
                        // clicking the track still moves directly to that point.
                        dragAnchor = abs(drag.startLocation.y - capCenter) <= 14
                            ? value : range.lowerBound + trackFraction * span
                    }
                    let next = min(range.upperBound, max(range.lowerBound,
                                   (dragAnchor ?? value) - drag.translation.height / height * span))
                    if let live {
                        dragValue = next
                        live(next)
                    } else {
                        value = next
                    }
                }.onEnded { _ in
                    if let final = dragValue { value = final }
                    dragValue = nil
                    dragAnchor = nil
                    resetting = false
                })
        }
        .help("⌥-click for 0 dB")
        .accessibilityElement().accessibilityLabel("Level")
        .accessibilityValue((dragValue ?? value) <= -60 ? "Muted" : String(format: "%.1f decibels", dragValue ?? value))
        .accessibilityAdjustableAction { direction in
            value = min(range.upperBound, max(range.lowerBound, value + (direction == .increment ? 0.5 : -0.5)))
        }
    }
}
private enum SaffireMeterSource {
    case input(Int), mix(Int)
    func level(in levels: SaffireMeterLevels) -> Double? {
        switch self {
        case .input(let index): return levels.inputs[index]
        case .mix(let index): return levels.mixes[index]
        }
    }
}
private struct SaffireMeterStatus: View {
    @ObservedObject var state: SaffireMeterState
    var body: some View {
        Text(state.available ? "DEVICE METERS" : "METERS —")
            .font(.system(size: 8, weight: .semibold)).tracking(1)
    }
}
private struct SaffireMeter: View {
    @ObservedObject var state: SaffireMeterState
    let source: SaffireMeterSource
    private var level: Double? { source.level(in: state.levels) }
    private var available: Bool { state.available }
    var body: some View {
        Canvas { context, size in
            let fraction = level.map { max(0, min(1, (SaffireConsole.db($0) + 60) / 60)) } ?? 0
            let bounds = CGRect(origin:.zero,size:size)
            context.clip(to:Path(roundedRect:bounds,cornerRadius:2))
            context.fill(Path(bounds),with:.color(SaffireTheme.background))
            if available && fraction > 0 {
                var lit = context
                lit.clip(to:Path(CGRect(x:0,y:size.height*(1-fraction),width:size.width,height:size.height*fraction)))
                lit.fill(Path(bounds),with:.linearGradient(Gradient(stops:[
                    .init(color:SaffireTheme.meterLow,location:0),
                    .init(color:SaffireTheme.accent,location:0.58),
                    .init(color:.yellow,location:0.85),.init(color:.red,location:1)]),
                    startPoint:CGPoint(x:0,y:size.height),endPoint:.zero))
            }
            // Draw all scale gaps in one pass. Peak ballistics already run in
            // meterState; animating mask heights rebuilt the layout at display rate.
            var gaps = Path()
            for tick in 0..<30 {
                let y = (size.height-1)*CGFloat(tick)/29
                gaps.addRect(CGRect(x:0,y:y,width:size.width,height:1))
            }
            context.fill(gaps,with:.color(SaffireTheme.surface))
        }.accessibilityLabel("Device peak meter")
            .accessibilityValue(available && level != nil ? String(format: "%.1f dBFS", SaffireConsole.db(level!)) : "Unavailable")
    }
}

private struct SaffireMonitorKnob: View {
    @Binding var value: Double
    var diameter: CGFloat = 124
    var accessibilityName = "Monitor 1 and 2 level"
    @State private var dragStart: Double?
    var body: some View {
        let fraction = max(0, min(127, value)) / 127
        Canvas { context, size in
            var c = context
            let s = size.width / 2, large = diameter > 80
            c.translateBy(x: s, y: s)
            if large {
                // 0–10 legend around the scale; the level is shown in the readout below.
                SaffireHardware.scale(c, count: 21, majorEvery: 2, inner: s * 0.79, outer: s * 0.86, width: 1.3)
                for i in 0...10 {
                    let a = (-135 + Double(i) * 27) * .pi / 180
                    c.draw(Text("\(i)").font(.system(size: s * 0.105, weight: .semibold, design: .rounded))
                        .foregroundColor(SaffireTheme.secondary),
                           at: CGPoint(x: sin(a) * s * 0.935, y: -cos(a) * s * 0.935))
                }
            } else {
                SaffireHardware.scale(c, count: 11, majorEvery: 5, inner: s * 0.87, outer: s * 0.98, width: 1.3)
            }
            let r = large ? s * 0.72 : s * 0.8
            SaffireHardware.knob(c, radius: r, value: fraction,
                                 face: SaffireHardware.Tint.aluminium, pointer: SaffireHardware.rgb(0xf4f7fa),
                                 teeth: large ? 84 : 30)
            // A full-length white pointer over the knob's own short one, as on the balance.
            let a = (-135 + fraction * 270) * .pi / 180
            var pointer = Path()
            pointer.move(to: CGPoint(x: sin(a) * r * 0.2, y: -cos(a) * r * 0.2))
            pointer.addLine(to: CGPoint(x: sin(a) * r * 0.9, y: -cos(a) * r * 0.9))
            c.stroke(pointer, with: .color(.black.opacity(0.75)), style: StrokeStyle(lineWidth: large ? 5.5 : 3.6, lineCap: .round))
            c.stroke(pointer, with: .color(.white), style: StrokeStyle(lineWidth: large ? 3.2 : 2, lineCap: .round))
        }.frame(width: diameter, height: diameter).contentShape(Circle())
            .help("\(Int(fraction * 100))%")
            .gesture(DragGesture(minimumDistance: 0).onChanged { gesture in
                if dragStart == nil { dragStart = value }
                value = max(0, min(127, (dragStart ?? value) - gesture.translation.height * 0.65)).rounded()
            }.onEnded { _ in dragStart = nil })
            .accessibilityElement().accessibilityLabel(accessibilityName)
            .accessibilityValue("\(Int(value / 127 * 100)) percent")
            .accessibilityAdjustableAction { direction in value = min(127, max(0, value + (direction == .increment ? 1 : -1))) }
    }
}


struct SaffireLEDStyle: ToggleStyle {
    var ledColor:Color = SaffireTheme.accent
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            HStack(spacing: 5) {
                ZStack {
                    RoundedRectangle(cornerRadius: 4)
                        .fill(LinearGradient(colors: [Color(red: 0.16, green: 0.23, blue: 0.32),
                                                     SaffireTheme.background], startPoint: .top, endPoint: .bottom))
                    RoundedRectangle(cornerRadius: 4)
                        .strokeBorder(Color.white.opacity(configuration.isOn ? 0.16 : 0.10), lineWidth: 0.7)
                    Circle().fill(Color.black.opacity(0.7)).frame(width: 7, height: 7)
                    Circle().fill(configuration.isOn ? ledColor : Color(red: 0.10, green: 0.19, blue: 0.27))
                        .frame(width: 4.5, height: 4.5)
                        .shadow(color: configuration.isOn ? ledColor.opacity(0.7) : .clear, radius: 3)
                    if configuration.isOn {
                        Circle().fill(Color.white.opacity(0.7)).frame(width: 1.5, height: 1.5).offset(x: -0.6, y: -0.6)
                    }
                }.frame(width: 20, height: 15)
                 .shadow(color: Color.black.opacity(0.35), radius: 1, y: 1)
                configuration.label.foregroundStyle(SaffireTheme.secondary)
            }.contentShape(Rectangle())
        }.buttonStyle(SaffireLEDPressStyle()).opacity(enabled ? 1 : 0.45)
         .accessibilityAddTraits(configuration.isOn ? [.isSelected] : [])
         .accessibilityValue(configuration.isOn ? "On" : "Off")
    }
}

struct SaffireMenuLabel: View {
    let title: String
    var body: some View {
        HStack(spacing: 6) {
            Text(title).lineLimit(1)
            Spacer(minLength: 0)
            Image(systemName: "chevron.down").font(.system(size: 7, weight: .bold))
        }.font(.system(size: 10, weight: .medium))
         .foregroundStyle(SaffireTheme.accent)
         .padding(.horizontal, 7).padding(.vertical, 5)
         .background(SaffireTheme.background.opacity(0.65), in: RoundedRectangle(cornerRadius: 5))
         .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(SaffireTheme.border, lineWidth: 1))
    }
}

struct SaffireChoice<Value: Hashable>: View {
    let title: String
    @Binding var selection: Value
    let options: [(Value, String)]
    var body: some View {
        Menu {
            ForEach(options, id: \.0) { value, label in
                Button { selection = value } label: {
                    HStack {
                        Text(label)
                        if selection == value { Image(systemName: "checkmark") }
                    }
                }
            }
        } label: {
            SaffireMenuLabel(title: options.first { $0.0 == selection }?.1 ?? title)
        }.menuStyle(.borderlessButton).menuIndicator(.hidden)
         .accessibilityLabel(title)
         .accessibilityValue(options.first { $0.0 == selection }?.1 ?? title)
    }
}

private struct SaffireWhiteLEDFace: View {
    let lit: Bool
    let led: Color
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 3)
                .fill(LinearGradient(colors: [Color(red:0.96,green:0.98,blue:1), Color(red:0.62,green:0.69,blue:0.77)], startPoint:.top,endPoint:.bottom))
            RoundedRectangle(cornerRadius: 3).strokeBorder(.white.opacity(0.4),lineWidth:0.6)
            Circle().fill(Color(red:0.13,green:0.20,blue:0.27)).frame(width:6,height:6)
            Circle().fill(lit ? led : Color(red:0.21,green:0.29,blue:0.36)).frame(width:4,height:4)
                .shadow(color:lit ? led.opacity(0.8) : .clear,radius:2)
        }.frame(width:18,height:14).shadow(color:.black.opacity(0.4),radius:1,y:1)
    }
}
/// Headphone output `number` plays the output pair it sits next to.
/// One unit's clock in the group: what it runs on and whether it is locked.
private struct SaffireUnitClockRow: View {
    let name: String
    let clock: SaffireUnitClock
    let master: Bool
    var body: some View {
        LabeledContent(master ? "\(name) (Sync Master)" : name) {
            HStack(spacing: 6) {
                Circle().fill(color).frame(width: 7, height: 7)
                Text("\(clock.sourceName) · \(status)")
            }
            .font(.caption)
        }
        .accessibilityElement(children: .combine)
    }
    private var status: String {
        switch clock.lock {
        case .locked: return "Locked"
        case .unlocked: return "Not locked"
        case .unknown: return "Lock unknown"
        }
    }
    private var color: Color {
        switch clock.lock {
        case .locked: return .green
        case .unlocked: return .red
        case .unknown: return .secondary
        }
    }
}

private struct SaffireHeadphoneBadge: View {
    let number: Int
    var body: some View {
        HStack(spacing: 1) {
            Image(systemName: "headphones").font(.system(size: 12, weight: .semibold))
            Text(String(number)).font(.system(size: 11, weight: .bold, design: .monospaced))
        }
        .foregroundStyle(SaffireTheme.accent)
        .help("Headphone output \(number) plays this output pair")
        .accessibilityElement(children: .ignore).accessibilityLabel("Headphones \(number)")
    }
}
private struct SaffireMonitorOutputButton: View {
    let channel: Int
    let mode: SaffireMonitorOutputMode
    let action: (Bool) -> Void
    private var description: String {
        switch mode {
        case .controlled: return "Monitor controlled"
        case .muted: return "Muted, not monitor controlled"
        case .independent: return "Independent of monitor control"
        }
    }
    var body: some View {
        Button { action(NSEvent.modifierFlags.contains(.shift)) } label: {
            HStack(spacing: 4) {
                SaffireWhiteLEDFace(lit: mode != .independent, led: mode == .muted ? .red : SaffireTheme.accent)
                Text(String(channel + 1)).font(.system(size:10,weight:.semibold,design:.monospaced))
                    .foregroundStyle(mode == .controlled ? SaffireTheme.accent : SaffireTheme.secondary)
            }.frame(width:34,height:20,alignment:.leading).contentShape(Rectangle())
        }.buttonStyle(SaffireLEDPressStyle())
         .help("Output \(channel + 1): \(description). Click to cycle controlled, muted and independent. Shift-click for independent full level.")
         .accessibilityLabel("Monitor output \(channel + 1)").accessibilityValue(description)
         .accessibilityAction(named: "Set independent full level") { action(true) }
    }
}
struct SaffireSegments<Value: Hashable>: View {
    let title: String
    @Binding var selection: Value
    let options: [(Value, String)]
    var body: some View {
        HStack(spacing: 8) {
            ForEach(options, id: \.0) { value, label in
                Button { selection = value } label: {
                    HStack(spacing: 4) {
                        SaffireWhiteLEDFace(lit: selection == value, led: SaffireTheme.accent)
                        Text(label).font(.system(size:10,weight:.medium))
                            .foregroundStyle(selection == value ? SaffireTheme.accent : SaffireTheme.secondary)
                            .fixedSize()
                    }.padding(.vertical,3).contentShape(Rectangle())
                }.buttonStyle(SaffireLEDPressStyle()).accessibilityLabel("\(title): \(label)")
                 .accessibilityAddTraits(selection == value ? [.isSelected] : [])
                 .accessibilityValue(selection == value ? "Selected" : "Not selected")
            }
        }.fixedSize(horizontal:true,vertical:false)
    }
}


private struct SaffireLEDPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .offset(y: configuration.isPressed ? 0.7 : 0)
            .brightness(configuration.isPressed ? -0.06 : 0)
    }
}


// Only the edited strip needs a new control tree. Meter subviews retain their
// own subscriptions; live meter updates do not depend on this presentation key.
private struct SaffireStripPresentation:Equatable {
    let guid:UInt64
    let generation:UInt32
    let mix:Int
    let mixOutputs:[Int]
    let inputs:[Int]
    let sources:[UInt8?]
    let db:Double
    let pan:Double
    let name:String
    let muted:Bool
    let solo:Bool
    let pfl:Bool
    let canRoute:Bool
    let rateBank:SaffireRateBank?
    let configuration:SaffirePanelConfiguration?
    let mixNames:[Int:String]
}
private struct SaffireMasterPresentation:Equatable {
    let mix:Int
    let outputs:[Int]
    let name:String
    let db:Double
    let muted:Bool
    let routes:Data
    let canRoute:Bool
    let configuration:SaffirePanelConfiguration?
    let pflOriginalRoutes:[UInt8:UInt8]
}
private struct SaffireCachedView<Key:Equatable,Content:View>:View,Equatable {
    let key:Key
    let content:Content
    var body:some View {content}
    static func ==(lhs:Self,rhs:Self)->Bool {lhs.key==rhs.key}
}

// The console's busy state as it is shown (shownBusyPublisher): only reads and
// writes that last show, so a turning knob does not dim these controls on and
// off. Each gate redraws only its own content, not a cached channel strip.
private struct SaffireBusyGate<Content:View>:View {
    let viewModel:SaffireMixerViewModel
    let content:(Bool)->Content
    @State private var busy:Bool
    init(viewModel:SaffireMixerViewModel,@ViewBuilder content:@escaping(Bool)->Content) {
        self.viewModel=viewModel;self.content=content
        _busy=State(initialValue:viewModel.isSaving)
    }
    var body:some View {
        content(busy)
            .onReceive(viewModel.shownBusyPublisher) {next in
                if busy != next {busy=next}
            }
    }
}


// Shared spacing for editable preamp controls. Physical gain is not represented
// by an uneditable level row.
struct SaffirePreampField<Content:View>:View {
    let title:String
    let content:Content
    init(_ title:String,@ViewBuilder content:()->Content){self.title=title;self.content=content()}
    var body:some View {
        HStack(spacing:4) {
            Text(title).font(.system(size:9)).foregroundStyle(SaffireTheme.secondary).frame(width:56,alignment:.leading)
            content
        }
    }
}
struct SaffirePreampCard<Source:View,Extra:View>:View {
    let title:String
    let showsSource:Bool
    let compact:Bool
    let source:Source
    let extra:Extra
    init(channel:Int,compact:Bool=false,title:String?=nil,showsSource:Bool=true,@ViewBuilder source:()->Source,@ViewBuilder extra:()->Extra) {
        self.title=title ?? "INPUT \(channel+1)";self.showsSource=showsSource;self.compact=compact;self.source=source();self.extra=extra()
    }
    var body:some View {
        VStack(alignment:.leading,spacing:6) {
            Text(title).font(.caption.bold())
            if showsSource {SaffirePreampField("Source"){source}}
            extra
        }.padding(8).frame(maxWidth:.infinity,minHeight:compact ? 58 : 82,alignment:.topLeading)
         .background(SaffireTheme.background.opacity(0.6),in:RoundedRectangle(cornerRadius:6))
    }
}
struct SaffireSoftwarePreamps:View {
    let viewModel:SaffireMixerViewModel
    let name:String
    @State private var inputState:Data?
    init(viewModel:SaffireMixerViewModel,name:String) {
        self.viewModel=viewModel;self.name=name
        _inputState=State(initialValue:viewModel.snapshot?.inputs)
    }
    var body:some View {
        VStack(alignment:.leading,spacing:12) {
            Text("Preamps · \(name)").font(.title3.bold())
            if let inputs=inputState {
                LazyVGrid(columns:Array(repeating:GridItem(.flexible(),spacing:8,alignment:.leading),count:4),spacing:8) {
                    ForEach(0..<4,id:\.self) {channel in
                        SaffirePreampCard(channel:channel,title:channel>=2 ? "LINE \(channel+1)" : nil,showsSource:channel<2) {
                            if channel<2 {
                                SaffireSegments(title:"Input \(channel+1) jack mode",selection:Binding(
                                    get:{SaffireWire.word(inputs,0) & (2 << (channel*16)) != 0},
                                    set:{viewModel.change(.instrument(channel,$0))}),options:[(false,"Line"),(true,"Inst")])
                            }
                        } extra: {
                            if channel>=2 {
                                SaffirePreampField("Gain") {
                                    SaffireSegments(title:"Input \(channel+1) line gain",selection:Binding(
                                        get:{SaffireWire.word(inputs,4) & (1 << ((channel-2)*16)) != 0},
                                        set:{viewModel.change(.sensitiveLine(channel-2,$0))}),options:[(false,"Lo Gain"),(true,"Hi Gain")])
                                        .help("Maximum input at 0 dBFS: Lo Gain +16 dBu; Hi Gain −10 dBV.")
                                }
                            }
                        }
                    }
                }
            }
            Text("Line inputs 3/4 · maximum input at 0 dBFS: Lo Gain +16 dBu · Hi Gain −10 dBV.")
                .font(.caption).foregroundStyle(SaffireTheme.secondary)
        }.padding(18).frame(maxWidth:.infinity,alignment:.leading)
         .background(SaffireTheme.surface.opacity(0.55),in:RoundedRectangle(cornerRadius:12))
         .onReceive(viewModel.$snapshot.map{$0?.inputs}.removeDuplicates()) {next in
             if inputState != next {inputState=next}
         }
    }
}
