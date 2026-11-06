// SPDX-License-Identifier: Apache-2.0
import SwiftUI
import AppKit
private let fxCyan=Color(red:0.322,green:0.867,blue:1)
private let fxPanel=Color(red:0.055,green:0.141,blue:0.282)
struct SaffireLiveFXKnob:View {
    let title:String
    @Binding var value:Double
    let range:ClosedRange<Double>
    var unit=""
    var logarithmic=false
    var compressorRatio=false
    var integerDisplay=false
    var reset:Double=0
    var compact=false
    @State private var dragStart:Double?
    private var normalized:Double {
        let v=max(range.lowerBound,min(range.upperBound,value))
        if compressorRatio {return SaffireFXControlScale.ratioPosition(v)}
        if logarithmic { return log(v/range.lowerBound)/log(range.upperBound/range.lowerBound) }
        return (v-range.lowerBound)/(range.upperBound-range.lowerBound)
    }
    private func assign(_ n:Double) {
        let clamped=max(0,min(1,n))
        if compressorRatio {value=SaffireFXControlScale.ratio(position:clamped)}
        else {value=logarithmic ? range.lowerBound*pow(range.upperBound/range.lowerBound,clamped) : range.lowerBound+clamped*(range.upperBound-range.lowerBound)}
    }
    private func resetToDefault() {
        dragStart=nil
        value=max(range.lowerBound,min(range.upperBound,reset))
    }
    var body:some View {
        VStack(alignment:compact ? .leading : .center,spacing:compact ? 4 : 6) {
            Text(title).font(.system(size:compact ? 9 : 12)).foregroundStyle(SaffireTheme.secondary)
                .frame(width:compact ? 76 : nil,alignment:compact ? .leading : .center).lineLimit(1).minimumScaleFactor(0.85)
            if compact {
                HStack(spacing:0) {
                    dial
                    readout.frame(width:36,alignment:.leading)
                }.frame(width:76,alignment:.leading)
            } else {
                dial
                readout
            }
        }.frame(width:compact ? 76 : nil,height:compact ? 54 : nil,alignment:.topLeading)
         .frame(minWidth:compact ? nil : 75,maxWidth:compact ? nil : .infinity)
         .padding(.vertical,compact ? 2 : 0)
         .help("Drag up/down; double-click to reset")
    }

