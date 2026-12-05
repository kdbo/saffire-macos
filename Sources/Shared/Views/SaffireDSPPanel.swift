import SwiftUI
import AppKit

struct SaffireDSPPanel:View {
    @ObservedObject var state:SaffireEffectsStore
    let section:String
    var headphone2:Binding<Bool>?=nil
    var body:some View {
        VStack(alignment:.leading,spacing:8) {
            if let message=state.message {Text(message).font(.caption).foregroundStyle(SaffireTheme.secondary)}
            if section=="Preamps" {SaffireLiveLiquidControls(state:state).disabled(!state.connected)}
            else {
                HStack {
                    Text("DSP program · \(state.session.dspMode)").font(.caption).foregroundStyle(SaffireTheme.secondary)
                    if section=="FX" && state.session.dspMode != "FX" {Button("Switch to FX") {state.selectMode("FX")}.disabled(!state.connected)}
                    if section=="VRM" && state.session.dspMode != "VRM" {Button("Switch to VRM") {state.selectMode("VRM")}.disabled(!state.connected)}
                    if section=="FX" && state.ready && !state.connected && state.session.dspMode=="FX" {Button("Start FX") {state.activateFX()}.buttonStyle(.bordered)}
                    if section=="FX" && !state.ready {Button("Read FX again") {state.readFromHardware()}.buttonStyle(.bordered)}
                }
                if section=="VRM" {SaffireVRMControls(state:state,headphone2:headphone2).disabled(!state.connected)}
                else if !state.ready {Text("Waiting for verified hardware settings. No replacement settings are loaded.").font(.caption).foregroundStyle(SaffireTheme.secondary)}
                else if !state.connected {Text("The DSP program is not running. Start FX to use the current settings.").font(.caption)}
                else {SaffireLiveFXPanelHost(state:state,mode:"FX").frame(height:334).disabled(!state.ready || state.session.dspMode != "FX" || !state.connected)}
            }
        }.onAppear {if section=="VRM" {state.loadBundledLibrary()}}
        .sheet(isPresented:Binding(get:{state.switchingMode != nil},set:{_ in})) {
            VStack(alignment:.leading,spacing:16) {
                Text("Switching to \(state.switchingMode ?? "DSP")").font(.headline)
                ProgressView().progressViewStyle(.linear).frame(width:280)
                Text("Waiting for the hardware to finish switching. Meters will resume when it is ready.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            }.padding(24).frame(width:328).interactiveDismissDisabled()
        }
    }
}
struct SaffireVRMControls:View {
    @ObservedObject var state:SaffireEffectsStore
    var headphone2:Binding<Bool>?=nil
    var body:some View {
        VStack(alignment:.leading,spacing:12) {
            HStack {
                Text("Virtual Reference Monitoring").font(.headline)
                Spacer()
                Text(headphone2?.wrappedValue==true ? "Headphones 1 + 2":"Headphone 1").font(.caption).foregroundStyle(SaffireTheme.secondary)
            }
            if let library=state.library {
                let selected=library.scene(state.session)
                let room=selected?.roomUID
                HStack(alignment:.top,spacing:20) {
                    VStack(alignment:.leading,spacing:16) {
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
                        if let selected {
                            let positions=library.positions(room:selected.roomUID,speaker:selected.speakerUID)
                            Text("Listening position \((positions.firstIndex(of:selected) ?? 0)+1) of \(positions.count)")
                                .font(.caption).foregroundStyle(SaffireTheme.secondary)
                            Button("Reload scene") {state.selectScene(selected)}.controlSize(.small)
                        }
                        Toggle("VRM bypass",isOn:Binding(get:{state.session.vrmBypass},set:{v in state.update{$0.vrmBypass=v}}))
                            .toggleStyle(SaffireLEDStyle()).disabled(state.session.dspMode != "VRM")
                        Toggle("VRM on headphone 2",isOn:headphone2 ?? .constant(false))
                            .toggleStyle(SaffireLEDStyle()).disabled(headphone2==nil)
                            .help("Also send the VRM-processed headphone 1 mix to headphone 2 and Line 5/6")
                    }.frame(width:200,alignment:.topLeading)
                    if let selected {
                        let positions=library.positions(room:selected.roomUID,speaker:selected.speakerUID)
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
                        }.aspectRatio(440.0/340.0,contentMode:.fit).frame(maxWidth:440)
                            .background(SaffireTheme.background,in:RoundedRectangle(cornerRadius:8))
                    } else {
                        Text("The current scene is not listed in this library. Choose a room to select a new scene.")
                            .font(.caption).foregroundStyle(SaffireTheme.secondary)
                            .frame(maxWidth:440,minHeight:180)
                    }
                    Spacer(minLength:0)
                }
            } else {Text("VRM is unavailable because its library is missing from this build.").font(.caption)}
        }.padding(18).background(SaffireTheme.raised,in:RoundedRectangle(cornerRadius:12))
            .onAppear {if state.library==nil {state.loadBundledLibrary()}}
    }
}

// Native vector versions of the VRM Box room artwork, in its 440 × 340
// coordinate space. Artwork and listening positions share the same aspect ratio.
private struct SaffireVRMRoomDrawing:View {
    let room:String
    var body:some View {
        Canvas { context,size in
            let scale=min(size.width/440,size.height/340)
            var drawing=context
            drawing.translateBy(x:(size.width-440*scale)/2,y:(size.height-340*scale)/2)
            drawing.scaleBy(x:scale,y:scale)
            func color(_ hex:String)->Color {
                let value=UInt32(hex,radix:16) ?? 0
                return Color(red:Double((value>>16)&255)/255,green:Double((value>>8)&255)/255,blue:Double(value&255)/255)
            }
            func paint(_ path:Path,_ fill:GraphicsContext.Shading?,_ stroke:Color?,_ width:Double,_ opacity:Double) {
                var layer=drawing;layer.opacity=opacity
                if let fill {layer.fill(path,with:fill)}
                if let stroke {layer.stroke(path,with:.color(stroke),lineWidth:width)}
            }
            func shape(_ groups:[[(Double,Double)]],closed:Bool=false,fill:GraphicsContext.Shading?=nil,stroke:Color?=nil,width:Double=1,opacity:Double=1) {
                var path=Path()
                for points in groups {
                    guard let first=points.first else {continue}
                    path.move(to:CGPoint(x:first.0,y:first.1))
                    for point in points.dropFirst() {path.addLine(to:CGPoint(x:point.0,y:point.1))}
                    if closed {path.closeSubpath()}
                }
                paint(path,fill,stroke,width,opacity)
            }
            func rectangle(_ x:Double,_ y:Double,_ w:Double,_ h:Double,_ radius:Double=0,fill:GraphicsContext.Shading?=nil,stroke:Color?=nil,opacity:Double=1) {
                paint(Path(roundedRect:CGRect(x:x,y:y,width:w,height:h),cornerRadius:radius),fill,stroke,1,opacity)
            }
            func circle(_ x:Double,_ y:Double,_ r:Double,fill:GraphicsContext.Shading?=nil,stroke:Color?=nil) {
                paint(Path(ellipseIn:CGRect(x:x-r,y:y-r,width:r*2,height:r*2)),fill,stroke,1,1)
            }
            shape([[(20,72),(68,20),(372,20),(420,72),(420,320),(20,320)]],closed:true,fill:.linearGradient(Gradient(colors:[color("2a342d"),color("1a241e")]),startPoint:CGPoint(x:220,y:20),endPoint:CGPoint(x:220,y:320)),stroke:color("53634f"),width:1.5)
            shape([[(20,72),(68,20),(372,20),(420,72),(20,72)]],closed:true,fill:.linearGradient(Gradient(colors:[color("364238"),color("29342d")]),startPoint:CGPoint(x:220,y:20),endPoint:CGPoint(x:220,y:72)))
            shape([[(20,72),(420,72)],[(68,20),(68,72)],[(372,20),(372,72)]],stroke:color("5a6a55"))
            shape([[(55,320),(92,72)],[(125,320),(151,72)],[(220,320),(220,72)],[(315,320),(289,72)],[(385,320),(348,72)],[(20,132),(420,132)],[(20,212),(420,212)],[(20,294),(420,294)]],stroke:color("526047"),opacity:0.14)
            let name=room.lowercased()
            if name.contains("living") {
                rectangle(159,29,122,31,2,fill:.color(color("151f1b")),stroke:color("78896c"))
                rectangle(166,34,108,20,0,fill:.color(color("344a40")))
                shape([[(205,60),(235,60),(241,67),(199,67)]],closed:true,fill:.color(color("5b6b51")))
                rectangle(128,83,184,25,3,fill:.color(color("4d5945")),stroke:color("82916e"))
                shape([[(188,85),(188,105)],[(250,85),(250,105)]],fill:.color(color("black")),stroke:color("27372b"))
                shape([[(83,146),(357,146),(379,293),(61,293)]],closed:true,fill:.color(color("344333")),stroke:color("5e7353"),opacity:0.65)
                shape([[(101,159),(339,159),(355,278),(85,278)]],closed:true,stroke:color("8c9a72"),opacity:0.35)
                rectangle(138,221,164,72,13,fill:.color(color("596951")),stroke:color("91a07b"))
                rectangle(142,224,156,22,9,fill:.color(color("65765d")),stroke:color("91a07b"))
                shape([[(192,248),(192,283)],[(248,248),(248,283)]],fill:.color(color("black")),stroke:color("3a4c3b"))
                rectangle(130,240,20,49,6,fill:.color(color("65765d")),stroke:color("91a07b"))
                rectangle(290,240,20,49,6,fill:.color(color("65765d")),stroke:color("91a07b"))
                shape([[(41,115),(41,188)],[(28,189),(53,189)]],fill:.color(color("black")),stroke:color("87967b"),width:3)
                shape([[(29,108),(53,108),(59,132),(23,132)]],closed:true,fill:.color(color("8c9977")),stroke:color("b1ba94"))
                rectangle(100,74,24,38,3,fill:.color(color("161e18")),stroke:color("81926c"))
                circle(112,99,7,fill:.color(color("2d3828")),stroke:color("758563"))
                circle(112,83,3,fill:.color(color("81926c")))
                rectangle(316,74,24,38,3,fill:.color(color("161e18")),stroke:color("81926c"))
                circle(328,99,7,fill:.color(color("2d3828")),stroke:color("758563"))
                circle(328,83,3,fill:.color(color("81926c")))
            } else if name.contains("bed") {
                rectangle(90,27,72,31,0,fill:.color(color("3a5149")),stroke:color("8a9a80"))
                shape([[(126,27),(126,58)],[(90,43),(162,43)]],fill:.color(color("black")),stroke:color("8a9a80"))
                rectangle(266,29,57,27,2,fill:.color(color("666c53")),stroke:color("9ba080"))
                shape([[(276,49),(289,36),(299,44),(314,35)]],stroke:color("acb48b"))
                shape([[(99,107),(262,107),(272,130),(89,130)]],closed:true,fill:.color(color("686f52")),stroke:color("a0a382"))
                rectangle(151,78,67,37,3,fill:.color(color("1c2821")),stroke:color("93a17c"))
                rectangle(156,83,57,24,0,fill:.color(color("425d4d")))
                shape([[(177,115),(177,121)],[(164,123),(205,123)]],fill:.color(color("black")),stroke:color("1c2821"),width:3)
                rectangle(143,125,80,5,2,fill:.color(color("3f503b")))
                rectangle(313,139,72,145,8,fill:.color(color("52624d")),stroke:color("94a17d"))
                rectangle(317,142,64,34,5,fill:.color(color("a2aa8b")))
                rectangle(319,148,56,21,5,fill:.color(color("b3b99c")))
                shape([[(314,185),(385,185),(385,278),(314,278)]],closed:true,fill:.color(color("788369")))
                shape([[(320,208),(379,208)],[(320,221),(379,221)],[(320,234),(379,234)],[(320,247),(379,247)]],fill:.color(color("black")),stroke:color("adb397"),opacity:0.35)
                rectangle(39,226,53,62,3,fill:.color(color("485740")),stroke:color("869672"))
                shape([[(43,247),(88,247)],[(43,268),(88,268)]],fill:.color(color("black")),stroke:color("83936c"))
                circle(67,236,2,fill:.color(color("b7c694")))
                circle(67,258,2,fill:.color(color("b7c694")))
                shape([[(119,165),(287,165),(291,294),(115,294)]],closed:true,fill:.color(color("31412f")),opacity:0.6)
                rectangle(113,74,24,38,3,fill:.color(color("161e18")),stroke:color("81926c"))
                circle(125,99,7,fill:.color(color("2d3828")),stroke:color("758563"))
                circle(125,83,3,fill:.color(color("81926c")))
                rectangle(236,74,24,38,3,fill:.color(color("161e18")),stroke:color("81926c"))
                circle(248,99,7,fill:.color(color("2d3828")),stroke:color("758563"))
                circle(248,83,3,fill:.color(color("81926c")))
            } else {
                rectangle(82,31,58,27,2,fill:.color(color("19251e")),stroke:color("5e7056"))
                rectangle(191,28,58,30,2,fill:.color(color("19251e")),stroke:color("5e7056"))
                rectangle(300,31,58,27,2,fill:.color(color("19251e")),stroke:color("5e7056"))
                shape([[(90,35),(105,54)],[(105,35),(120,54)],[(120,35),(135,54)],[(198,32),(214,54)],[(214,32),(230,54)],[(230,32),(244,50)],[(307,35),(322,54)],[(322,35),(337,54)],[(337,35),(352,54)]],fill:.color(color("black")),stroke:color("829575"),opacity:0.35)
                shape([[(105,105),(335,105),(350,132),(90,132)]],closed:true,fill:.color(color("58634d")),stroke:color("8b9674"))
                rectangle(169,78,102,39,3,fill:.color(color("17231d")),stroke:color("8b9674"))
                rectangle(174,83,92,26,0,fill:.color(color("314a3b")))
                shape([[(182,100),(194,100),(200,89),(209,106),(218,94),(229,100),(258,100)]],stroke:color("9dbb7a"),opacity:0.7)
                shape([[(137,119),(303,119)],[(143,123),(297,123)]],fill:.color(color("black")),stroke:color("263a2b"),width:3)
                rectangle(37,112,20,83,3,fill:.color(color("233026")),stroke:color("52684e"))
                shape([[(42,120),(42,186)],[(48,120),(48,186)],[(53,120),(53,186)]],fill:.color(color("black")),stroke:color("839274"),opacity:0.25)
                rectangle(97,74,24,38,3,fill:.color(color("161e18")),stroke:color("81926c"))
                circle(109,99,7,fill:.color(color("2d3828")),stroke:color("758563"))
                circle(109,83,3,fill:.color(color("81926c")))
                rectangle(319,74,24,38,3,fill:.color(color("161e18")),stroke:color("81926c"))
                circle(331,99,7,fill:.color(color("2d3828")),stroke:color("758563"))
                circle(331,83,3,fill:.color(color("81926c")))
            }
        }.accessibilityHidden(true)
    }
}
