// Original MixControl XML snapshots. UI preferences remain separate from device flash.
import Foundation

struct SaffireSnapshotFormat: Equatable {
    let prefix: String
    let suffix: String
    let modelIDs: [UInt32]
    let mixes: Int
    static let all: [Self] = [
        .init(prefix:"Pro14",suffix:"pro14",modelIDs:[9],mixes:6),
        .init(prefix:"Pro24",suffix:"pro24",modelIDs:[7],mixes:8),
        .init(prefix:"Pro24DSP",suffix:"pro24d",modelIDs:[8],mixes:10),
        .init(prefix:"Pro26",suffix:"pro26",modelIDs:[18],mixes:8),
        .init(prefix:"Pro40",suffix:"pro40",modelIDs:[5,222],mixes:16),
        .init(prefix:"LS56",suffix:"ls56",modelIDs:[6],mixes:16)]
    static func model(_ id: UInt32) throws -> Self {
        guard let value=all.first(where:{$0.modelIDs.contains(id)}) else {throw SaffireMixerError.unavailable("Unsupported snapshot model.")};return value
    }
}

// The original FaderLaw/BalanceLaw constants and operation order are visible in
// FFMixerChannel::recalc (0x100024486) and genMonoChanCoefs (0x10002534e).
// Float arithmetic matches the original; it is not a linear normalized gain.
enum SaffireSnapshotLaw {
    static func db(_ position: Double) -> Double {
        let p=Float(max(0,min(1,position)))
        return Double(((powf(0.078399986,p)-1) * -1.085069418) * 91 - 85)
    }
    static func position(_ db: Double) -> Double {
        Double(logf(1 + (Float(max(-85,min(6,db)))+85)/91 * -0.921599984) * -0.392783523)
    }
    static func pan(_ value: Double) -> Double {
        Double(((powf(0.002770087,Float(max(0,min(1,value))))-1) * -1.002777815) * 91 - 91)
    }
    static func balance(_ value: Double) -> Double {
        if value > 0.5 {return Double((Float(value)-0.5)*2*0.01-0.01)}
        return Double(((powf(0.002770087,Float(value)*2)-1) * -1.002777815) * 90.9899979 - 91)
    }
    static func sides(gain:Double,pan p:Double,balance b:Double,stereoInput:Bool,stereoOutput:Bool,side:Int) -> [Double] {
        let g=db(gain)
        var a=[g,g]
        if !stereoInput && stereoOutput {a=[g+pan(1-p),g+pan(p)]}
        if stereoInput && !stereoOutput {a=[g+balance(1-b),g+balance(b)]}
        if stereoInput && stereoOutput {a=side==0 ? [g+balance(1-b),-85]:[-85,g+balance(b)]}
        return a.map {max(-85,min(6,$0))}
    }
    static func amplitude(_ db: Double) -> Double {db <= -85 ? 0:pow(10,db/20)}
    // Find the original pan setting for an effective L/R attenuation difference.
    static func panPosition(left:Double,right:Double,stereoInput:Bool) -> Double {
        var lo=0.0,hi=1.0
        for _ in 0..<50 {
            let x=(lo+hi)/2
            let diff=stereoInput ? balance(x)-balance(1-x):pan(x)-pan(1-x)
            if diff < right-left {lo=x}else{hi=x}
        }
        return (lo+hi)/2
    }
}

struct SaffireSnapshotConsole {
    var layout: SaffireConsoleLayout
    var matrix: Data
    var muted: Set<String> = []
    var solo: Set<String> = []
    var mutedMixes: Set<Int> = []
    var master: [Int:Double] = [:]
    // Imported channel/master parameters retained when the matching console
    // state is unchanged, including silent channels whose pan is not audible.
    var storedMixCount: Int? = nil
    func effectiveCells(includeHiddenMixes:Bool=false) -> [SaffireGainChange] {
        var result:[SaffireGainChange]=[]
        let groups=includeHiddenMixes ? SaffireConsoleLayout.groups(count:storedMixCount ?? (layout.mixCountLimit ?? 16),linked:layout.stereoMixes):layout.mixes
        for outputs in groups {
            let base=outputs[0],hasSolo=solo.contains{$0.hasPrefix("\(base):")}
            for inputs in layout.inputs {
                let key="\(base):\(inputs[0])"
                let silent=mutedMixes.contains(base) || muted.contains(key) || (hasSolo && !solo.contains(key))
                for o in outputs {for i in inputs {
                    let raw=Double(SaffireWire.word(matrix,4+(o*18+i)*4)&0xffff)
                    let scale=SaffireSnapshotLaw.amplitude(master[base] ?? 0)
                    result.append(.init(output:o,input:i,value:silent ? 0:UInt16(min(65535,(raw*scale).rounded()))))
                }}
            }
        }
        return result
    }
}

