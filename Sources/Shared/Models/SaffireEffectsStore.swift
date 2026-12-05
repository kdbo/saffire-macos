// Main-thread parameter projections; all device I/O remains on the mixer queue.
import Foundation
import Combine

final class SaffireEffectsStore: ObservableObject {
    @Published private(set) var revision=0
    @Published private(set) var gainReduction=[0.0,0.0]
    @Published private(set) var switchingMode:String?
    func setSwitchingMode(_ mode:String?) {switchingMode=mode;if mode != nil {setGainReduction([0,0])}}
    private(set) var session=SaffireEffectsSession()
    private(set) var ready=false
    private(set) var connected=false
    private(set) var library:SaffireVRMLibrary?
    private(set) var message:String?
    private var guid:UInt64?
    private var adoptionKey:Data?
    var onEdit:((SaffireEffectsChange)->Bool)?
    var onReadRequested:(()->Void)?
    func readFromHardware() {adoptionKey=nil;onReadRequested?()}
    func clear() {switchingMode=nil;adoptionKey=nil;connected=false;ready=false;gainReduction=[0,0];revision += 1}
    func adopt(_ snapshot:SaffireMixerSnapshot) {
        guard let hardware=snapshot.effectsHardware else {clear();return}
        let wasConnected=connected && guid==snapshot.device.guid
        if guid != snapshot.device.guid {connected=false;session=Self.load(snapshot.device.guid) ?? SaffireEffectsSession();ready=false;adoptionKey=nil;guid=snapshot.device.guid}
        var key=Data()
        if hardware.modelID==8,hardware.raw.count>=0x5e0 {
            key.append(hardware.raw[0x70..<0x80]);key.append(hardware.raw[0x190..<0x5e0])
        } else {key=hardware.raw}
        let encoder=JSONEncoder();encoder.outputFormatting=[.sortedKeys]
        if let saved=hardware.savedParameters,let encoded=try? encoder.encode(saved) {key.append(encoded)}
        key.append(snapshot.global.sourceLocked ? 1:0)
        key.append(SaffireWire.bytes(snapshot.global.nominalRateIndex));key.append(SaffireWire.bytes(snapshot.global.clockRateIndex))
        guard adoptionKey != key else {return};adoptionKey=key
        let previousRate=session.rate
        if hardware.modelID==8 {
            let rateIndex=Int(snapshot.global.sourceLocked ? snapshot.global.nominalRateIndex:snapshot.global.clockRateIndex)
            let rates=[32000,44100,48000,88200,96000,176400,192000]
            let rate=rates.indices.contains(rateIndex) ? rates[rateIndex]:session.rate
            var currentHint=session;currentHint.rate=rate
            var savedHint=hardware.savedParameters;savedHint?.rate=rate
            let hint=savedHint ?? currentHint
            var unreadable="the current FX settings"
            let candidate=savedHint.flatMap {matches($0,hardware:hardware) ? $0:nil}
                ?? (matches(currentHint,hardware:hardware) ? currentHint:nil)
                ?? SaffireEffectsSnapshot.liveParameters(hardware,rate:rate,hint:hint,onFailure:{unreadable=$0})
            ready=candidate != nil
            if let candidate {session=candidate}
            message=ready ? nil:"Could not read \(unreadable) from the device. Read FX again to retry. Hardware settings have not been changed."
        } else {ready=true;message=nil}
        SaffireEffectsSnapshot.read(hardware,into:&session)
        let index=Int(snapshot.global.sourceLocked ? snapshot.global.nominalRateIndex:snapshot.global.clockRateIndex)
        let rates=[32000,44100,48000,88200,96000,176400,192000]
        if rates.indices.contains(index) {session.rate=rates[index]}
        connected=hardware.running
        resolveVRMNames()
        if hardware.modelID==8,session.dspMode=="VRM" {message=nil}
        if wasConnected,hardware.modelID==8,session.dspMode=="VRM",previousRate != session.rate {
            if library != nil {
                let expected=session
                DispatchQueue.main.async { [weak self] in
                    guard let self,self.connected,self.session==expected else {return}
                    var previous=expected;previous.rate=previousRate
                    self.submit(previous:previous,current:expected)
                }
            } else {message="Reload the VRM library to apply this listening scene at the new sample rate."}
        }
        if ready,let guid,let data=try? JSONEncoder().encode(session) {UserDefaults.standard.set(data,forKey:"Saffire.Effects.\(guid)")}
        revision += 1
    }
    private static func load(_ guid:UInt64)->SaffireEffectsSession? {
        guard let data=UserDefaults.standard.data(forKey:"Saffire.Effects.\(guid)") else {return nil}
        return try? JSONDecoder().decode(SaffireEffectsSession.self,from:data)
    }
    private func matches(_ candidate:SaffireEffectsSession,hardware:SaffireEffectsHardware)->Bool {
        var target=candidate;target.dspMode="FX"
        guard let plan=try? SaffireEffectsCodec.plan(.init(previous:target,current:target,forceFX:true),hardware:hardware) else {return false}
        for action in plan {
            if case .write(let offset,let data)=action {
                guard offset+data.count<=hardware.raw.count else {return false}
                for i in stride(from:0,to:data.count,by:4) {
                    let a=Float(bitPattern:SaffireWire.word(data,i)),b=Float(bitPattern:hardware.word(offset+i))
                    if !b.isFinite || abs(a-b)>max(0.00001,abs(a)*0.00001) {return false}
                }
            }
        }
        return true
    }
    func update(_ edit:(inout SaffireEffectsSession)->Void) {
        let previous=session;var next=session;edit(&next)
        guard next != previous else {return}
        submit(previous:previous,current:next)
    }
    private func submit(previous:SaffireEffectsSession,current:SaffireEffectsSession,force:Bool=false,forceVRM:Bool=false) {
        guard connected || force else {return}
        let change=SaffireEffectsChange(previous:previous,current:current,forceFX:force,forceVRM:forceVRM,library:library)
        if onEdit?(change)==true {session=current;message=nil;revision += 1}
    }
    func dsp(_ index:Int,_ edit:(inout SaffireChannelEffects)->Void) {
        guard ready else {return}
        update {edit(&$0.dsp[index]);if $0.dspLink {$0.dsp[1]=$0.dsp[0]}}
    }
    func setInputMode(_ mode:String,channel:Int) {update {$0.inputModes[channel]=mode}}
    func selectMode(_ mode:String) {
        if mode=="VRM",library==nil {loadBundledLibrary()}
        guard mode != "VRM" || library != nil else {return}
        if mode=="VRM",let library,library.scene(session)==nil,let first=library.scenes.first {selectScene(first)}
        else {update {$0.dspMode=mode}}
    }
    // Starting an idle FX program must not require factory settings. The
    // existing cold-start transaction stages the verified live controls.
    func activateFX() {
        guard ready,session.dspMode=="FX",!connected else {return}
        submit(previous:session,current:session,force:true)
    }
    func loadBundledLibrary(resources:URL?=Bundle.main.resourceURL) {
        guard library==nil else {return}
        do {installLibrary(try SaffireVRMLibrary.bundled(resources:resources))}
        catch {message=error.localizedDescription;revision += 1}
    }
    // Explicit source injection supports offline fixtures and developer tools.
    func loadLibrary(_ url:URL) {
        do {installLibrary(try SaffireVRMLibrary(directory:url))}
        catch {message=error.localizedDescription;revision += 1}
    }
    private func installLibrary(_ imported:SaffireVRMLibrary) {
        library=imported
        resolveVRMNames()
        if session.dspMode=="VRM" {message=nil}
        revision += 1
    }
    private func resolveVRMNames() {
        guard let scene=library?.scene(session) else {return}
        session.room=scene.room;session.speaker=scene.speaker
    }
    func selectRoom(_ room:UInt32) {
        guard let scene=library?.selecting(room:room,speaker:session.vrmSpeakerUID,position:session.vrmPositionUID) else {return}
        selectScene(scene)
    }
    func selectSpeaker(_ speaker:UInt32) {
        guard let library,let room=library.scene(session)?.roomUID ?? library.rooms.first?.id,
              library.speakers(room:room).contains(where:{$0.id==speaker}),
              let scene=library.selecting(room:room,speaker:speaker,position:session.vrmPositionUID) else {return}
        selectScene(scene)
    }
    func selectScene(_ scene:SaffireVRMScene) {
        guard library?.scenes.contains(scene)==true else {return}
        var next=session
        next.vrmRoomUID=scene.roomUID;next.vrmSpeakerUID=scene.speakerUID;next.vrmPositionUID=scene.positionUID
        next.room=scene.room;next.speaker=scene.speaker;next.dspMode="VRM"
        // Device IDs describe metadata, not proof that these DAT bytes are active.
        submit(previous:session,current:next,forceVRM:true)
    }
    func setGainReduction(_ values:[Double]) {if gainReduction != values {gainReduction=values}}
}
