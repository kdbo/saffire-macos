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
    static let faderCap = [Color(red: 0.96, green: 0.98, blue: 1),
                           Color(red: 0.64, green: 0.73, blue: 0.84),
                           Color(red: 0.88, green: 0.93, blue: 0.99)]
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

struct SaffireMixerView: View {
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
        .navigationTitle("Saffire Control Panel")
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
                Text("SAFFIRE").font(.system(size: 11, weight: .bold, design: .rounded)).tracking(3)
                    .foregroundStyle(SaffireTheme.secondary)
                Text("Control Panel").font(.system(size: 27, weight: .semibold, design: .rounded))
            }
            Spacer(minLength: 12)
            if let state = viewModel.snapshot {
                VStack(alignment: .trailing, spacing: 7) {
                    HStack(spacing: 6) {
                        Circle().fill(SaffireTheme.accent).frame(width: 6, height: 6)
                        Text(interfaceName).font(.system(size: 12, weight: .medium))
                    }
                    HStack(spacing: 5) {
                        let source = viewModel.clockSource ?? state.global.clockSourceIndex
                        let sourceName = viewModel.audioSettings.clockSources.first {
                            $0.id == viewModel.audioSettings.clockSource
                        }?.name ?? (source == 12 ? "Internal" : DiceClockSource.name(source))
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
            ZStack {
                if viewModel.isLoading { ProgressView().controlSize(.small) }
            }.frame(width:18,height:18)
            Button { viewModel.refresh() } label: { Image(systemName: "arrow.clockwise") }
                .help("Read the current device settings").disabled(viewModel.isLoading || viewModel.isSaving)
            Button { showSettings.toggle() } label: { Image(systemName: "gearshape") }
                .popover(isPresented: $showSettings) {
                    settings.padding(20).frame(width: 480)
                        .foregroundStyle(Color.white.opacity(0.92))
                        .background(SaffireTheme.surface)
                        .preferredColorScheme(.dark)
                }
                .help("Device information")
            Button { viewModel.saveToDevice() } label: {
                Label(viewModel.isSaving ? "Saving…" : "Save to Hardware", systemImage: "internaldrive")
                    .font(.system(size: 12, weight: .semibold))
            }.buttonStyle(.borderedProminent).foregroundStyle(SaffireTheme.background)
                .disabled(viewModel.isLoading || viewModel.isSaving || viewModel.pendingCount > 0 ||
                          viewModel.snapshot?.caps.storageAvailable != true)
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
                TextField("Mix name", text: Binding(
                    get: { viewModel.layout.mixName(selectedMix) },
                    set: { viewModel.renameMix(selectedMix, name: $0) }))
                    .textFieldStyle(.plain).font(.system(size: 15, weight: .semibold)).frame(width: 145)
                linkButton(linked: viewModel.layout.mix(selectedMix).count == 2,
                           title: "Link or split Mix \(selectedMix / 2 * 2 + 1) and Mix \(selectedMix / 2 * 2 + 2)") {
                    viewModel.toggleStereoMix(selectedMix)
                }
                .disabled(state.device.modelId==8 && selectedMix>=8)
                Text(viewModel.layout.mix(selectedMix).count == 2 ? "STEREO" : "MONO")
                    .font(.system(size: 9, weight: .bold)).tracking(1.4).foregroundStyle(SaffireTheme.secondary)
                Spacer()
                Menu {
                    ForEach(viewModel.layout.mixes.filter { !$0.contains(selectedMix) && !(state.device.modelId==8 && ($0.contains(8) || selectedMix>=8)) }, id: \.first) { outputs in
                        Button(viewModel.layout.mixName(outputs[0])) { viewModel.copyMix(selectedMix, to: outputs[0]) }
                    }
                } label: { Label("Copy mix", systemImage: "doc.on.doc") }
                    .fixedSize().menuStyle(.borderlessButton)
                Button("Clear mix") { viewModel.clearMix(selectedMix) }.foregroundStyle(SaffireTheme.secondary)
            }
            if let configuration = state.panelConfiguration {
                Text("\(state.caps.mixerInputCount) mixer slots · " + configuration.inputSourceSummary)
                    .font(.system(size: 10)).foregroundStyle(SaffireTheme.secondary)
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
                Rectangle().fill(SaffireTheme.border).frame(width: 1)
                masterStrip
            }.frame(height: 390)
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
            }),stereo:inputs.count==2)
                .disabled(viewModel.layout.mix(selectedMix).count==1)
            HStack(spacing: 7) {
                SaffireFader(value: Binding(get: { values.db }, set: {
                    viewModel.setStrip(mix: selectedMix, inputs: inputs, db: $0, pan: values.pan)
                }), range: -60...12)
                HStack(spacing: 2) {
                    ForEach(inputs, id: \.self) { input in
                        SaffireMeter(state: viewModel.meterState, source: .input(input))
                    }
                }.frame(width: inputs.count == 2 ? 15 : 9)
            }.frame(height: 184)
            Text(values.db <= -60 ? "−∞" : String(format: "%+.1f", values.db))
                .font(.system(size: 11, weight: .semibold, design: .monospaced)).monospacedDigit()
                .foregroundStyle(SaffireTheme.accent)
                .onTapGesture(count: 2) { viewModel.setStrip(mix: selectedMix, inputs: inputs, db: 0, pan: values.pan) }
                .help("Double-click for unity gain")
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
            TextField("Channel", text: Binding(
                get: { viewModel.inputName(inputs, state: state) },
                set: { viewModel.renameInput(inputs[0], name: $0) }))
                .font(.system(size: 10, weight: .medium)).textFieldStyle(.plain).multilineTextAlignment(.center)
                .help("Channel name")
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
                }), range: -60...0)
                HStack(spacing: 3) {
                    ForEach(viewModel.layout.mix(selectedMix), id: \.self) { output in
                        SaffireMeter(state: viewModel.meterState, source: .mix(output))
                    }
                }.frame(width: 19)
            }.frame(height: 188)
            let db = viewModel.masterLevels[selectedMix] ?? 0
            Text(db <= -60 ? "−∞ dB" : String(format: "%.1f dB", db))
                .font(.system(size: 11, weight: .semibold, design: .monospaced)).foregroundStyle(SaffireTheme.accent)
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
                    ForEach(configuration.routingRows, id: \.name) { row in
                        routeRow(row.name, destinations: row.destinations, state: state)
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
    private func routeRow(_ title: String, destinations: [UInt8], state: SaffireMixerSnapshot) -> some View {
        GridRow {
            Text(title).font(.system(size: 11, weight: .medium)).lineLimit(1)
                .frame(maxWidth: 132, alignment: .leading).help(title)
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
                Text(title).font(.system(size: 10, weight: .semibold)).lineLimit(1)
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
            Divider()
            Button("Open Audio MIDI Setup") {
                NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Utilities/Audio MIDI Setup.app"))
            }
            Text("Stereo links and channel names are remembered on this Mac. Save to Hardware stores the device’s audio settings.")
                .font(.caption).foregroundStyle(.secondary)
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
            Circle().fill(viewModel.pendingCount > 0 ? Color.orange : SaffireTheme.accent).frame(width: 5, height: 5)
            Text(viewModel.pendingCount > 0 ? "Applying \(viewModel.pendingCount) changes…" : "Live controls · Save to Hardware to keep device settings")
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
        SaffirePairingGate(viewModel:viewModel) {
            Button(action: action) {
                Image(systemName: linked ? "link" : "link.badge.plus")
                    .font(.system(size: 10, weight: .semibold)).frame(minWidth: 20, minHeight: 21)
                    .foregroundStyle(linked ? SaffireTheme.accent : SaffireTheme.secondary)
                    .background(linked ? SaffireTheme.accent.opacity(0.12) : SaffireTheme.background,
                                in: RoundedRectangle(cornerRadius: 4))
            }.buttonStyle(.plain).help(title).accessibilityLabel(title).accessibilityValue(linked ? "Stereo" : "Mono")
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

// Native tracking keeps slider drags responsive and handles double-clicks
// without the first click consuming the reset gesture.
private final class SaffireBalanceSliderCell:NSSliderCell {
    override func drawBar(inside rect:NSRect,flipped:Bool) {
        let midY=controlView?.bounds.midY ?? rect.midY
        let track=NSRect(x:rect.minX,y:midY-1.5,width:rect.width,height:3)
        NSColor(calibratedRed:0.40,green:0.48,blue:0.59,alpha:isEnabled ? 1:0.45).setFill()
        NSBezierPath(roundedRect:track,xRadius:1.5,yRadius:1.5).fill()
    }
    override func drawKnob(_ rect:NSRect) {
        let midY=controlView?.bounds.midY ?? rect.midY
        let cap=NSRect(x:rect.midX-7,y:midY-5,width:14,height:10)
        NSColor(calibratedRed:0.66,green:0.73,blue:0.82,alpha:isEnabled ? 1:0.45).setFill()
        let path=NSBezierPath(roundedRect:cap,xRadius:2,yRadius:2)
        path.fill()
        NSColor(calibratedRed:0.08,green:0.14,blue:0.24,alpha:1).setStroke()
        path.lineWidth=0.5;path.stroke()
    }
}
private final class SaffireBalanceSlider:NSSlider {
    override func draw(_ dirtyRect:NSRect) {
        // Draw outside the native cell's bar clipping area; the cap covers
        // the middle while both ends remain visible for alignment.
        let marker=NSBezierPath()
        marker.move(to:NSPoint(x:bounds.midX,y:bounds.midY-8))
        marker.line(to:NSPoint(x:bounds.midX,y:bounds.midY+8))
        marker.lineWidth=1
        NSColor(calibratedRed:0.12,green:0.25,blue:0.42,alpha:1).setStroke()
        marker.stroke()
        super.draw(dirtyRect)
    }
    override func mouseDown(with event:NSEvent) {
        if event.clickCount==2,isEnabled {
            doubleValue=0
            sendAction(action,to:target)
            return
        }
        super.mouseDown(with:event)
    }
}
private struct SaffireBalanceSliderView:NSViewRepresentable {
    @Binding var value:Double
    @Environment(\.isEnabled) private var enabled
    func makeCoordinator()->Coordinator {Coordinator(self)}
    func makeNSView(context:Context)->SaffireBalanceSlider {
        let slider=SaffireBalanceSlider(value:value,minValue:-1,maxValue:1,target:context.coordinator,action:#selector(Coordinator.changed(_:)))
        slider.cell=SaffireBalanceSliderCell()
        slider.minValue = -1;slider.maxValue=1;slider.doubleValue=value
        slider.target=context.coordinator;slider.action=#selector(Coordinator.changed(_:))
        slider.controlSize = .mini;slider.isContinuous=true
        slider.setAccessibilityLabel("Balance")
        return slider
    }
    func updateNSView(_ slider:SaffireBalanceSlider,context:Context) {
        context.coordinator.owner=self
        slider.doubleValue=value;slider.isEnabled=enabled
    }
    final class Coordinator:NSObject {
        var owner:SaffireBalanceSliderView
        init(_ owner:SaffireBalanceSliderView) {self.owner=owner}
        @objc func changed(_ sender:NSSlider) {owner.value=sender.doubleValue}
    }
}
private struct SaffireBalanceControl:View {
    @Binding var value:Double
    let stereo:Bool
    @State private var hovering=false
    private var centered:Bool {abs(value)<0.01}
    private var readout:String {
        if centered {return stereo ? "L 100% · R 100%":"C"}
        return String(format:"%@ %.0f%%",value<0 ? "L":"R",abs(value)*100)
    }
    var body:some View {
        VStack(spacing:2) {
            SaffireBalanceSliderView(value:$value).frame(height:16)
            HStack {
                Text("L");Spacer()
                Text("C").fontWeight(.bold)
                Spacer();Text("R")
            }.font(.system(size:8,design:.monospaced)).foregroundStyle(SaffireTheme.secondary)
        }
        .overlay(alignment:.top) {
            if hovering {
                Text(readout).font(.system(size:9,weight:.medium,design:.monospaced))
                    .padding(.horizontal,6).padding(.vertical,3)
                    .background(SaffireTheme.background,in:RoundedRectangle(cornerRadius:4))
                    .overlay(RoundedRectangle(cornerRadius:4).strokeBorder(SaffireTheme.border))
                    .fixedSize().offset(y:-23).allowsHitTesting(false)
            }
        }
        .onHover {hovering=$0}
        .help((stereo ? "Stereo balance: ":"Pan: ")+readout+". Double-click to reset.")
        .accessibilityElement(children:.contain)
        .accessibilityLabel(stereo ? "Stereo balance":"Pan")
        .accessibilityValue(readout)
        .accessibilityAction(named:Text(stereo ? "Reset left/right separation":"Reset to centre")) {value=0}
    }
}

private struct SaffireFader: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    @State private var dragAnchor: Double?
    var body: some View {
        GeometryReader { geometry in
            let height = max(1, geometry.size.height - 28)
            let fraction = max(0, min(1, (value - range.lowerBound) / (range.upperBound - range.lowerBound)))
            ZStack(alignment: .top) {
                RoundedRectangle(cornerRadius: 3).fill(SaffireTheme.background).frame(width: 6)
                    .padding(.vertical, 14)
                ForEach([-60, -30, -12, -6, 0, 6, 12].filter { range.contains(Double($0)) }, id: \.self) { db in
                    let y = (1 - (Double(db) - range.lowerBound) / (range.upperBound - range.lowerBound)) * height + 14
                    HStack(spacing: 4) {
                        Text(db == -60 ? "∞" : "\(db)").font(.system(size: 7, design: .monospaced))
                            .foregroundStyle(SaffireTheme.secondary).frame(width: 16, alignment: .trailing)
                        Rectangle().fill(Color.white.opacity(db == 0 ? 0.5 : 0.12)).frame(width: 14, height: 1)
                    }.frame(maxWidth: .infinity, alignment: .leading).position(x: geometry.size.width / 2, y: y)
                }
                RoundedRectangle(cornerRadius: 4)
                    .fill(LinearGradient(colors: SaffireTheme.faderCap, startPoint: .top, endPoint: .bottom))
                    .frame(width: 20, height: 28)
                    .overlay { Rectangle().fill(SaffireTheme.background).frame(height: 2).padding(.horizontal, 2) }
                    .shadow(color: .black.opacity(0.4), radius: 3, y: 2)
                    .offset(y: (1 - fraction) * height)
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                    let span = range.upperBound - range.lowerBound
                    if dragAnchor == nil {
                        let capCenter = (1 - fraction) * height + 14
                        let trackFraction = max(0, min(1, 1 - (drag.startLocation.y - 14) / height))
                        // Grabbing the cap keeps the exact gain under the cursor;
                        // clicking the track still moves directly to that point.
                        dragAnchor = abs(drag.startLocation.y - capCenter) <= 14
                            ? value : range.lowerBound + trackFraction * span
                    }
                    let next = (dragAnchor ?? value) - drag.translation.height / height * span
                    value = min(range.upperBound, max(range.lowerBound, next))
                }.onEnded { _ in dragAnchor = nil })
        }
        .accessibilityElement().accessibilityLabel("Level")
        .accessibilityValue(value <= -60 ? "Muted" : String(format: "%.1f decibels", value))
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
        let scale = diameter / 124
        ZStack {
            Circle().trim(from: 0.125, to: 0.875).stroke(SaffireTheme.background, style: StrokeStyle(lineWidth: 5 * scale, lineCap: .round))
                .rotationEffect(.degrees(90))
            Circle().trim(from: 0.125, to: 0.125 + max(0, min(127, value)) / 127 * 0.75)
                .stroke(SaffireTheme.accent, style: StrokeStyle(lineWidth: 4 * scale, lineCap: .round)).rotationEffect(.degrees(90))
            Circle().fill(LinearGradient(colors: [SaffireTheme.raised, SaffireTheme.background], startPoint: .topLeading, endPoint: .bottomTrailing))
                .padding(10 * scale).overlay { Circle().stroke(SaffireTheme.border).padding(10 * scale) }
            Capsule().fill(Color.white).frame(width: 3 * scale, height: 14 * scale).offset(y: -35 * scale)
                .rotationEffect(.degrees(-135 + value / 127 * 270))
            Text("\(Int(value / 127 * 100))%").font(.system(size: max(9, 19 * scale), weight: .medium, design: .rounded)).monospacedDigit()
        }.frame(width: diameter, height: diameter).contentShape(Circle())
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

// Busy-state changes still protect stereo pairing while writes are in flight,
// without invalidating every other control in a cached channel strip.
private struct SaffirePairingGate<Content:View>:View {
    let viewModel:SaffireMixerViewModel
    let content:Content
    @State private var busy:Bool
    init(viewModel:SaffireMixerViewModel,@ViewBuilder content:()->Content) {
        self.viewModel=viewModel;self.content=content()
        _busy=State(initialValue:viewModel.isLoading || viewModel.pendingCount>0)
    }
    var body:some View {
        content.disabled(busy)
            .onReceive(viewModel.$isLoading.combineLatest(viewModel.$pendingCount)
                .map{ $0 || $1>0 }.removeDuplicates()) {next in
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