    private var dial:some View {
        Canvas { context,size in
            let center=CGPoint(x:size.width/2,y:size.height/2)
            let radius=size.width/2
            func point(_ angle:Double,_ distance:CGFloat)->CGPoint {
                let radians=angle * .pi/180
                return CGPoint(x:center.x+CGFloat(sin(radians))*distance,y:center.y-CGFloat(cos(radians))*distance)
            }
            for tick in 0..<11 {
                let angle = -135+Double(tick)*27
                var line=Path();line.move(to:point(angle,radius-1));line.addLine(to:point(angle,radius-(compact ? 3 : 4)))
                context.stroke(line,with:.color(SaffireTheme.secondary.opacity(tick.isMultiple(of:5) ? 0.95 : 0.6)),style:StrokeStyle(lineWidth:1,lineCap:.round))
            }
            let rect=CGRect(origin:.zero,size:size)
            let rim=rect.insetBy(dx:compact ? 3 : 7,dy:compact ? 3 : 7)
            context.fill(Path(ellipseIn:rim),with:.linearGradient(Gradient(colors:compact ? [Color(red:0.82,green:0.87,blue:0.92),Color(red:0.34,green:0.42,blue:0.53)] : [Color(red:0.35,green:0.42,blue:0.51),Color(red:0.08,green:0.12,blue:0.18)]),startPoint:rim.origin,endPoint:CGPoint(x:rim.maxX,y:rim.maxY)))
            let cap=rect.insetBy(dx:compact ? 4 : 9,dy:compact ? 4 : 9)
            context.fill(Path(ellipseIn:cap),with:.linearGradient(Gradient(colors:compact ? [Color(red:0.72,green:0.78,blue:0.85),Color(red:0.38,green:0.47,blue:0.58)] : [Color(red:0.19,green:0.24,blue:0.31),Color(red:0.075,green:0.11,blue:0.17)]),startPoint:cap.origin,endPoint:CGPoint(x:cap.minX,y:cap.maxY)))
            context.stroke(Path(ellipseIn:cap),with:.color(.white.opacity(compact ? 0.4 : 0.07)),lineWidth:0.5)
            let angle = -135+normalized*270
            var pointer=Path();pointer.move(to:point(angle,compact ? 4 : 6));pointer.addLine(to:point(angle,compact ? 14 : 17))
            context.stroke(pointer,with:.color(compact ? Color(red:0.025,green:0.06,blue:0.12):fxCyan),style:StrokeStyle(lineWidth:compact ? 2.2 : 2.5,lineCap:.round))
        }.frame(width:compact ? 40 : 54,height:compact ? 40 : 54).contentShape(Circle())
                .gesture(DragGesture(minimumDistance:3).onChanged { point in
                    if dragStart==nil {dragStart=normalized}
                    assign((dragStart ?? normalized)-point.translation.height/150)
                }.onEnded{_ in dragStart=nil})
                .simultaneousGesture(TapGesture(count:2).onEnded {resetToDefault()})
                .accessibilityAction(named:Text("Reset to default")) {resetToDefault()}
                .accessibilityElement().accessibilityLabel(title)
                .accessibilityValue(valueText)
                .accessibilityAdjustableAction { direction in assign(normalized+(direction == .increment ? 0.01 : -0.01)) }
    }
    private var valueText:String {
        if compressorRatio {return value>=99.999 ? "∞:1":String(format:"%.1f:1",value)}
        if integerDisplay {return String(format:"%.0f %@",value,unit)}
        if unit=="Hz",value>=1000 {return String(format:"%.2f kHz",value/1000)}
        return String(format:unit=="Hz" ? "%.0f %@":"%.1f %@",value,unit)
    }
    private var readout:some View {
        Text(valueText).font(.system(size:compact ? 9 : 10,design:.monospaced)).foregroundStyle(fxCyan).lineLimit(1).minimumScaleFactor(0.8)
    }

}
// Subscribe at the value boundary. A frequency drag must not invalidate every
// toggle, filter picker and other channel in the FX pane.
private struct SaffireLiveFXBound<Value:Equatable,Content:View>:View {
    let state:SaffireEffectsStore
    let read:()->Value
    let write:(Value)->Void
    let content:(Binding<Value>)->Content
    @State private var value:Value
    init(state:SaffireEffectsStore,read:@escaping()->Value,write:@escaping(Value)->Void,
         @ViewBuilder content:@escaping(Binding<Value>)->Content) {
        self.state=state;self.read=read;self.write=write;self.content=content
        _value=State(initialValue:read())
    }
    var body:some View {
        content(Binding(get:{value},set:{value=$0;write($0)}))
            .onReceive(state.$revision) { _ in
                let next=read();if value != next {value=next}
            }
    }
}

