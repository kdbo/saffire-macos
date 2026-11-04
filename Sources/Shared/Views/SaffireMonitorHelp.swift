import SwiftUI

// Read-only: browsing this guide has no connector or view-model reference.
struct SaffireMonitorHelp: View {
    let modelID: UInt32
    let initialPresetName: String
    @State private var selection: String
    @Environment(\.dismiss) private var dismiss
    init(modelID: UInt32, initialPresetName: String) {
        self.modelID = modelID
        self.initialPresetName = initialPresetName
        let presets = SaffireMonitorPreset.presets(model: modelID)
        _selection = State(initialValue: presets.contains(where: { $0.name == initialPresetName }) ? initialPresetName : "Stereo")
    }
    private var presets: [SaffireMonitorPreset] { SaffireMonitorPreset.presets(model: modelID) }
    private var preset: SaffireMonitorPreset { presets.first(where: { $0.name == selection }) ?? presets[0] }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Label("Monitor connections", systemImage: "info.circle")
                        .font(.system(size: 16, weight: .semibold))
                    Text(SaffireHardwareModel.find(modelID)?.name ?? "Saffire")
                        .font(.caption).foregroundStyle(SaffireTheme.secondary)
                }
                Spacer()
                Button("Done") { dismiss() }.controlSize(.small)
            }
            HStack(spacing: 12) {
                Text("View preset").font(.caption.weight(.medium))
                SaffireChoice(title: "View preset", selection: $selection,
                              options: presets.map { ($0.name, $0.name) })
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if preset.connections.isEmpty {
                        VStack(spacing: 10) {
                            Image(systemName: "speaker.slash.fill").font(.system(size: 32))
                            Text("All analogue outputs muted").font(.headline)
                        }.frame(maxWidth: .infinity).frame(height: 120)
                            .foregroundStyle(SaffireTheme.secondary)
                    } else {
                        SaffireSpeakerDiagram(connections: preset.connections)
                        Text("Connect the numbered analogue outputs to powered speakers or amplifier inputs.")
                            .font(.caption).foregroundStyle(SaffireTheme.secondary)
                        Grid(alignment: .leading, horizontalSpacing: 26, verticalSpacing: 7) {
                            GridRow {
                                Text("SAFFIRE OUTPUT")
                                Text("SPEAKER")
                            }.font(.system(size: 9, weight: .bold)).foregroundStyle(SaffireTheme.secondary)
                            ForEach(preset.connections) { connection in
                                GridRow {
                                    Text("Output \(connection.channel + 1)")
                                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                        .foregroundStyle(SaffireTheme.accent)
                                    Text(connection.speaker).font(.system(size: 12))
                                }
                            }
                        }
                        if let phones = preset.headphoneNumber {
                            Label("Headphone output \(phones) shares this output pair and its monitor control.", systemImage: "headphones")
                                .font(.caption).foregroundStyle(SaffireTheme.secondary)
                        }
                    }
                    Text(preset.connectionNote).font(.caption).fixedSize(horizontal: false, vertical: true)
                    if !preset.connections.isEmpty {
                        Text("The preset selects the volume, mute and dim group; it does not change audio routing. Existing grey outputs remain unmanaged.")
                            .font(.caption).foregroundStyle(SaffireTheme.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }.padding(.vertical, 2)
            }.frame(height: preset.connections.isEmpty ? 180 : 480)
            Text("Viewing this guide does not change your settings.")
                .font(.system(size: 10)).foregroundStyle(SaffireTheme.secondary)
        }
        .padding(20).frame(width: 500)
        .background(SaffireTheme.background).foregroundStyle(.white.opacity(0.94))
        .tint(SaffireTheme.accent).preferredColorScheme(.dark)
    }
}
private struct SaffireSpeakerDiagram: View {
    let connections: [SaffireMonitorConnection]
    private func point(_ position: SaffireMonitorConnection.Position) -> UnitPoint {
        switch position {
        case .left: return .init(x: 0.23, y: 0.18)
        case .right: return .init(x: 0.77, y: 0.18)
        case .centre: return .init(x: 0.5, y: 0.14)
        case .sub: return .init(x: 0.72, y: 0.42)
        case .rearLeft: return .init(x: 0.23, y: 0.83)
        case .rearRight: return .init(x: 0.77, y: 0.83)
        case .sideLeft: return .init(x: 0.1, y: 0.55)
        case .sideRight: return .init(x: 0.9, y: 0.55)
        }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("SPEAKER LAYOUT · TOP VIEW")
                .font(.system(size: 9, weight: .bold)).tracking(0.8)
                .foregroundStyle(SaffireTheme.secondary)
            GeometryReader { geometry in
                ZStack {
                    RoundedRectangle(cornerRadius: 12).fill(SaffireTheme.surface)
                    RoundedRectangle(cornerRadius: 12).strokeBorder(SaffireTheme.border)
                    VStack(spacing: 5) {
                        Image(systemName: "person.fill").font(.system(size: 23))
                        Text("Listening position").font(.system(size: 9))
                    }.foregroundStyle(SaffireTheme.secondary)
                        .position(x: geometry.size.width / 2, y: geometry.size.height * 0.56)
                    ForEach(connections) { connection in
                        let location = point(connection.position)
                        VStack(spacing: 3) {
                            HStack(spacing: 5) {
                                Image(systemName: "hifispeaker.fill")
                                Text(connection.position.short).fontWeight(.bold)
                            }.font(.system(size: 11)).foregroundStyle(SaffireTheme.accent)
                            Text("Out \(connection.channel + 1)")
                                .font(.system(size: 10, weight: .medium, design: .monospaced))
                        }
                        .frame(width: 68, height: 40)
                        .background(SaffireTheme.background, in: RoundedRectangle(cornerRadius: 6))
                        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(SaffireTheme.border))
                        .position(x: geometry.size.width * location.x, y: geometry.size.height * location.y)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("Output \(connection.channel + 1), \(connection.speaker)")
                    }
                }
            }.frame(height: 190)
        }
    }
}
