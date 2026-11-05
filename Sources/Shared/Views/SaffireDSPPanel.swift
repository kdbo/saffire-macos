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
                    if section=="FX" && state.session.dspMode != "FX" {Button("Switch to FX") {state.selectMode("FX")}.disabled(!state.connected)}
                    if section=="FX" && !state.ready {Button("Use FX defaults") {state.defaults()}.buttonStyle(.bordered)}
                }
                if section=="VRM" {SaffireVRMControls(state:state).disabled(!state.connected)}
                else if !state.connected {Text("Waiting for the device DSP status…").font(.caption)}
                else if !state.ready {Text("The device's current FX settings could not be verified. Knob values are hidden until they can be read, or you choose Use FX defaults.").font(.caption).foregroundStyle(SaffireTheme.secondary)}
                else {SaffireLiveFXPanelHost(state:state,mode:"FX").frame(height:304).disabled(!state.ready || state.session.dspMode != "FX" || !state.connected)}
            }
        }.onAppear {if section=="VRM" {state.loadBundledLibrary()}}
    }
}
struct SaffireVRMControls:View {
    @ObservedObject var state:SaffireEffectsStore
    var body:some View {
        VStack(alignment:.leading,spacing:12) {
            HStack {
                Text("Virtual Reference Monitoring").font(.headline)
                Spacer()
                Text("Headphone 1").font(.caption).foregroundStyle(SaffireTheme.secondary)
            }
            if let library=state.library {
                let selected=library.scene(state.session)
                let room=selected?.roomUID
                HStack(spacing:16) {
                    VStack(alignment:.leading,spacing:4) {
                    Text("Room").font(.caption).foregroundStyle(SaffireTheme.secondary)
                    SaffireChoice(title:"Room",selection:Binding(
                        get:{room.map {String($0)} ?? ""},
                        set:{if let id=UInt32($0) {state.selectRoom(id)}}),
                        options:library.rooms.map {(String($0.id),$0.name)})
                    }
                    VStack(alignment:.leading,spacing:4) {
                    Text("Speakers").font(.caption).foregroundStyle(SaffireTheme.secondary)
                    SaffireChoice(title:"Speakers",selection:Binding(
                        get:{selected.map {String($0.speakerUID)} ?? ""},
                        set:{if let id=UInt32($0) {state.selectSpeaker(id)}}),
                        options:room.map {library.speakers(room:$0).map {(String($0.id),$0.name)}} ?? [])
                    }
                }
                if let room,let selected {
                    let positions=library.positions(room:room,speaker:selected.speakerUID)
                    GeometryReader { geometry in
                        ZStack {
                            SaffireVRMRoomDrawing(room:selected.room)
                            ForEach(positions) { scene in
                                let point=library.point(scene)
                                let active=scene.id==selected.id
                                Button {state.selectScene(scene)} label: {
                                    Circle().fill(active ? Color.green:Color.gray)
                                        .frame(width:active ? 15:10,height:active ? 15:10)
                                        .padding(8).background(active ? Color.green.opacity(0.16):Color.clear,in:Circle())
                                        .frame(width:34,height:34)
                                }.buttonStyle(.plain)
                                    .position(x:geometry.size.width*CGFloat(point.x),y:geometry.size.height*CGFloat(point.y))
                                    .accessibilityLabel("Listening position \((positions.firstIndex(of:scene) ?? 0)+1)")
                                    .accessibilityValue(active ? "Selected":"")
                                    .help("Listening position \((positions.firstIndex(of:scene) ?? 0)+1)")
                            }
                        }
                    }.frame(height:210).background(SaffireTheme.background,in:RoundedRectangle(cornerRadius:8))
                    HStack {
                        Text("Listening position \((positions.firstIndex(of:selected) ?? 0)+1) of \(positions.count)")
                            .font(.caption).foregroundStyle(SaffireTheme.secondary)
                        Spacer()
                        Button("Reload scene") {state.selectScene(selected)}.controlSize(.small)
                        Toggle("VRM bypass",isOn:Binding(get:{state.session.vrmBypass},set:{v in state.update{$0.vrmBypass=v}})).toggleStyle(SaffireLEDStyle()).disabled(state.session.dspMode != "VRM")
                    }
                } else {
                    Text("The current scene is not listed in this library. Choose a room to select a new scene.").font(.caption).foregroundStyle(SaffireTheme.secondary)
                }
            } else {Text("VRM is unavailable because its library is missing from this build.").font(.caption)}
        }.padding(18).background(SaffireTheme.raised,in:RoundedRectangle(cornerRadius:12))
            .onAppear {if state.library==nil {state.loadBundledLibrary()}}
    }
}

// Illustrative room view, with the same normalized position projection as VRM Box.
private struct SaffireVRMRoomDrawing:View {
    let room:String
    var body:some View {
        Canvas { context,size in
            func rect(_ x:Double,_ y:Double,_ w:Double,_ h:Double,_ color:Color) {
                let r=CGRect(x:CGFloat(x)*size.width,y:CGFloat(y)*size.height,width:CGFloat(w)*size.width,height:CGFloat(h)*size.height)
                context.fill(Path(roundedRect:r,cornerRadius:3),with:.color(color))
            }
            var outline=Path()
            outline.move(to:CGPoint(x:size.width*0.05,y:size.height*0.2))
            outline.addLine(to:CGPoint(x:size.width*0.15,y:size.height*0.06))
            outline.addLine(to:CGPoint(x:size.width*0.85,y:size.height*0.06))
            outline.addLine(to:CGPoint(x:size.width*0.95,y:size.height*0.2))
            outline.addLine(to:CGPoint(x:size.width*0.95,y:size.height*0.95))
            outline.addLine(to:CGPoint(x:size.width*0.05,y:size.height*0.95))
            outline.closeSubpath()
            context.fill(outline,with:.color(Color.green.opacity(0.07)))
            context.stroke(outline,with:.color(Color.gray.opacity(0.5)),lineWidth:1)
            rect(0.15,0.09,0.7,0.1,Color.gray.opacity(0.2))
            let name=room.lowercased()
            if name.contains("living") {
                rect(0.36,0.1,0.28,0.09,Color.black.opacity(0.7))
                rect(0.31,0.68,0.38,0.18,Color.gray.opacity(0.3))
            } else if name.contains("bed") {
                rect(0.73,0.42,0.14,0.42,Color.gray.opacity(0.3))
                rect(0.27,0.26,0.37,0.06,Color.gray.opacity(0.5))
            } else {
                rect(0.25,0.28,0.5,0.07,Color.gray.opacity(0.4))
                rect(0.4,0.2,0.2,0.1,Color.black.opacity(0.7))
            }
            for x in [0.23,0.72] {
                rect(x,0.21,0.05,0.12,Color.black.opacity(0.8))
                let r=CGRect(x:(x+0.01)*size.width,y:0.26*size.height,width:0.03*size.width,height:0.03*size.width)
                context.fill(Path(ellipseIn:r),with:.color(Color.green.opacity(0.35)))
            }
        }.accessibilityHidden(true)
    }
}