struct SaffireLiveFXControls:View {
    let state:SaffireEffectsStore
    var mode="FX"
    var body:some View {
        VStack(alignment:.leading,spacing:8) {
            if mode=="FX" {
                SaffireLiveFXBound(state:state,read:{state.session.dspLink},write:{v in state.update{$0.dspLink=v;if v{$0.dsp[1]=$0.dsp[0]}}}) {
                    Toggle("Stereo link",isOn:$0).font(.caption)
                }
                HStack(alignment:.top,spacing:12) {
                    channel(0)
                    SaffireLiveFXBound(state:state,read:{state.session.dspLink},write:{_ in}) {
                        channel(1).disabled($0.wrappedValue)
                    }
                }
            } else {
                SaffireLiveFXBound(state:state,read:{state.session.vrmBypass},write:{v in state.update{$0.vrmBypass=v}}) {
                    Toggle("VRM bypass",isOn:$0)
                }
                SaffireVRMControls(state:state)
            }
        }.toggleStyle(SaffireLEDStyle()).padding(10)
         .background(fxPanel.opacity(0.55),in:RoundedRectangle(cornerRadius:12))
         .foregroundStyle(Color.white.opacity(0.92)).tint(fxCyan).preferredColorScheme(.dark)
    }
    private func toggle(_ title:String,_ channel:Int,_ path:WritableKeyPath<SaffireChannelEffects,Bool>)->some View {
        SaffireLiveFXBound(state:state,read:{state.session.dsp[channel][keyPath:path]},write:{v in state.dsp(channel){$0[keyPath:path]=v}}) {
            Toggle(title,isOn:$0).font(.caption)
        }
    }
    private func knob(_ title:String,_ channel:Int,_ path:WritableKeyPath<SaffireChannelEffects,Double>,
                      _ range:ClosedRange<Double>,unit:String="",log:Bool=false,ratio:Bool=false,reset:Double=0)->some View {
        SaffireLiveFXBound(state:state,read:{state.session.dsp[channel][keyPath:path]},write:{v in state.dsp(channel){$0[keyPath:path]=v}}) {
            SaffireLiveFXKnob(title:title,value:$0,range:range,unit:unit,logarithmic:log,compressorRatio:ratio,reset:reset,compact:true)
        }
    }
    private func bandKnob(_ title:String,_ channel:Int,_ path:WritableKeyPath<SaffireChannelEffects,[Double]>,_ band:Int,
                          _ range:ClosedRange<Double>,unit:String="",log:Bool=false,reset:Double=0)->some View {
        SaffireLiveFXBound(state:state,read:{state.session.dsp[channel][keyPath:path][band]},write:{v in state.dsp(channel){$0[keyPath:path][band]=v}}) {
            SaffireLiveFXKnob(title:title,value:$0,range:range,unit:unit,logarithmic:log,reset:reset,compact:true)
        }
    }
    private func channel(_ index:Int)->some View {
        VStack(alignment:.leading,spacing:8) {
            HStack {
                Text("INPUT \(index+1)").font(.caption.bold()).foregroundStyle(fxCyan)
                Spacer()
                toggle("EQ after comp",index,\.eqAfterCompressor).font(.caption2)
            }.frame(height:14)
            HStack(alignment:.top,spacing:8) {
                VStack(alignment:.leading,spacing:8) {
                    toggle("EQ",index,\.eq).frame(height:14)
                    HStack(alignment:.top,spacing:4) {
                        ForEach(0..<4,id:\.self){band in eqBand(index,band)}
                        VStack(spacing:6) {
                            Text("I/O").font(.caption.bold()).frame(height:14)
                            Color.clear.frame(height:16)
                            knob("Input",index,\.eqInputGain,-18...18,unit:"dB")
                            knob("Output",index,\.eqOutput,-36...36,unit:"dB")
                        }.frame(width:76,height:228,alignment:.top)
                    }.overlay {
                        GeometryReader { geometry in
                            Path { path in
                                for boundary in 1...4 {
                                    let x=(geometry.size.width+4)/5*CGFloat(boundary)-2
                                    path.move(to:CGPoint(x:x,y:2));path.addLine(to:CGPoint(x:x,y:geometry.size.height-2))
                                }
                            }.stroke(SaffireTheme.border.opacity(0.65),lineWidth:0.5)
                        }.allowsHitTesting(false)
                    }
                }.frame(width:396)
                Rectangle().fill(SaffireTheme.border).frame(width:0.5,height:250)
                VStack(alignment:.leading,spacing:8) {
                    HStack(spacing:4) {
                        toggle("Comp",index,\.compressor)
                        Spacer(minLength:0)
                        SaffireLiveFXGainReductionMeter(state:state,channel:index).frame(width:76,height:14)
                    }.frame(height:14)
                    VStack(spacing:10) {
                        HStack(spacing:8) {
                            knob("Threshold",index,\.threshold,-80...0,unit:"dB",reset:-18)
                            knob("Ratio",index,\.ratio,(1/0.9)...100,ratio:true,reset:4)
                        }
                        HStack(spacing:8) {
                            knob("Output",index,\.makeup,-36...36,unit:"dB")
                            knob("Attack",index,\.attack,2...100,unit:"ms",log:true,reset:10)
                        }
                        HStack(spacing:8) {
                            knob("Release",index,\.release,100...3000,unit:"ms",log:true,reset:120)
                            knob("Input",index,\.compressorInputGain,-18...18,unit:"dB")
                        }
                    }
                }.frame(width:160)
            }.frame(height:250,alignment:.top)
        }.padding(8).background(fxPanel,in:RoundedRectangle(cornerRadius:6))
    }
    private func eqBand(_ channel:Int,_ band:Int)->some View {
        let outer=band==0 || band==3
        let outerIndex=band==0 ? 0 : 1
        return SaffireLiveFXBound(state:state,read:{outer && state.session.dsp[channel].pass[outerIndex]},write:{v in state.dsp(channel){$0.pass[outerIndex]=v}}) { pass in
            VStack(spacing:6) {
                Text(["LOW","LMID","HMID","HIGH"][band]).font(.caption.bold()).frame(height:14)
                if outer {SaffireLiveFXFilterSwitch(highBand:band==3,isPass:pass)}
                else {Text("Peak").font(.caption).foregroundStyle(.secondary).frame(height:16)}
                bandKnob("Freq",channel,\.frequencies,band,[40.0...320,100...3200,2000...12000,6000...18000][band],unit:"Hz",log:true,reset:[80,400,2500,10000][band])
                if pass.wrappedValue {
                    bandKnob("Q",channel,\.q,band,0.667...4,reset:[0.7,1,1,0.7][band])
                } else {
                    bandKnob("Gain",channel,\.bands,band,-18...18,unit:"dB")
                }
                bandKnob("Q",channel,\.q,band,0.667...4,reset:[0.7,1,1,0.7][band])
                    .opacity(outer ? 0 : 1).allowsHitTesting(!outer).accessibilityHidden(outer)
            }.frame(width:76,height:228,alignment:.top)
        }
    }
}
struct SaffireLiveLiquidControls:View {
    @ObservedObject var state:SaffireEffectsStore
    static let emulations=["Flat","TRANY 1 H","SILVER 2","FF RED1 H","SAVILLEROW","DUNK","CLASS A 2A","OLD TUBE","DEUTSCH 72","STELLAR 1B","NEW AGE 1"]
    var body:some View {
        VStack(alignment:.leading,spacing:12) {
            Text("Preamps · Liquid Saffire 56").font(.title3.bold())
            HStack(alignment:.top,spacing:12) {
                ForEach(0..<2,id:\.self) { index in liquidInput(index) }
                VStack(alignment:.leading,spacing:10) {
                    Text("INPUTS 3–8").font(.headline)
                    LazyVGrid(columns:Array(repeating:GridItem(.flexible(),spacing:8,alignment:.leading),count:3),alignment:.leading,spacing:8) {
                        ForEach([2,4,6,3,5,7],id:\.self) { index in
                            SaffirePreampCard(channel:index,compact:true) {
                                SaffireSegments(title:"Input \(index+1) source",selection:Binding(get:{state.session.inputModes[index]},set:{v in state.setInputMode(v,channel:index)}),options:(index==2 || index==3) ? [("Mic","Mic"),("Line","Line"),("Inst","Inst")] : [("Mic","Mic"),("Line","Line")])
                            } extra: {EmptyView()}
                        }
                    }
                }.padding(12).frame(maxWidth:.infinity,minHeight:224,maxHeight:224,alignment:.topLeading)
                 .background(fxPanel,in:RoundedRectangle(cornerRadius:10))
            }
            Text("Emulation, harmonics (0–15) and phase follow the LS56 manual. Hardware gain, phantom power and high-pass remain front-panel controls.")
                .font(.caption).foregroundStyle(.secondary)
        }.padding(18).background(fxPanel.opacity(0.55),in:RoundedRectangle(cornerRadius:12))
    }
    private func liquidInput(_ index:Int)->some View {
        VStack(alignment:.leading,spacing:8) {
            Text("LIQUID INPUT \(index+1)").font(.headline)
            SaffirePreampField("Source") {
                SaffireSegments(title:"Input \(index+1)",selection:Binding(get:{state.session.inputModes[index]},set:{v in state.setInputMode(v,channel:index)}),options:[("Mic","Mic"),("Line","Line")])
            }
            SaffireChoice(title:"Emulation",selection:Binding(get:{state.session.liquid[index].emulation},set:{v in state.update{$0.liquid[index].emulation=v}}),options:Array(Self.emulations.enumerated()).map { ($0.offset,$0.element) })
                .disabled(state.session.inputModes[index] != "Mic")
            HStack(spacing:8) {
                SaffireLiveFXKnob(title:"Harmonics",value:Binding(get:{state.session.liquid[index].harmonics},set:{v in state.update{$0.liquid[index].harmonics=v.rounded()}}),range:0...15,integerDisplay:true)
                    .disabled(state.session.inputModes[index] != "Mic")
                Toggle("Ø Phase",isOn:Binding(get:{state.session.liquid[index].phase},set:{v in state.update{$0.liquid[index].phase=v}}))
                    .font(.caption).toggleStyle(SaffireLEDStyle()).help("Phase inversion")
            }
        }.padding(12).frame(width:230,height:224,alignment:.topLeading)
         .background(fxPanel,in:RoundedRectangle(cornerRadius:10))
    }

}


