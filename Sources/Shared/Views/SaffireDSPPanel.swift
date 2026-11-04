import SwiftUI
import AppKit

struct SaffireDSPPanel:View {
    @ObservedObject var state:SaffireEffectsStore
    let section:String
    var body:some View {
        VStack(alignment:.leading,spacing:8) {
            if let message=state.message {Text(message).font(.caption).foregroundStyle(SaffireTheme.secondary)}
            if section=="Preamps" {SaffireLiveLiquidControls(state:state).disabled(!state.connected)}
            else {
                HStack {
                    Text("DSP program · \(state.session.dspMode)").font(.caption).foregroundStyle(SaffireTheme.secondary)
                    if section=="FX" && !state.ready {Button("Use FX defaults") {state.defaults()}.buttonStyle(.bordered)}
                }
                if section=="VRM" {SaffireVRMControls(state:state).disabled(!state.connected)}
                else {SaffireLiveFXPanelHost(state:state,mode:"FX").frame(height:304).disabled(!state.ready || state.session.dspMode != "FX" || !state.connected)}
            }
        }.onAppear {if section=="FX" || section=="VRM" {state.selectMode(section)}}
    }
}
struct SaffireVRMControls:View {
    @ObservedObject var state:SaffireEffectsStore
    var body:some View {
        VStack(alignment:.leading,spacing:12) {
            HStack {
                Text("Virtual Reference Monitoring").font(.headline)
                Spacer()

            }
            if let library=state.library {
                SaffireChoice(title:"Room / speaker / position",selection:Binding(get:{library.scene(state.session)?.id ?? ""},set:{id in if let scene=library.scenes.first(where:{$0.id==id}) {state.selectScene(scene)}}),options: [("","Select a listening scene")]+library.scenes.map {($0.id,"\($0.room) · \($0.speaker) · \($0.position)")})
                Toggle("VRM bypass",isOn:Binding(get:{state.session.vrmBypass},set:{v in state.update{$0.vrmBypass=v}})).toggleStyle(SaffireLEDStyle())
            } else {Text("VRM is unavailable because its library is missing from this build.").font(.caption)}
        }.padding(18).background(SaffireTheme.raised,in:RoundedRectangle(cornerRadius:12)).onAppear {if state.library==nil {state.loadBundledLibrary()}}
    }
}
