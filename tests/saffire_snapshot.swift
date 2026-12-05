import Foundation

@main struct SnapshotTests {
    static var checks=0
    static func check(_ condition:Bool,_ message:String) {checks+=1;precondition(condition,message)}
    static func rejects(_ block:() throws->Void) {do {try block();fatalError("Expected snapshot rejection")} catch {checks+=1}}
    struct Oracle:Decodable {let cases:[Case];struct Case:Decodable {let stereoInput:Bool,stereoOutput:Bool;let side:Int;let gain:Double,pan:Double;let db:[Double]}}
    static func main() throws {
        let oracle=try JSONDecoder().decode(Oracle.self,from:Data(contentsOf:URL(fileURLWithPath:CommandLine.arguments[1])))
        for c in oracle.cases {
            let actual=SaffireSnapshotLaw.sides(gain:c.gain,pan:c.pan,balance:c.pan,stereoInput:c.stereoInput,stereoOutput:c.stereoOutput,side:c.side)
            for i in 0..<2 {check(abs(actual[i]-c.db[i])<0.00004,"Original recalc law mismatch: \(c) / \(actual)")}
        }
        for db in [-85.0,-60,-20,-6,0,6] {check(abs(SaffireSnapshotLaw.db(SaffireSnapshotLaw.position(db))-db)<0.00005,"Fader law inverse")}
        for id:UInt32 in [7,8,9,18,5,222,6] {
            let bus=ASFWDriverConnector();bus.device.modelId=id
            let model=SaffireHardwareModel.find(id)!,destinations=SaffireSnapshotSignals.table(model:id,bank:.low,source:false).values.sorted()
            let unique=Array(Set(destinations)).sorted()
            bus.word(bus.ext+0xd24,UInt32(unique.count))
            for (i,d) in unique.enumerated() {bus.word(bus.ext+0xd28+UInt64(i*4),UInt32(0xf000|UInt32(d)))}
            bus.word(DiceWire.generalBase+40+0x4c,0x20c)
            bus.word(DiceWire.generalBase+40+0x54,0x201)
            bus.word(DiceWire.generalBase+40+0x5c,48000)
            bus.word(bus.ext+0x50,UInt32(model.selectableMixes)<<24|0x120001)
            var state=try bus.readSaffireMixer()
            // Native routing and PFL baseline must be exported independently.
            state.pflInputs=[0];state.pflOriginalRoutes=[0x40:0x20,0x41:0x21]
            var layout=SaffireConsoleLayout();layout.mixCountLimit=model.selectableMixes
            layout.channelNames[0]="Guitar & <amp>";layout.mixNames[0]="Phones"
            var matrix=state.mixer
            for cell in SaffireConsole.cells(outputs:[0,1],inputs:[0],level:0,pan:0) {SaffireWire.replace(&matrix,at:cell.offset,mask:.max,value:UInt32(cell.value))}
            let console=SaffireSnapshotConsole(layout:layout,matrix:matrix,muted:["0:2"],solo:[],mutedMixes:[],master:[0:-1.5])
            var fx:SaffireEffectsSession?=nil
            if id==8 {fx=SaffireEffectsSession()}
            if id==6 {fx=SaffireEffectsSession();fx!.liquid[0].emulation=3;fx!.liquid[1].harmonics=7}
            let data=try SaffireSnapshotFile.encode(state:state,console:console,effects:fx,name:"Test & snapshot")
            let file=try SaffireSnapshotFile(data:data,modelID:id)
            if id==8 {
                var padded=state
                let first=SaffireWire.word(state.routes,4)
                for word:UInt32 in [0x20f0,0xb0f0,first] {padded.routes.append(SaffireWire.bytes(word))}
                SaffireWire.replace(&padded.routes,at:0,mask:.max,value:UInt32(state.routeCount+3))
                let exported=try SaffireSnapshotFile.encode(state:padded,console:console,effects:fx,name:"Padding")
                let reread=try SaffireSnapshotFile(data:exported,modelID:id)
                check(reread.routes==file.routes,"Off padding and identical duplicate routes must not break Save As")
                check(!reread.routes.contains{$0.destination==0xf0},"Off padding is not a physical route")
                var conflicting=state
                conflicting.routes.append(SaffireWire.bytes((first & 0xff)|0xb000))
                SaffireWire.replace(&conflicting.routes,at:0,mask:.max,value:UInt32(state.routeCount+1))
                rejects {_ = try SaffireSnapshotFile.encode(state:conflicting,console:console,effects:fx,name:"Conflict")}
            }

            check(file.format == (try SaffireSnapshotFormat.model(id)),"Model format")
            check(file.console.layout.channelNames[0]=="Guitar & <amp>","XML name escaping")
            check(file.console.layout.mixNames[0]=="Phones","Mix names")
            check(file.routes.first{$0.destination==0x40}?.source==0x20,"PFL must not be serialized")
            check(file.console.muted.contains("0:2"),"Mute retained")
            check(abs((file.console.master[0] ?? 99)+1.5)<0.0001,"Master gain")
            check(abs(Int(SaffireWire.word(file.console.matrix,4)&0xffff)-16384)<=1,"Centered native gain must round-trip via original pan law")
            let second=try SaffireSnapshotFile.encode(state:state,console:file.console,effects:fx,name:"Again",template:data)
            let saved=try SaffireSnapshotFile(data:second,modelID:id)
            check(saved.console.matrix==file.console.matrix,"Unchanged imported mixer must be preserved")
            let duplicate=String(data:data,encoding:.utf8)!.replacingOccurrences(of:"numchans=\"18\"",with:"numchans=\"19\"")
            rejects {_ = try SaffireSnapshotFile(data:Data(duplicate.utf8),modelID:id)}
            rejects {_ = try SaffireSnapshotFile(data:data,modelID:id==7 ? 9:7)}
            rejects {_ = try SaffireSnapshotFile(data:Data("<!DOCTYPE x [<!ENTITY x SYSTEM 'file:///etc/passwd'>]>".utf8)+data,modelID:id)}
        }
        let dspBus=ASFWDriverConnector();dspBus.device.modelId=8
        dspBus.word(dspBus.ext+0x50,0x0a120001)
        let dspState=try dspBus.readSaffireMixer()
        check(dspState.caps.mixerOutputCount==10,"DSP includes the stereo reverb-send bus")
        let sends=[SaffireGainChange(output:8,input:0,value:8192),SaffireGainChange(output:9,input:1,value:4096)]
        _ = try dspBus.changeSaffireMixer(.matrix("sends",sends),guid:dspBus.device.guid,cached:dspState)
        let restored=try dspBus.changeSaffireMixer(.matrix("snapshot",sends),guid:dspBus.device.guid,cached:dspState,restoringSnapshot:true)
        check(restored.gain(output:8,input:0)==8192 && restored.gain(output:9,input:1)==4096,"Snapshot must restore both hidden DSP reverb send buses")
        // All original defaults and Koen's captured file can be checked locally
        // without redistributing vendor snapshots or personal files in Git.
        if let directory=ProcessInfo.processInfo.environment["SAFFIRE_MIXCONTROL_REFERENCES"] {
            for (id,name):(UInt32,String) in [(7,"Default.pro24"),(8,"Default.pro24d"),(9,"Default.pro14"),(18,"Default.pro26"),(5,"Default.pro40"),(222,"Default.pro40"),(6,"Default.ls56")] {
                let data=try Data(contentsOf:URL(fileURLWithPath:directory).appendingPathComponent(name))
                let file=try SaffireSnapshotFile(data:data,modelID:id)
                check(file.console.matrix.count==1156,"Original mixer decoded")
                if id==8 {check(file.effects?.vrmPositionUID==18257,"VRM uses v1list UID, not list fallback index")}
                print("Opened original \(name) for model \(id)")
            }
        }
        if let path=ProcessInfo.processInfo.environment["SAFFIRE_TEST_SNAPSHOT"] {
            let file=try SaffireSnapshotFile(data:Data(contentsOf:URL(fileURLWithPath:path)),modelID:7)
            check(file.console.layout.mixCountLimit==8,"Real Pro24 snapshot has eight buses")
            check(file.routes.count==42,"Real Pro24 routing")
        }
        print("MixControl snapshots passed \(checks) checks: original arithmetic oracle, model extensions, XML round-trip, names, routing, PFL exclusion and malformed/wrong-model rejection.")
    }
}