// Response curves distinguish a shelf from a pass filter without a text dropdown.
private struct SaffireLiveFXFilterCurve: Shape {
    let highBand: Bool
    let pass: Bool
    func path(in rect: CGRect) -> Path {
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.minX + (highBand ? 1-x : x) * rect.width,
                    y: rect.minY + y * rect.height)
        }
        var path = Path()
        if pass {
            path.move(to: point(0, 1))
            path.addCurve(to: point(0.72, 0.18), control1: point(0.43, 0.85), control2: point(0.42, 0.18))
            path.addLine(to: point(1, 0.18))
        } else {
            // Standard boost/cut shelf glyph: two flat shelves join the unity line.
            // Mirroring places the shelf on the low- or high-frequency side.
            for level: CGFloat in [0.08, 0.92] {
                path.move(to: point(0, level))
                path.addLine(to: point(0.30, level))
                path.addCurve(to: point(0.72, 0.5), control1: point(0.48, level), control2: point(0.48, 0.5))
            }
            path.move(to: point(0.72, 0.5))
            path.addLine(to: point(1, 0.5))
        }
        return path
    }
}

private struct SaffireLiveFXFilterSwitch: View {
    let highBand: Bool
    @Binding var isPass: Bool
    var body: some View {
        HStack(spacing: 2) {
            ForEach([false,true],id: \.self) { pass in
                let name = pass ? (highBand ? "Low-pass" : "High-pass") : (highBand ? "High shelf" : "Low shelf")
                Button { isPass = pass } label: {
                    SaffireLiveFXFilterCurve(highBand: highBand, pass: pass)
                        .stroke(isPass == pass ? SaffireTheme.accent : SaffireTheme.secondary,
                                style: StrokeStyle(lineWidth: 1.4, lineCap: .round))
                        .padding(.horizontal, 4).padding(.vertical, 3)
                        .frame(width: 27, height: 16)
                        .background(isPass == pass ? SaffireTheme.raised : SaffireTheme.raised,
                                    in: RoundedRectangle(cornerRadius: 3))
                }.buttonStyle(.plain).help(name).accessibilityLabel(name)
                 .accessibilityAddTraits(isPass == pass ? [.isSelected] : [])
            }
        }.accessibilityElement(children: .contain).accessibilityLabel(highBand ? "High band filter" : "Low band filter")
    }
}