// Immutable parsed tree; worker/main handoffs are serialized by the editor.
final class SaffireSnapshotFile: @unchecked Sendable {
    let document: XMLDocument
    let format: SaffireSnapshotFormat
    let sampleRate: Double
    let clockSource: UInt32
    let bank: SaffireRateBank
    let modelID: UInt32
    let console: SaffireSnapshotConsole
    let routes: [SaffireRouteChange]
    let monitorModes: [Int]
    let monitorDB: Double
    let hardwareControl: Bool
    let customEdits: [SaffireEdit]
    let effects: SaffireEffectsSession?
    var data: Data {document.xmlData(options:[.nodePrettyPrint])}
    private static func invalid(_ text:String)->SaffireMixerError {.unavailable("Invalid MixControl snapshot: "+text)}
    static func element(_ name:String,_ attrs:[String:String]=[:],_ text:String?=nil)->XMLElement {
        let node=XMLElement(name:name,stringValue:text)
        for (key,value) in attrs.sorted(by:{$0.key<$1.key}) {node.addAttribute(XMLNode.attribute(withName:key,stringValue:value) as! XMLNode)}
        return node
    }
    static func child(_ node:XMLElement,_ name:String) throws -> XMLElement {
        let children=node.elements(forName:name)
        guard children.count==1 else {throw invalid("Missing or duplicate \(name).")};return children[0]
    }
    static func number(_ node:XMLElement,_ attr:String?=nil,_ range:ClosedRange<Double>) throws -> Double {
        let text=attr.flatMap{node.attribute(forName:$0)?.stringValue} ?? (attr==nil ? node.stringValue:nil)
        guard let text,let value=Double(text.trimmingCharacters(in:.whitespacesAndNewlines)),value.isFinite,range.contains(value) else {throw invalid("Invalid \(attr ?? node.name ?? "number").")}
        let integers:Set<String>=["sync","c","m","s","mute","chanms","busms","e","room","spkr","v1list","pass"]
        if (attr.map{integers.contains($0)} ?? (node.name=="hwc")),value.rounded() != value {throw invalid("Non-integer index or flag.")}
        return value
    }
    static func integers(_ node:XMLElement,count:Int?=nil) throws -> [Int] {
        let tokens=(node.stringValue ?? "").split(whereSeparator:{$0.isWhitespace})
        let numbers=tokens.compactMap{Int($0)}
        guard numbers.count==tokens.count,count==nil || count==numbers.count else {throw invalid("Invalid \(node.name ?? "list").")};return numbers
    }
    private static func signal(_ type:Int,_ index:Int,model:UInt32,bank:SaffireRateBank,source:Bool) throws -> UInt8 {
        guard (0...255).contains(type),(0...255).contains(index),let id=SaffireSnapshotSignals.table(model:model,bank:bank,source:source)[type*256+index] else {throw invalid("Signal \(type):\(index) is unavailable for this model/sample rate.")};return id
    }
    init(data:Data,modelID:UInt32) throws {
        guard data.count<=2_000_000,let text=String(data:data,encoding:.utf8),!text.uppercased().contains("<!DOCTYPE"),!text.uppercased().contains("<!ENTITY") else {throw Self.invalid("Unsupported XML or file size.")}
        self.modelID=modelID;format=try .model(modelID)
        document=try XMLDocument(data:data,options:[.nodeLoadExternalEntitiesNever])
        guard let root=document.rootElement(),root.name==format.prefix+"Snapshot",root.attribute(forName:"version")?.stringValue=="2" else {throw Self.invalid("Wrong Saffire model or snapshot version.")}
        let system=try Self.child(root,format.prefix+"System"),fs=try Self.child(system,"FS")
        sampleRate=try Self.number(fs,nil,44100...192000)
        guard let bank=SaffireRateBank(rateHz:sampleRate),SaffireHardwareModel.find(modelID)?.supports(bank)==true else {throw Self.invalid("Unsupported sample rate.")};self.bank=bank
        clockSource=UInt32(try Self.number(fs,"sync",0...12))
        // These modes have no verified write path in the current control app.
        guard try Self.child(system,"OptMode").stringValue=="adat",try Self.child(system,"SpdifMode").stringValue=="spdif" else {throw Self.invalid("Optical S/PDIF/AES mode is not yet supported.")}
        let router=try Self.child(root,format.prefix+"Router"),xp=try Self.child(router,"xpoints")
        guard router.attribute(forName:"version")?.stringValue=="3" else {throw Self.invalid("Unsupported router version.")}
        let entries=xp.elements(forName:"xp")
        guard Int(xp.attribute(forName:"count")?.stringValue ?? "")==entries.count,entries.count<=128 else {throw Self.invalid("Incomplete routing table.")}
        var changes:[SaffireRouteChange]=[]
        for entry in entries {
            let s=try Self.integers(entry,count:4)
            // Original snapshots retain inactive ADAT endpoints at higher rates.
            guard s.allSatisfy({(0...255).contains($0)}) else {throw Self.invalid("Invalid signal index.")}
            let table=SaffireSnapshotSignals.table(model:modelID,bank:bank,source:false)
            if table[s[2]*256+s[3]]==nil {
                guard bank != .low,SaffireSnapshotSignals.table(model:modelID,bank:.low,source:false)[s[2]*256+s[3]] != nil else {throw Self.invalid("Unknown routing destination.")}
                continue
            }
            let src=try Self.signal(s[0],s[1],model:modelID,bank:bank,source:true)
            let dest=try Self.signal(s[2],s[3],model:modelID,bank:bank,source:false)
            // Off is padding in fixed-size DICE route tables, not a physical
            // destination. Multiple padding slots may carry different sources.
            if dest==0xf0 {continue}
            if let existing=changes.first(where:{$0.destination==dest}) {
                guard existing.source==src else {throw Self.invalid("Conflicting destination aliases.")}
            } else {changes.append(.init(destination:dest,source:src))}
        }
        routes=changes
        let mon=try Self.child(root,format.prefix+"Monitor")
        monitorModes=try Self.integers(Self.child(mon,"monset"),count:SaffireHardwareModel.find(modelID)!.analogOutputs)
        guard monitorModes.allSatisfy({[-1,0,1].contains($0)}) else {throw Self.invalid("Invalid monitor selection.")}
        monitorDB=try Self.number(Self.child(mon,"gain"),nil,-127...0)
        hardwareControl=try Self.number(Self.child(mon,"hwc"),nil,0...1)==1
        let mixer=try Self.child(root,format.prefix+"Mixer")
        guard mixer.attribute(forName:"version")?.stringValue=="3",Int(mixer.attribute(forName:"nummixes")?.stringValue ?? "")==format.mixes,Int(mixer.attribute(forName:"numchans")?.stringValue ?? "")==18 else {throw Self.invalid("Unsupported mixer geometry/version.")}
        let globals=try Self.child(mixer,"globals")
        let chanms=UInt32(try Self.number(globals,"chanms",0...262143)),busms=UInt32(try Self.number(globals,"busms",0...65535))
        var layout=SaffireConsoleLayout();layout.mixCountLimit=SaffireHardwareModel.find(modelID)!.mixCount(bank:bank,advertised:format.mixes)
        layout.stereoInputs=Set(stride(from:0,to:18,by:2).filter{chanms & (3<<$0) != 0})
        layout.stereoMixes=Set(stride(from:0,to:format.mixes,by:2).filter{busms & (3<<$0) != 0})
        let ips=try Self.child(globals,"mixips").elements(forName:"ip")
        guard ips.count==18 else {throw Self.invalid("Incomplete input names.")}
        var seen=Set<Int>()
        for ip in ips {
            let i=Int(try Self.number(ip,"c",0...17));guard seen.insert(i).inserted else {throw Self.invalid("Duplicate input.")}
            if let name=ip.attribute(forName:"name")?.stringValue,!name.isEmpty {layout.channelNames[i]=name}
        }
        var result=SaffireSnapshotConsole(layout:layout,matrix:Data(count:1156),storedMixCount:format.mixes)
        let mixes=try Self.child(mixer,"mixes").elements(forName:"mix")
        guard mixes.count==format.mixes else {throw Self.invalid("Incomplete mixes.")}
        var mixIDs=Set<Int>()
        for mix in mixes {
            let output=Int(try Self.number(mix,"m",0...Double(format.mixes-1)))
            guard mixIDs.insert(output).inserted else {throw Self.invalid("Duplicate mix.")}
            let savedMaster=try Self.number(mix,"gain",0...1)
            let muted=try Self.number(mix,"mute",0...1)==1
            let master=muted && mix.attribute(forName:"mutegain") != nil ? try Self.number(mix,"mutegain",0...1):savedMaster
            let channels=try Self.child(mix,"chans").elements(forName:"chan")
            guard channels.count==18 else {throw Self.invalid("Incomplete mixer channels.")}
            let group=SaffireConsoleLayout.groups(count:format.mixes,linked:layout.stereoMixes).first(where:{$0.contains(output)})!,base=group[0],stereoOut=group.count==2
            if output==base {
                if muted {result.mutedMixes.insert(base)}
                result.master[base]=SaffireSnapshotLaw.db(master)
                if let name=mix.attribute(forName:"name")?.stringValue,!name.isEmpty {result.layout.mixNames[base]=name}
            }
            var inputs=Set<Int>(),decoded:[Int:(Double,Double,Double,Bool,Bool)]=[:]
            for chan in channels {
                let i=Int(try Self.number(chan,"c",0...17));guard inputs.insert(i).inserted else {throw Self.invalid("Duplicate channel.")}
                decoded[i]=(try Self.number(chan,"g",0...1),try Self.number(chan,"p",0...1),try Self.number(chan,"b",0...1),try Self.number(chan,"m",0...1)==1,try Self.number(chan,"s",0...1)==1)
            }
            for i in 0..<18 {
                let v=decoded[i]!,key="\(base):\(i)"
                if output==base {if v.3 {result.muted.insert(key)};if v.4 {result.solo.insert(key)}}
                let stereoIn=layout.stereoInputs.contains(i/2*2)
                let side=i%2
                let d=SaffireSnapshotLaw.sides(gain:v.0,pan:v.1,balance:v.2,stereoInput:stereoIn,stereoOutput:stereoOut,side:side)
                let value=stereoOut ? d[output%2]:d[stereoIn ? side:0]
                SaffireWire.replace(&result.matrix,at:4+(output*18+i)*4,mask:.max,value:UInt32(SaffireConsole.coefficient(SaffireSnapshotLaw.amplitude(value))))
            }
        }
        console=result
        var edits:[SaffireEdit]=[]
        if [7,8,9].contains(modelID),let custom=root.elements(forName:format.prefix+"Custom").first {
            let sources=try Self.integers(Self.child(custom,"isrc"),count:2),levels=try Self.integers(Self.child(custom,"igain"),count:2)
            guard sources.allSatisfy({[0,2].contains($0)}),levels.allSatisfy({[0,1].contains($0)}) else {throw Self.invalid("Unsupported input switch value.")}
            edits += sources.enumerated().map{.instrument($0.offset,$0.element==2)}
            if modelID != 9 {edits += levels.enumerated().map{.sensitiveLine($0.offset,$0.element==1)}}
        }
        customEdits=edits
        if modelID==8 {
            var fx=try SaffireEffectsSnapshot.parameters(from:data);fx.rate=Int(sampleRate)
            let custom=try Self.child(root,"Pro24DSPCustom")
            fx.dspMode=custom.attribute(forName:"mode")?.stringValue=="1" ? "VRM":"FX"
            if let scene=custom.elements(forName:"InSitu").first {
                fx.vrmRoomUID=UInt32(try Self.number(scene,"room",0...Double(UInt32.max)))
                fx.vrmSpeakerUID=UInt32(try Self.number(scene,"spkr",0...Double(UInt32.max)))
                fx.vrmPositionUID=UInt32(try Self.number(scene,"v1list",0...Double(UInt32.max)))
                fx.vrmBypass=try Self.number(scene,"pass",0...1)==1
            };effects=fx
        } else if modelID==6 {
            let c=try Self.child(root,"LS56Custom");var fx=SaffireEffectsSession();fx.rate=Int(sampleRate)
            let modes=try Self.integers(Self.child(c,"isrc"),count:8)
            guard modes.enumerated().allSatisfy({[0,1].contains($0.element) || ([2,3].contains($0.offset) && $0.element==2)}) else {throw Self.invalid("Invalid Liquid input modes.")}
            fx.inputModes=modes.map{$0==0 ? "Line":($0==1 ? "Mic":"Inst")}
            for i in 0..<2 {
                let e=try Self.child(c,"e\(i)")
                fx.liquid[i].emulation=Int(try Self.number(e,"e",0...10))
                fx.liquid[i].harmonics=try Self.number(e,"h",0...1)*15
                fx.liquid[i].phase=try Self.number(e,"p",0...1)==1
            };effects=fx
        } else {effects=nil}
    }

