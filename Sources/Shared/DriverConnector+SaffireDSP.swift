// Model-specific DSP operations use the same connector, GUID/generation checks
// and serial mixer queue as ordinary routing/fader transactions.
import Foundation
import OSLog
import CryptoKit

private let saffireDSPLogger=Logger(subsystem:"be.kdbo.saffire",category:"DSP")
// Numbers VRM requests so audible artefacts can be matched to one attempt.
private var saffireVRMAttempts=0

extension ASFWDriverConnector {
    func readSaffireEffects(_ state:SaffireMixerSnapshot) throws -> SaffireEffectsHardware? {
        guard [6,8].contains(state.device.modelId) else {return nil}
        let length=state.device.modelId==8 ? 0x5ec:0x2c8
        var raw=Data()
        for offset in stride(from:0,to:length,by:512) {
            raw.append(try saffireEffectsRead(state,offset:offset,count:min(512,length-offset)))
        }
        var result=SaffireEffectsHardware(modelID:state.device.modelId,raw:raw)
        if state.device.modelId==8,let application=state.sections["application"],application.byteSize>=0x5fc {
            let header=try saffireEffectsRead(state,offset:0x5f0,count:12)
            if SaffireWire.word(header,0)==0xdecade {
                let count=Int(SaffireWire.word(header,4)),aligned=((count+3)/4)*4
                if count>0,count<=4084,0x5fc+aligned<=application.byteSize {
                    var blob=header
                    for offset in stride(from:0,to:aligned,by:512) {blob.append(try saffireEffectsRead(state,offset:0x5fc+offset,count:min(512,aligned-offset)))}
                    result.savedParameters=try? SaffireEffectsSnapshot.parameters(from:SaffireEffectsSnapshot.xml(from:blob))
                }
            }
        }
        return result
    }
    // Knob edits reuse the generation-pinned coefficient cache. Refresh layout,
    // clock and live DSP flags, without reading mixer matrices or saved XML.
    private func saffireFXContext(_ snapshot:SaffireMixerSnapshot) throws -> SaffireMixerSnapshot {
        let data=try saffireRead(snapshot.device,offset:0,count:72)
        guard let table=DiceSectionTable.decode(data,names:DiceSectionTable.extensionNames),
              table.names==snapshot.sections.names,
              table.sections.count==snapshot.sections.sections.count,
              zip(table.sections,snapshot.sections.sections).allSatisfy({pair in
                  pair.0.offsetQuadlets==pair.1.offsetQuadlets && pair.0.sizeQuadlets==pair.1.sizeQuadlets
              }),var hardware=snapshot.effectsHardware,hardware.modelID==8,hardware.raw.count==0x5ec else {
            throw SaffireDSPError.invalid("DSP layout changed. Refresh before retrying.")
        }
        var result=snapshot
        try saffireEffectsCheckClock(snapshot)
        hardware.raw.replaceSubrange(0x70..<0x80,with:try saffireEffectsRead(snapshot,offset:0x70,count:16))
        result.effectsHardware=hardware
        return result
    }
    func changeSaffireEffects(_ change:SaffireEffectsChange,snapshot:SaffireMixerSnapshot) throws -> SaffireMixerSnapshot {
        let candidate=snapshot.device.modelId==8 && !change.forceFX &&
            change.previous.dspMode=="FX" && change.current.dspMode=="FX" &&
            snapshot.effectsHardware?.mode=="FX"
        var fresh=try candidate ? saffireFXContext(snapshot):readSaffireMixer(guid:snapshot.device.guid)
        let interactive=candidate && fresh.effectsHardware?.mode=="FX" &&
            fresh.effectsHardware?.running==true && fresh.effectsHardware?.busy==false
        if candidate && !interactive {fresh=try readSaffireMixer(guid:snapshot.device.guid)}
        guard fresh.device.generation==snapshot.device.generation,let hardware=fresh.effectsHardware,
              let application=fresh.sections["application"],let bank=fresh.rateBank,bank==snapshot.rateBank else {
            throw SaffireDSPError.invalid("The DSP connection or sample rate changed. Refresh before retrying.")
        }
        guard hardware.running || change.forceFX else {throw SaffireDSPError.invalid("The device DSP is not running.")}
        if fresh.device.modelId==8 {
            let rateIndex=fresh.global.sourceLocked ? fresh.global.nominalRateIndex:fresh.global.clockRateIndex
            let actual=Int(DiceClockRate.name(rateIndex))
            guard fresh.global.sourceLocked,actual==change.current.rate else {throw SaffireDSPError.invalid("DSP sample rate changed. Refresh before retrying.")}
        }
        let actions=try SaffireEffectsCodec.plan(change,hardware:hardware)
        // Per-attempt timeline: step@milliseconds since the request.
        let vrm=change.current.dspMode=="VRM"
        let vrmStart=Date()
        var vrmSteps:[String]=[]
        func vrmStep(_ step:String) {if vrm {vrmSteps.append("\(step)@\(Int(Date().timeIntervalSince(vrmStart)*1000))")}}
        if vrm {
            saffireVRMAttempts += 1
            let scene="room=\(change.current.vrmRoomUID ?? 0) speaker=\(change.current.vrmSpeakerUID ?? 0) position=\(change.current.vrmPositionUID ?? 0) rate=\(change.current.rate)"
            let before="mode=\(hardware.mode) status=0x\(String(hardware.word(0x74),radix:16)) bypass=\(hardware.word(0x7c))"
            saffireDSPLogger.notice("VRM request #\(saffireVRMAttempts,privacy:.public) \(scene,privacy:.public) before \(before,privacy:.public)")
        }
        // Validate the complete plan before any register or mode is changed.
        for action in actions {
            switch action {
            case .write(let offset,let bytes):
                guard offset>=0,!bytes.isEmpty,bytes.count.isMultiple(of:4),offset<=application.byteSize,bytes.count<=application.byteSize-offset else {throw SaffireDSPError.invalid("The advertised application space cannot hold this DSP block.")}
            case .patch(let offset,_,_):
                guard offset>=0,offset+4<=application.byteSize else {throw SaffireDSPError.invalid("DSP register exceeds application space.")}
            case .notice:
                guard let model=SaffireHardwareModel.find(fresh.device.modelId),model.noticeOffset+4<=application.byteSize else {throw SaffireDSPError.invalid("DSP mailbox exceeds application space.")}
            default:break
            }
        }
        // A DSP reboot (FX/VRM switch or cold FX start) routes the outputs
        // through a program that is still starting; its first samples are
        // noise. Keep the outputs muted, and fed from Off while the program
        // reboots, until the reloaded program is verified.
        let reboots=fresh.device.modelId==8 && actions.contains {if case .notice(0x20)=$0 {return true};return false}
        var coefficientRoutes:[SaffireRouteChange]=[]
        var reconnectRoutes:[SaffireRouteChange]=[]
        if fresh.device.modelId==8 {
            coefficientRoutes=try SaffireDSPRouting.changes(fresh,bank:bank,from:hardware.mode,to:change.current.dspMode)
            if reboots {
                (coefficientRoutes,reconnectRoutes)=SaffireDSPRouting.disconnectingOutputs(fresh,bank:bank,plan:coefficientRoutes)
            }
            if !coefficientRoutes.isEmpty {
                var preflight=fresh
                try preflight.preview(.routes(coefficientRoutes),restoringSnapshot:true)
                if !reconnectRoutes.isEmpty {try preflight.preview(.routes(reconnectRoutes),restoringSnapshot:true)}
            }
        }
        let silence=reboots ? try silenceSaffireOutputs(&fresh):nil
        do {
            var verifiedHardware=hardware
            try saffireEffectsWaitMailbox(fresh)
            try saffireEffectsWaitIdle(fresh)
            if !coefficientRoutes.isEmpty {
                let routed=try changeSaffireMixer(.routes(coefficientRoutes),guid:fresh.device.guid,cached:fresh,restoringSnapshot:true)
                try saffireEffectsCheckClock(fresh)
                guard routed.device.generation==snapshot.device.generation,routed.rateBank==bank else {
                    throw SaffireDSPError.invalid("The connection changed while preparing the DSP routing.")
                }
                fresh=routed
                let routeSummary=coefficientRoutes.map {"0x\(String($0.destination,radix:16))<-0x\(String($0.source,radix:16))"}.joined(separator:" ")
                saffireDSPLogger.notice("DSP mode routing verified: \(routeSummary,privacy:.public)")
            }
            // Cold FX initialization stages coefficients before boot, then the
            // plan replays its notifications once the DSP reports running.
            var awaitingInitialBoot=change.forceFX && !hardware.running
            for action in actions {
                try saffireEffectsCheckClock(fresh)
                switch action {
                case .write(let offset,let bytes):
                    if change.current.dspMode=="VRM",bytes.count>4096 {
                        let summary="offset=0x\(String(offset,radix:16)) bytes=\(bytes.count) sha256=\(SHA256.hash(data:bytes).map {String(format:"%02x",$0)}.joined())"
                        saffireDSPLogger.notice("VRM coefficient transfer \(summary,privacy:.public)")
                    }
                    for start in stride(from:0,to:bytes.count,by:512) {
                        if !interactive {try saffireEffectsCheckClock(fresh)}
                        let block=Data(bytes[start..<min(start+512,bytes.count)])
                        try saffireWrite(fresh,section:"application",offset:offset+start,data:block,quadlet:block.count==4)
                        let readback=try saffireEffectsRead(fresh,offset:offset+start,count:block.count)
                        guard readback==block else {throw SaffireDSPError.invalid("DSP coefficient readback mismatch; pending changes were cancelled.")}
                        if interactive {
                            verifiedHardware.raw.replaceSubrange(offset+start..<offset+start+block.count,with:readback)
                        }
                    }
                    if bytes.count>4096 {vrmStep("coef-0x\(String(offset,radix:16))")}
                case .patch(let offset,let mask,let value):
                    let old=try saffireEffectsRead(fresh,offset:offset,count:4)
                    let desired=(SaffireWire.word(old,0) & ~mask) | (value & mask)
                    try saffireWrite(fresh,section:"application",offset:offset,data:SaffireWire.bytes(desired),quadlet:true)
                    let readback=try saffireEffectsRead(fresh,offset:offset,count:4)
                    guard (SaffireWire.word(readback,0) & mask)==(desired & mask) else {throw SaffireDSPError.invalid("DSP control readback mismatch.")}
                    if interactive {verifiedHardware.raw.replaceSubrange(offset..<offset+4,with:readback)}
                case .notice(let value):
                    if awaitingInitialBoot && value != 0x1c && value != 0x20 {continue}
                    try saffireEffectsNotice(fresh,value:value,requireRunning:value != 0x1c && value != 0x20)
                    vrmStep("ack-0x\(String(value,radix:16))")
                case .waitRunning(let mode):
                    // Original MixControl waits 100 ms before trusting post-reboot status.
                    Thread.sleep(forTimeInterval:0.1)
                    let deadline=Date().addingTimeInterval(15)
                    var ready=false
                    while Date()<deadline {
                        let data=try saffireEffectsRead(fresh,offset:0x70,count:8)
                        if SaffireWire.word(data,0)&1 == (mode=="VRM" ? 1:0),SaffireWire.word(data,4)&3 == 1 {ready=true;break}
                        Thread.sleep(forTimeInterval:0.02)
                    }
                    guard ready else {throw SaffireDSPError.invalid("DSP mode did not become ready within fifteen seconds.")}
                vrmStep("running")
                    // MixControl also waits 100 ms after DSP_REBOOT before its next
                    // command; the program can report running before it handles one.
                    Thread.sleep(forTimeInterval:0.1)
                    awaitingInitialBoot=false
                }
            }
            if interactive {
                // A cleared mailbox can precede the DSP finishing its work. Avoid
                // publishing a transient busy status as a failed knob transaction.
                try saffireEffectsWaitIdle(fresh)
                try saffireEffectsCheckClock(fresh)
                let status=try saffireEffectsRead(fresh,offset:0x70,count:16)
                verifiedHardware.raw.replaceSubrange(0x70..<0x80,with:status)
                guard verifiedHardware.mode=="FX",verifiedHardware.running,!verifiedHardware.busy else {
                    throw SaffireDSPError.invalid("DSP mode changed during the edit. Refresh before retrying.")
                }
                verifiedHardware.savedParameters=change.current
                fresh.effectsHardware=verifiedHardware
                return fresh
            }
            if !reconnectRoutes.isEmpty {try reconnectSaffireOutputs(reconnectRoutes,&fresh)}
            if let silence {try restoreSaffireOutputs(silence,&fresh)}
        } catch {
            if let silence {
                do {
                    if !reconnectRoutes.isEmpty {try reconnectSaffireOutputs(reconnectRoutes,&fresh)}
                    try restoreSaffireOutputs(silence,&fresh)
                }
                catch {saffireDSPLogger.error("DSP reboot failed; outputs stay muted: \(error.localizedDescription,privacy:.public)")}
            }
            throw error
        }
        var result=try readSaffireMixer(guid:fresh.device.guid)
        guard let actual=result.effectsHardware,actual.running,actual.mode==change.current.dspMode else {
            throw SaffireDSPError.invalid("The requested DSP program is not running. Refresh before retrying.")
        }
        if change.current.dspMode=="VRM" {
            let actualState="mode=\(actual.mode) status=0x\(String(actual.word(0x74),radix:16)) room=\(actual.word(0x5d0)) speaker=\(actual.word(0x5d8)) position=\(actual.word(0x5d4))"
            saffireDSPLogger.notice("VRM transfer completed \(actualState,privacy:.public)")
            let timeline=vrmSteps.joined(separator:" ")
            saffireDSPLogger.notice("VRM request #\(saffireVRMAttempts,privacy:.public) timeline \(timeline,privacy:.public) total@\(Int(Date().timeIntervalSince(vrmStart)*1000),privacy:.public)")
        }
        result.effectsHardware?.savedParameters=change.current
        return result
    }
    func saveSaffireEffectsToDevice(_ snapshot:SaffireMixerSnapshot,library:SaffireVRMLibrary?) throws {
        guard snapshot.device.modelId==8 else {return}
        let fresh=try readSaffireMixer(guid:snapshot.device.guid)
        guard fresh.device.generation==snapshot.device.generation else {throw SaffireDSPError.invalid("Connection changed before DSP save.")}
        guard let hardware=fresh.effectsHardware,hardware.mode=="VRM" else {return}
        var session=SaffireEffectsSession();SaffireEffectsSnapshot.read(hardware,into:&session)
        guard let library,let scene=library.scene(session) else {throw SaffireDSPError.invalid("Load the selected VRM library before saving VRM to hardware.")}
        try saffireEffectsWaitIdle(fresh)
        for family44 in [true,false] {
            let expected=try library.coefficients(scene:scene,family44:family44)
            let base=family44 ? 0x45f0:0x145f0
            for offset in stride(from:0,to:expected.count,by:512) {
                let count=min(512,expected.count-offset)
                guard try saffireEffectsRead(fresh,offset:base+offset,count:count)==Data(expected[offset..<offset+count]) else {throw SaffireDSPError.invalid("VRM coefficient banks differ from the selected scene; reselect it before saving.")}
            }
        }
        try saffireEffectsNotice(fresh,value:0x1e)
        // SendInSituCoefs 0x10003db54: allow the asynchronous store to start.
        Thread.sleep(forTimeInterval:0.1)
        try saffireEffectsWaitIdle(fresh)
    }
    func saffireEffectsRead(_ state:SaffireMixerSnapshot,offset:Int,count:Int) throws -> Data {
        guard let application=state.sections["application"],offset>=0,count>0,offset<=application.byteSize,count<=application.byteSize-offset else {throw SaffireDSPError.invalid("DSP read exceeds application space.")}
        return try saffireRead(state.device,offset:application.byteOffset+offset,count:count)
    }
    func saffireEffectsNotice(_ state:SaffireMixerSnapshot,value:UInt32,requireRunning:Bool=true) throws {
        guard let model=SaffireHardwareModel.find(state.device.modelId),[6,8].contains(model.id) else {throw SaffireDSPError.invalid("DSP notice is unavailable on this model.")}
        try saffireEffectsWaitMailbox(state)
        if model.id==8 {
            let status=try saffireEffectsRead(state,offset:0x74,count:4)
            if SaffireWire.word(status,0)&1==0 && requireRunning {
                throw SaffireDSPError.invalid("DSP is not running; the requested command was not sent.")
            }
        }
        try saffireEffectsWaitIdle(state)
        try saffireWrite(state,section:"application",offset:model.noticeOffset,data:SaffireWire.bytes(value),quadlet:true)
        let completed=Date().addingTimeInterval(value==0x20 ? 15:2)
        while true {
            let message=try saffireEffectsRead(state,offset:model.noticeOffset,count:4)
            if SaffireWire.word(message,0)==0 {
                if [0x1b,0x1c,0x20].contains(value) {saffireDSPLogger.notice("DSP command acknowledged: \(value,privacy:.public)")}
                return
            }
            guard Date()<completed else {throw SaffireDSPError.invalid("DSP command acknowledgement timed out; refresh before retrying.")}
            Thread.sleep(forTimeInterval:0.005)
        }
    }
    func saffireEffectsCheckClock(_ state:SaffireMixerSnapshot) throws {
        let current=try readSaffireClockStatus(state)
        guard current.sourceLocked==state.global.sourceLocked,
              current.nominalRateIndex==state.global.nominalRateIndex,
              current.clockRateIndex==state.global.clockRateIndex else {
            throw SaffireDSPError.invalid("Clock changed during DSP transfer. Pending changes were cancelled.")
        }
    }
    // Master mute silences the monitor-controlled outputs and the per-output
    // mute the independent ones. Only controls that were open are changed, so
    // restoring them returns the console to the user's settings.
    private struct SaffireRebootSilence {var masterMute=false;var channels:[Int]=[]}
    private func silenceSaffireOutputs(_ state:inout SaffireMixerSnapshot) throws -> SaffireRebootSilence {
        var silence=SaffireRebootSilence()
        do {
            if !state.outputs.mute {
                state=try changeSaffireMixer(.masterMute(true),guid:state.device.guid,cached:state)
                silence.masterMute=true
            }
            for channel in 0..<state.outputs.channelCount where !state.outputs.muted(channel) {
                try saffireEffectsWaitMailbox(state)
                state=try changeSaffireMixer(.mute(channel,true),guid:state.device.guid,cached:state)
                silence.channels.append(channel)
            }
            try saffireEffectsWaitMailbox(state)
        } catch {
            try? restoreSaffireOutputs(silence,&state)
            throw error
        }
        saffireDSPLogger.notice("DSP reboot: outputs muted master=\(silence.masterMute,privacy:.public) channels=\(silence.channels,privacy:.public)")
        return silence
    }
    private func reconnectSaffireOutputs(_ routes:[SaffireRouteChange],_ state:inout SaffireMixerSnapshot) throws {
        try saffireEffectsWaitMailbox(state)
        state=try changeSaffireMixer(.routes(routes),guid:state.device.guid,cached:state,restoringSnapshot:true)
        let summary=routes.map {"0x\(String($0.destination,radix:16))<-0x\(String($0.source,radix:16))"}.joined(separator:" ")
        saffireDSPLogger.notice("DSP reboot: outputs reconnected \(summary,privacy:.public)")
    }
    private func restoreSaffireOutputs(_ silence:SaffireRebootSilence,_ state:inout SaffireMixerSnapshot) throws {
        try saffireEffectsWaitIdle(state)
        // The bypass notice is acknowledged before the program applies it.
        Thread.sleep(forTimeInterval:0.05)
        for channel in silence.channels {
            try saffireEffectsWaitMailbox(state)
            state=try changeSaffireMixer(.mute(channel,false),guid:state.device.guid,cached:state)
        }
        if silence.masterMute {
            try saffireEffectsWaitMailbox(state)
            state=try changeSaffireMixer(.masterMute(false),guid:state.device.guid,cached:state)
        }
        try saffireEffectsWaitMailbox(state)
        saffireDSPLogger.notice("DSP reboot: outputs restored")
    }
    func saffireEffectsWaitMailbox(_ state:SaffireMixerSnapshot) throws {
        guard let model=SaffireHardwareModel.find(state.device.modelId) else {throw SaffireDSPError.invalid("Unsupported DSP model.")}
        let deadline=Date().addingTimeInterval(2)
        while SaffireWire.word(try saffireEffectsRead(state,offset:model.noticeOffset,count:4),0) != 0 {
            guard Date()<deadline else {throw SaffireDSPError.invalid("DSP command mailbox is busy.")}
            Thread.sleep(forTimeInterval:0.005)
        }
    }
    func saffireEffectsWaitIdle(_ state:SaffireMixerSnapshot) throws {
        guard state.device.modelId==8 else {return}
        let deadline=Date().addingTimeInterval(7)
        while SaffireWire.word(try saffireEffectsRead(state,offset:0x74,count:4),0)&2 != 0 {
            guard Date()<deadline else {throw SaffireDSPError.invalid("DSP is still busy; no settings were changed.")}
            Thread.sleep(forTimeInterval:0.02)
        }
    }
    func readSaffireGainReduction(_ state:SaffireMixerSnapshot) throws -> [Double] {
        guard state.device.modelId==8 else {return [0,0]}
        // Mode, status and compressor flags in one read. The meter timer runs
        // this 20 times a second; without an active compressor the result is
        // zero, so the latch handshake below is skipped.
        let status=try saffireEffectsRead(state,offset:0x70,count:12)
        guard SaffireWire.word(status,0)&1==0,SaffireWire.word(status,4)&3==1 else {return [0,0]}
        let flags=SaffireWire.word(status,8)
        guard flags & (2 | 2<<16) != 0 else {return [0,0]}
        // Original getFxMeters reads the previous packed result, requests the
        // next latch with 0x1d, then extracts the two six-bit GR indications.
        let packed=try saffireEffectsRead(state,offset:0x5e4,count:4)
        try saffireEffectsNotice(state,value:0x1d)
        let value=SaffireWire.word(packed,0)
        return [flags & 2 != 0 ? Double((value>>2)&0x3f):0,flags & (2<<16) != 0 ? Double((value>>18)&0x3f):0]
    }
}