// Meter ticks repaint only this AppKit view. They never invalidate the SwiftUI
// layout graph containing the knobs, source menus and live drag gestures.
private struct SaffireLiveFXGainReductionMeter:View {
    @ObservedObject var state:SaffireEffectsStore
    let channel:Int
    var body:some View {
        HStack(spacing:4) {
            GeometryReader {g in
                ZStack(alignment:.leading) {
                    Capsule().fill(SaffireTheme.raised)
                    Capsule().fill(Color.orange).frame(width:g.size.width*min(1,state.gainReduction[channel]/24))
                }
            }.frame(height:5)
            Text(String(format:"%.0f",state.gainReduction[channel])).font(.system(size:9,design:.monospaced)).frame(width:15)
        }.help("Compressor gain reduction in dB").accessibilityLabel("Input \(channel+1) gain reduction")
    }
}

// A stable native viewport contains the FX layout. Its controls still use the
// same SwiftUI views and bindings, but their updates cannot remeasure the outer
// console. Conversely, mixer/fader publications do not rebuild the FX root.
struct SaffireLiveFXPanelHost: NSViewRepresentable {
    let state:SaffireEffectsStore
    let mode:String
    func makeNSView(context:Context)->SaffireLiveFXPanelViewport {
        SaffireLiveFXPanelViewport(state:state,mode:mode)
    }
    func updateNSView(_ view:SaffireLiveFXPanelViewport,context:Context) {
        view.configure(state:state,mode:mode)
    }
}
final class SaffireLiveFXPanelViewport:NSView {
    private let hosting:NSHostingView<SaffireLiveFXControls>
    private var state:SaffireEffectsStore
    private var mode:String
    init(state:SaffireEffectsStore,mode:String) {
        self.state=state;self.mode=mode
        hosting=NSHostingView(rootView:SaffireLiveFXControls(state:state,mode:mode))
        super.init(frame:.zero)
        hosting.sizingOptions=[]
        hosting.autoresizingMask=[.width,.height]
        addSubview(hosting)
    }
    required init?(coder:NSCoder){fatalError("init(coder:) has not been implemented")}
    override func layout() {super.layout();if hosting.frame != bounds {hosting.frame=bounds}}
    func configure(state:SaffireEffectsStore,mode:String) {
        guard self.state !== state || self.mode != mode else{return}
        self.state=state;self.mode=mode
        hosting.rootView=SaffireLiveFXControls(state:state,mode:mode)
    }
}