    func validate(for state:SaffireMixerSnapshot,requireEffectsHardware:Bool=true) throws {
        guard format.modelIDs.contains(state.device.modelId),state.rateBank==bank,Double(state.global.measuredRate)==sampleRate || (Int(state.global.nominalRateIndex)<Self.rates.count && Self.rates[Int(state.global.nominalRateIndex)]==sampleRate),state.canRoute else {throw Self.invalid("Select the matching device, sample rate and a locked clock before opening this snapshot.")}
        let present=Set(stride(from:4,to:state.routes.count,by:4).map{UInt8(truncatingIfNeeded:SaffireWire.word(state.routes,$0))})
        guard Set(routes.map(\.destination)).isSubset(of:present) else {throw Self.invalid("The device routing table is missing snapshot destinations.")}
        var probe=state
        try probe.preview(.routes(routes),restoringSnapshot:true)
        for edit in customEdits {try probe.preview(edit)}
        try SaffireGainChange.validate(console.effectiveCells(includeHiddenMixes:modelID==8))
        if let fx=effects,let hw=state.effectsHardware { _ = try SaffireEffectsCodec.plan(.init(previous:fx,current:fx,forceFX:fx.dspMode=="FX"),hardware:hw) }
        else if effects != nil && requireEffectsHardware {throw Self.invalid("DSP state is unavailable.")}
    }
    static let rates:[Double]=[32000,44100,48000,88200,96000,176400,192000]
}

