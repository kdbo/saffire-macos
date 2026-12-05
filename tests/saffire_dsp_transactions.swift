import Foundation
@main struct DSPTransactions {
    static func fails(_ work:() throws->Void) {do {try work();fatalError("Expected failure")} catch {}}
    static func device(_ model:UInt32)->ASFWDriverConnector {
        let io=ASFWDriverConnector();io.device.modelId=model
        io.word(io.ext+8*8+4,0x20000/4)
        let app=io.ext+0x6d64
        io.word(app+(model==8 ? 0x74:0x274),1)
        io.onWrite={address,data in
            if address==app+(model==8 ? 0x5ec:0x2c8) {io.word(address,0)}
        }
        return io
    }
    static func main() throws {
        for rate in [1,2,3,4] {
            let io=device(8),app=io.ext+0x6d64
            io.word(DiceWire.generalBase+40+0x54,UInt32(rate<<8|1))
            let before=try io.readSaffireMixer()
            var state=SaffireEffectsSession();state.rate=[0,44100,48000,88200,96000][rate]
            let change=SaffireEffectsChange(previous:state,current:state,forceFX:true)
            let after=try io.changeSaffireMixer(.effects(change),guid:io.device.guid,cached:before)
            assert(after.effectsHardware != nil)
            let flags=SaffireWire.word(io.readDiceBlock(node:0xffc1,base:app,offset:0x78,length:4)!,0)
            assert(flags&0x01070007==0x00030003)
            for bank in 0..<4 {for channel in 0..<2 {
                let base=app+UInt64((0x64+bank*0x44+channel*0x22)*4)
                assert(io.writes.contains {$0.0==base && $0.1.count==24})
                let zeroGain=base+24
                assert(io.writes.contains {$0.0==zeroGain && $0.1==Data([0x3f,0x80,0,0,0x3f,0x80,0,0])})
            }}
            let notices=io.writes.filter{$0.0==app+0x5ec}.map{SaffireWire.word($0.1,0)}
            assert(notices==[9,12,15,18,21,6,10,13,16,19,22,7,26,5])
            assert(!notices.contains(0x1e),"Audition must not store flash")
            io.word(app+0x5e4,(12<<2)|(23<<18))
            let reduction=try io.readSaffireGainReduction(after);assert(reduction==[12,23])
            assert(io.writes.last!.0==app+0x5ec && SaffireWire.word(io.writes.last!.1,0)==0x1d,"An active compressor latches the next reading")
            io.word(app+0x78,0)
            let latched=io.writes.count
            let disabled=try io.readSaffireGainReduction(after);assert(disabled==[0,0])
            assert(io.writes.count==latched,"Without an active compressor the meter tick sends no DSP notice")
            var invalid=state;invalid.dsp[0].q[0]=Double.nan
            let count=io.writes.count
            fails {_ = try io.changeSaffireEffects(.init(previous:state,current:invalid,forceFX:true),snapshot:after)}
            assert(io.writes.count==count)
            invalid=state;invalid.rate=rate==1 ? 48000:44100
            fails {_ = try io.changeSaffireEffects(.init(previous:state,current:invalid,forceFX:true),snapshot:after)}
            assert(io.writes.count==count)
        }
        // Interactive FX edits must not reread the mixer, all DSP banks or XML.
        // Each written coefficient bank still requires exact hardware readback.
        for rate in [1,2,3,4] {
            let io=device(8),app=io.ext+0x6d64
            io.word(DiceWire.generalBase+40+0x54,UInt32(rate<<8|1))
            var previous=SaffireEffectsSession();previous.rate=[0,44100,48000,88200,96000][rate]
            var baseline=try io.readSaffireMixer()
            baseline=try io.changeSaffireEffects(.init(previous:previous,current:previous,forceFX:true),snapshot:baseline)
            var current=previous;current.dsp[0].eqOutput=6
            var reads:[(UInt64,Int)]=[]
            io.onRead={reads.append(($0,$1))}
            let written=io.writes.count
            let result=try io.changeSaffireEffects(.init(previous:previous,current:current),snapshot:baseline)
            let mixer=baseline.sections["mixer"]!
            assert(!reads.contains {$0.0>=io.ext+UInt64(mixer.byteOffset) && $0.0<io.ext+UInt64(mixer.byteOffset+mixer.byteSize)},"FX knob must not reread mixer coefficients")
            assert(!reads.contains {$0.0>=app && $0.1>=512},"FX knob must not reread bulk DSP data or saved XML")
            assert(io.writes.count-written==5,"EQ gain writes four coefficient banks and one notice")
            assert(result.effectsHardware!.savedParameters==current)
            for bank in 0..<4 {
                let offset=(0x6a+bank*0x44)*4
                assert(reads.contains {$0.0==app+UInt64(offset) && $0.1==8},"Each affected bank must be read back")
                assert(abs(Float(bitPattern:result.effectsHardware!.word(offset+4))-powf(10,6/20))<0.00001)
            }
            print("Interactive FX rate \(current.rate): \(reads.count) targeted reads, \(reads.reduce(0){$0+$1.1}) bytes")
            io.onRead=nil
            let completedWrites=io.writes.count
            io.word(DiceWire.generalBase+40+0x54,UInt32((rate==1 ? 2:1)<<8|1))
            fails {_ = try io.changeSaffireEffects(.init(previous:current,current:previous),snapshot:result)}
            assert(io.writes.count==completedWrites,"Changed clock must reject the fast path before writing")
        }
        let interactiveReset=device(8)
        var ready=try interactiveReset.readSaffireMixer()
        let defaults=SaffireEffectsSession()
        ready=try interactiveReset.changeSaffireEffects(.init(previous:defaults,current:defaults,forceFX:true),snapshot:ready)
        var adjusted=defaults;adjusted.dsp[0].bands[0]=6
        let beforeReset=interactiveReset.writes.count
        interactiveReset.resetAfterWrite=true
        fails {_ = try interactiveReset.changeSaffireEffects(.init(previous:defaults,current:adjusted),snapshot:ready)}
        assert(interactiveReset.writes.count==beforeReset+1,"Fast-path reset must cancel the remaining banks and notice")

        let interactiveBad=device(8)
        var badBaseline=try interactiveBad.readSaffireMixer()
        badBaseline=try interactiveBad.changeSaffireEffects(.init(previous:defaults,current:defaults,forceFX:true),snapshot:badBaseline)
        let beforeMismatch=interactiveBad.writes.count
        interactiveBad.corruptReadback=true
        fails {_ = try interactiveBad.changeSaffireEffects(.init(previous:defaults,current:adjusted),snapshot:badBaseline)}
        assert(interactiveBad.writes.count==beforeMismatch+1,"Fast path must stop at the first coefficient mismatch")

        let finishing=device(8),finishingApp=finishing.ext+0x6d64
        var finishingBaseline=try finishing.readSaffireMixer()
        finishingBaseline=try finishing.changeSaffireEffects(.init(previous:defaults,current:defaults,forceFX:true),snapshot:finishingBaseline)
        var notified=false,busyReads=0
        finishing.onWrite={address,_ in
            if address==finishingApp+0x5ec {finishing.word(address,0);finishing.word(finishingApp+0x74,3);notified=true}
        }
        finishing.onRead={address,count in
            if notified,address==finishingApp+0x74,count==4 {
                busyReads += 1
                if busyReads==2 {finishing.word(address,1)}
            }
        }
        let finished=try finishing.changeSaffireEffects(.init(previous:defaults,current:adjusted),snapshot:finishingBaseline)
        assert(busyReads>=2 && finished.effectsHardware!.running && !finished.effectsHardware!.busy,"Mailbox acknowledgement must still wait for transient DSP work to finish")

        let changedMode=device(8),changedApp=changedMode.ext+0x6d64
        var modeBaseline=try changedMode.readSaffireMixer()
        modeBaseline=try changedMode.changeSaffireEffects(.init(previous:defaults,current:defaults,forceFX:true),snapshot:modeBaseline)
        changedMode.onWrite={address,_ in
            if address==changedApp+0x5ec {changedMode.word(address,0);changedMode.word(changedApp+0x70,1)}
        }
        fails {_ = try changedMode.changeSaffireEffects(.init(previous:defaults,current:adjusted),snapshot:modeBaseline)}

        // PFL must not reintroduce a full mixer/DSP read around an FX edit.
        let pflIO=device(8),pflApp=pflIO.ext+0x6d64
        pflIO.word(pflApp+0x0c+0x30,3)
        let pflWords:[UInt32]=[0x42b0,0x43b1,0x2040,0x2141,0xb242,0xb343,
                               0xb444,0xb545,0x4220,0x4321,0x00f0,0xf0f0]
        pflIO.word(pflIO.ext+0xd24,UInt32(pflWords.count))
        for (index,word) in pflWords.enumerated() {pflIO.word(pflIO.ext+0xd28+UInt64(index*4),word)}
        var pflBaseline=try pflIO.readSaffireMixer()
        pflBaseline=try pflIO.changeSaffireEffects(.init(previous:defaults,current:defaults,forceFX:true),snapshot:pflBaseline)
        let pflDefaults=UserDefaults(suiteName:"Saffire.DSP.PFL.Test")!;pflDefaults.removePersistentDomain(forName:"Saffire.DSP.PFL.Test")
        let pflSession=SaffirePFLSession(defaults:pflDefaults)
        let audition=try pflSession.apply(.pfl([0]),connector:pflIO,snapshot:pflBaseline)
        var pflReads:[(UInt64,Int)]=[];pflIO.onRead={pflReads.append(($0,$1))}
        let adjustedPFL=try pflSession.apply(.effects(.init(previous:defaults,current:adjusted)),connector:pflIO,snapshot:audition)
        assert(adjustedPFL.pflInputs==[0] && adjustedPFL.routes==audition.routes)
        let pflMixer=audition.sections["mixer"]!
        assert(!pflReads.contains {$0.0>=pflIO.ext+UInt64(pflMixer.byteOffset) && $0.0<pflIO.ext+UInt64(pflMixer.byteOffset+pflMixer.byteSize)})
        assert(!pflReads.contains {$0.0>=pflApp && $0.1>=512})
        pflIO.onRead=nil
        let pflRestored=try pflSession.apply(.pfl(nil),connector:pflIO,snapshot:adjustedPFL)
        assert(pflRestored.routes==pflBaseline.routes && pflRestored.pflInputs==nil)
        pflDefaults.removePersistentDomain(forName:"Saffire.DSP.PFL.Test")

        let liquid=device(6),app=liquid.ext+0x6d64
        liquid.word(app+0x2b4,0x01010101);liquid.word(app+0x2b8,0x01010101)
        var old=SaffireEffectsSession();old.liquid[0].emulation=7;old.liquid[0].harmonics=9
        var new=old;new.inputModes[0]="Line";new.inputModes[2]="Inst";new.liquid[0].phase=true
        var snapshot=try liquid.readSaffireMixer()
        snapshot=try liquid.changeSaffireEffects(.init(previous:old,current:new),snapshot:snapshot)
        assert(snapshot.effectsHardware!.word(0x2b4)==0x01020100,"Source lanes are little-byte-first within BE quadlets")
        assert(snapshot.effectsHardware!.word(0x278)==0 && snapshot.effectsHardware!.word(0x280)==0)
        assert(snapshot.effectsHardware!.word(0x288)==1)
        let controls=liquid.writes.filter{$0.0==app+0x2c8}.map {SaffireWire.word($0.1,0)}
        assert(controls==[11,11,8,6,10])
        old=new;new.inputModes[0]="Mic"
        snapshot=try liquid.changeSaffireEffects(.init(previous:old,current:new),snapshot:snapshot)
        assert(snapshot.effectsHardware!.word(0x278)==7 && snapshot.effectsHardware!.word(0x280)==9)
        let count=liquid.writes.count
        old=new;new.inputModes[4]="Inst"
        fails {_ = try liquid.changeSaffireEffects(.init(previous:old,current:new),snapshot:snapshot)}
        assert(liquid.writes.count==count)
        let reset=device(8);reset.resetAfterWrite=true
        let s=try reset.readSaffireMixer(),p=SaffireEffectsSession()
        fails {_ = try reset.changeSaffireEffects(.init(previous:p,current:p,forceFX:true),snapshot:s)}
        assert(reset.writes.count==1,"Bus reset must cancel remaining coefficients and notices")
        let moving=device(8)
        moving.onWrite={_,_ in moving.word(DiceWire.generalBase+40+0x54,0x101)}
        let movingState=try moving.readSaffireMixer()
        fails {_ = try moving.changeSaffireEffects(.init(previous:p,current:p,forceFX:true),snapshot:movingState)}
        assert(moving.writes.count==1,"Same-bank sample rate change must cancel before any DSP notice")
        let stopped=device(8),stoppedApp=stopped.ext+0x6d64
        stopped.word(stoppedApp+0x74,0)
        stopped.onWrite={address,data in
            if address==stoppedApp+0x5ec {
                if SaffireWire.word(data,0)==0x20 {stopped.word(stoppedApp+0x74,1)}
                stopped.word(address,0)
            }
        }
        let asleep=try stopped.readSaffireMixer()
        let awake=try stopped.changeSaffireEffects(.init(previous:p,current:p,forceFX:true),snapshot:asleep)
        assert(awake.effectsHardware!.running)
        let allReplay=stopped.writes.filter{$0.0==stoppedApp+0x5ec}.map {SaffireWire.word($0.1,0)}
        let replay=allReplay.filter {$0>2}
        assert(replay==[0x20,0xb,0xe,0x11,0x14,0x17,8,0x1a,5])
        // Outputs (master notice 2, per-output notice 1) are muted before the
        // reboot and reopened after the replay, leaving the console as it was.
        assert(allReplay.prefix(7)==[2,1,1,1,1,1,1] && allReplay.suffix(7)==[1,1,1,1,1,1,2],"\(allReplay)")
        assert(awake.outputs.raw==asleep.outputs.raw)
        let bad=device(8);bad.corruptReadback=true
        let b=try bad.readSaffireMixer()
        fails {_ = try bad.changeSaffireEffects(.init(previous:p,current:p,forceFX:true),snapshot:b)}
        assert(bad.writes.count==1)
        print("DSP transactions passed: four rates, eight banks, notices, zero values, readback, Liquid lane order and source transition, invalid-state preflight and bus-reset cancellation.")
    }
}