struct SaffireLiveReverbControls:View {
    let state:SaffireEffectsStore
    var body:some View {
        SaffireLiveFXBound(state:state,read:{state.session.dspMode},write:{_ in}) {mode in
            VStack(spacing:8) {
                HStack {
                    Text("REVERB").font(.system(size:10,weight:.bold)).foregroundStyle(fxCyan)
                    Spacer(minLength:4)
                    SaffireLiveFXBound(state:state,read:{state.session.reverb},write:{v in state.update{$0.reverb=v}}) {
                        Toggle("Active",isOn:$0).font(.caption)
                    }
                }
                parameter("Size",\.size,range:0...100,reset:45)
                parameter("Pre-filter",\.prefilter,range:-100...100,reset:0)
                    .help("Left: low-pass · centre: no filter · right: high-pass")
                parameter("Air",\.air,range:0...100,reset:50)
            }.padding(10).frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.top)
             .background(SaffireTheme.raised.opacity(0.46),in:RoundedRectangle(cornerRadius:9))
             .overlay(RoundedRectangle(cornerRadius:9).strokeBorder(SaffireTheme.border,lineWidth:1))
             .toggleStyle(SaffireLEDStyle()).disabled(mode.wrappedValue != "FX")
             .opacity(mode.wrappedValue=="FX" ? 1 : 0.45)
             .help(mode.wrappedValue=="FX" ? "Global Reverb controls" : "Reverb is available in FX mode")
        }
    }
    private func parameter(_ title:String,_ path:WritableKeyPath<SaffireEffectsSession,Double>,range:ClosedRange<Double>,reset:Double)->some View {
        SaffireLiveFXBound(state:state,read:{state.session[keyPath:path]*100},write:{v in state.update{$0[keyPath:path]=v/100}}) {
            SaffireLiveFXKnob(title:title,value:$0,range:range,unit:"%",integerDisplay:true,reset:reset)
        }
    }
}