extension SaffireSnapshotFile {
    static func encode(state:SaffireMixerSnapshot,console:SaffireSnapshotConsole,effects:SaffireEffectsSession?,name:String,template:Data?=nil) throws -> Data {
        let format=try SaffireSnapshotFormat.model(state.device.modelId)
        guard let bank=state.rateBank,state.global.nominalRateIndex<rates.count else {throw invalid("Unknown sample rate.")}
        let rate=rates[Int(state.global.nominalRateIndex)]
        let original=try template.map{try SaffireSnapshotFile(data:$0,modelID:state.device.modelId)}
        let root=(original?.document.rootElement()?.copy() as? XMLElement) ?? element(format.prefix+"Snapshot",["version":"2"])
        func set(_ node:XMLElement,_ key:String,_ value:String) {
            node.removeAttribute(forName:key);node.addAttribute(XMLNode.attribute(withName:key,stringValue:value) as! XMLNode)
        }
        func replace(_ node:XMLElement) {
            for old in root.elements(forName:node.name!) {old.detach()};root.addChild(node)
        }
        func sig(_ id:UInt8,source:Bool) throws -> String {
            let candidates=SaffireSnapshotSignals.table(model:state.device.modelId,bank:bank,source:source).filter{$0.value==id}.map(\.key).sorted()
            guard let key=candidates.first else {throw invalid("Endpoint \(id) has no original MixControl signal mapping.")}
            return "\(key/256) \(key%256)"
        }
        set(root,"name",name)
        replace(element("timestamp",["tval":String(Int(Date().timeIntervalSince1970))],Date().description))
        let system=element(format.prefix+"System",["version":"1"])
        system.addChild(element("FS",["sync":String(state.global.clockSourceIndex)],String(Int(rate))))
        system.addChild(element("OptMode",[:],"adat"));system.addChild(element("SpdifMode",[:],"spdif"));replace(system)
        let router=element(format.prefix+"Router",["version":"3","active":String(state.routeCount+2)])
        if let old=original?.document.rootElement()?.elements(forName:format.prefix+"Router").first {
            for attr in old.attributes ?? [] where !["version","active"].contains(attr.name ?? "") {router.addAttribute(attr.copy() as! XMLNode)}
        }
        let xp=element("xpoints",[:])
        var exported:[UInt8:UInt8]=[:]
        var exportedCount=0
        for i in 0..<state.routeCount {
            let word=SaffireWire.word(state.routes,4+i*4),dest=UInt8(truncatingIfNeeded:word)
            let src=state.pflOriginalRoutes[dest] ?? UInt8(truncatingIfNeeded:word>>8)
            if dest==0xf0 {continue}
            if let previous=exported[dest] {
                guard previous==src else {throw invalid("Conflicting live routes for destination 0x\(String(dest,radix:16)).")}
                continue
            }
            exported[dest]=src
            xp.addChild(element("xp",["ix":String(exportedCount)],try sig(src,source:true)+" "+sig(dest,source:false)))
            exportedCount += 1
        }
        set(xp,"count",String(exportedCount));set(router,"active",String(exportedCount+2))
        router.addChild(xp);replace(router)
        let mon=element(format.prefix+"Monitor",["version":"3"])
        mon.addChild(element("hwc",[:],state.outputs.hardwareControlled(0) ? "1":"0"))
        let modes=(0..<state.outputs.channelCount).map {i in state.outputs.assigned(i,dim:false) ? 1:(state.outputs.muted(i) ? -1:0)}
        mon.addChild(element("monset",[:],modes.map(String.init).joined(separator:" ")+" "))
        let controlled=(0..<state.outputs.channelCount).filter{state.outputs.assigned($0,dim:false)}
        let level=controlled.map{state.outputs.level($0)}.max() ?? state.outputs.level(0)
        mon.addChild(element("gain",["pad":"0"],String(level-127)));replace(mon)
        let unchanged=original.map { prior in
            prior.console.layout==console.layout && prior.console.matrix==console.matrix && prior.console.muted==console.muted && prior.console.solo==console.solo && prior.console.mutedMixes==console.mutedMixes && prior.console.master==console.master
        } ?? false
        if !unchanged {
            let mixer=element(format.prefix+"Mixer",["version":"3","nummixes":String(format.mixes),"numchans":"18"])
            let chanMask=console.layout.stereoInputs.reduce(0){$0 | (3<<$1)},busMask=console.layout.stereoMixes.reduce(0){$0 | (3<<$1)}
            let globals=element("globals",["chanms":String(chanMask),"busms":String(busMask)]),ips=element("mixips")
            for i in 0..<18 {
                let source=state.source(destination:SaffireConsole.inputDestination(i)) ?? 0xf0
                ips.addChild(element("ip",["c":String(i),"name":console.layout.channelNames[i] ?? SaffireConsole.inputName([i],state:state)],try sig(source,source:true)))
            };globals.addChild(ips);mixer.addChild(globals)
            let mixes=element("mixes",["active":"0"])
            for output in 0..<format.mixes {
                // DSP reverb send buses are not exposed as normal mixes. Preserve
                // their original XML when available instead of inventing settings.
                if output >= Int(state.caps.mixerOutputCount),let oldMix=original?.document.rootElement()?.elements(forName:format.prefix+"Mixer").first?.elements(forName:"mixes").first?.elements(forName:"mix").first(where:{$0.attribute(forName:"m")?.stringValue==String(output)}) {
                    mixes.addChild(oldMix.copy() as! XMLNode);continue
                }
                let group=console.layout.mix(output),base=group[0],stereoOut=group.count==2
                let master=console.master[base] ?? 0
                let mix=element("mix",["m":String(output),"mute":console.mutedMixes.contains(base) ? "1":"0","mutegain":String(SaffireSnapshotLaw.position(master)),"gain":console.mutedMixes.contains(base) ? "0":String(SaffireSnapshotLaw.position(master)),"name":console.layout.mixNames[base] ?? ""])
                let targets=state.mixOutputTargets.filter {state.mixOutputAssignment(destination:$0.id)==state.mixSource(output:output)}
                let ops=element("ops",["opc":String(max(1,targets.count))])
                if targets.isEmpty {ops.addChild(element("op",[:],"6 0"))}
                for target in targets {ops.addChild(element("op",[:],try sig(target.id,source:false)))}
                mix.addChild(ops)
                let chans=element("chans")
                for i in 0..<18 {
                    let inputs=console.layout.inputs.first(where:{$0.contains(i)})!,key="\(base):\(inputs[0])",stereoIn=inputs.count==2
                    func gain(_ o:Int,_ input:Int)->Double {Double(SaffireWire.word(console.matrix,4+(o*18+input)*4)&0xffff)/16384}
                    let left=gain(base,inputs[0]),right=stereoOut ? gain(group[1],inputs.last!):gain(base,inputs.last!)
                    let leftDB=left>0 ? 20*log10(left):-85,rightDB=right>0 ? 20*log10(right):-85
                    var db=max(leftDB,rightDB),pan=0.5,balance=0.5
                    if stereoOut || stereoIn {
                        let p=SaffireSnapshotLaw.panPosition(left:leftDB,right:rightDB,stereoInput:stereoIn)
                        if stereoIn {balance=p;db=max(leftDB-SaffireSnapshotLaw.balance(1-p),rightDB-SaffireSnapshotLaw.balance(p))}
                        else {pan=p;db=max(leftDB-SaffireSnapshotLaw.pan(1-p),rightDB-SaffireSnapshotLaw.pan(p))}
                    }
                    if left==0 && right==0 {db = -85;pan=0.5;balance=0.5}
                    guard db<=6.001 else {throw invalid("This mixer level exceeds the original MixControl fader range. Lower the level before saving.")}
                    chans.addChild(element("chan",["c":String(i),"s":console.solo.contains(key) ? "1":"0","m":console.muted.contains(key) ? "1":"0","p":String(pan),"b":String(balance),"g":String(SaffireSnapshotLaw.position(db))]))
                };mix.addChild(chans);mixes.addChild(mix)
            };mixer.addChild(mixes)
            // Keep model-specific mixer subtrees (e.g. Blender/MetSrc).
            if let prior=original?.document.rootElement()?.elements(forName:format.prefix+"Mixer").first {
                for child in prior.children ?? [] where !["globals","mixes"].contains(child.name ?? "") {mixer.addChild(child.copy() as! XMLNode)}
            };replace(mixer)
        }
        if [7,8,9,18].contains(state.device.modelId) {
            let custom=(root.elements(forName:format.prefix+"Custom").first?.copy() as? XMLElement) ?? element(format.prefix+"Custom",["version":"1"])
            func update(_ node:XMLElement) {for old in custom.elements(forName:node.name!) {old.detach()};custom.addChild(node)}
            let instrument=SaffireWire.word(state.inputs,0),line=SaffireWire.word(state.inputs,4)
            update(element("isrc",[:],state.device.modelId==18 ? "-1 -1 ":(0..<2).map{instrument & (2<<($0*16)) != 0 ? "2":"0"}.joined(separator:" ")+" "))
            update(element("igain",[:],state.device.modelId==18 ? "-1 -1 ":(0..<2).map{line & (1<<($0*16)) != 0 ? "1":"0"}.joined(separator:" ")+" "))
            if state.device.modelId==8 {
                guard let fx=effects else {throw invalid("Current FX parameters are unavailable; read them or initialize FX before saving.")}
                if fx.dspMode=="VRM",fx.vrmRoomUID==nil || fx.vrmSpeakerUID==nil || fx.vrmPositionUID==nil {
                    throw invalid("The selected VRM scene has no original listener/speaker identifiers.")
                }
                set(custom,"mode",fx.dspMode=="VRM" ? "1":"0")
                update(try SaffireSnapshotFX.element(fx))
                if let room=fx.vrmRoomUID,let speaker=fx.vrmSpeakerUID,let position=fx.vrmPositionUID,room != 0,speaker != 0,position != 0 {
                    update(element("InSitu",["vers":"1","room":String(room),"spkr":String(speaker),"list":"2","v1list":String(position),"pass":fx.vrmBypass ? "1":"0"]))
                }
                set(router,"InSitu",fx.dspMode=="VRM" ? "1":"0")
                set(router,"HPLink",fx.dspMode=="VRM" && SaffireDSPRouting.headphoneLink(state)==true ? "1":"0")
            };replace(custom)
        } else if state.device.modelId==6 {
            guard let fx=effects else {throw invalid("Liquid preamp settings are unavailable.")}
            let custom=(root.elements(forName:"LS56Custom").first?.copy() as? XMLElement) ?? element("LS56Custom",["version":"2"])
            for name in ["isrc","e0","e1"] {for old in custom.elements(forName:name){old.detach()}}
            custom.addChild(element("isrc",[:],fx.inputModes.map{$0=="Line" ? "0":($0=="Mic" ? "1":"2")}.joined(separator:" ")+" "))
            for i in 0..<2 {let p=fx.liquid[i];custom.addChild(element("e\(i)",["e":String(p.emulation),"h":String(p.harmonics/15),"p":p.phase ? "1":"0","tle":"1"]))}
            if custom.elements(forName:"msrc").isEmpty {custom.addChild(element("msrc",["ms":"0"]))}
            if custom.elements(forName:"aes").isEmpty {custom.addChild(element("aes",[:],"0"))};replace(custom)
        }
        if root.elements(forName:"GUI").isEmpty {let gui=element("GUI",["version":"1"]);gui.addChild(element("custom",["pane":"0"]));root.addChild(gui)}
        let document=XMLDocument(rootElement:root);document.version="1.0";document.characterEncoding="UTF-8"
        let data=document.xmlData(options:[.nodePrettyPrint])
        let decoded=try SaffireSnapshotFile(data:data,modelID:state.device.modelId)
        let actual=Dictionary(uniqueKeysWithValues:decoded.console.effectiveCells().map{($0.offset,$0.value)})
        guard console.effectiveCells().allSatisfy({abs(Int(actual[$0.offset] ?? 0)-Int($0.value))<=4}) else {
            throw invalid("This matrix cannot be represented by the original MixControl stereo/pan controls. Unlink the affected stereo channels before saving.")
        }
        return data
    }
}

enum SaffireSnapshotFX {
    static func element(_ fx:SaffireEffectsSession) throws -> XMLElement {
        let e=SaffireSnapshotFile.element
        let root=e("FX",["ms":fx.dspLink ? "1":"0","lseq":fx.dsp[0].eqAfterCompressor ? "CE":"EC","rseq":fx.dsp[1].eqAfterCompressor ? "CE":"EC"],nil)
        let eq=e("EQ",["ms":fx.dspLink ? "1":"0"],nil),comp=e("COMP",["ms":fx.dspLink ? "1":"0"],nil)
        func text(_ values:[Double]) throws -> String {
            guard values.allSatisfy({$0.isFinite && (-0.000001...1.000001).contains($0)}) else {throw SaffireMixerError.unavailable("FX parameter exceeds the original snapshot range.")}
            return values.map{String(max(0,min(1,$0)))}.joined(separator:" ")+" "
        }
        func normalized(_ x:Double,_ lo:Double,_ hi:Double)->Double {log(x/lo)/log(hi/lo)}
        for i in 0..<2 {
            let p=fx.dsp[i],node=e("e\(i)",["EqAct":p.eq ? "1":"0"],nil)
            node.addChild(e("g",[:],try text([((p.eqInput ?? 0)+36)/72,(p.eqOutput+36)/72])))
            let names=["lf","lmf","hmf","hf"],lo=[40.0,100,2000,6000],hi=[320.0,3200,12000,18000]
            for band in 0..<4 {
                var values=[(p.bands[band]+18)/36,normalized(p.frequencies[band],lo[band],hi[band]),(p.q[band]-0.667)/3.333]
                if band==0 || band==3 {values.insert(p.pass[band==0 ? 0:1] ? 1:0,at:0)}
                node.addChild(e(names[band],[:],try text(values)))
            };eq.addChild(node)
            var attributes=["act":p.compressor ? "1":"0"]
            guard p.attack.isFinite,p.attack>0,p.release.isFinite,p.release>0 else {throw SaffireMixerError.unavailable("Invalid compressor timing.")}
            // Extra attributes retain timings the legacy normalized fields
            // cannot represent. Ordinary MixControl-range files stay unchanged.
            if !(2...100).contains(p.attack) {attributes["saffireAttackMS"]=String(p.attack)}
            if !(100...3000).contains(p.release) {attributes["saffireReleaseMS"]=String(p.release)}
            comp.addChild(e("c\(i)",attributes,try text([((p.compressorInput ?? 0)+18)/36,(p.makeup+36)/72,(p.threshold+80)/80,normalized(1-1/p.ratio,0.1,0.99),normalized(min(100,max(2,p.attack)),2,100),normalized(min(3000,max(100,p.release))/1000,0.1,3)])))
        };root.addChild(eq);root.addChild(comp)
        root.addChild(e("RVB",["act":fx.reverb ? "1":"0","mix":"1.000000","size":String(fx.size),"damp":String(fx.air),"tone":String((fx.prefilter+1)/2)],nil));return root
    }
}
