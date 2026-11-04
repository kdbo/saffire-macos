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
            io.word(app+0x78,0)
            let disabled=try io.readSaffireGainReduction(after);assert(disabled==[0,0])
            var invalid=state;invalid.dsp[0].q[0]=Double.nan
            let count=io.writes.count
            fails {_ = try io.changeSaffireEffects(.init(previous:state,current:invalid,forceFX:true),snapshot:after)}
            assert(io.writes.count==count)
            invalid=state;invalid.rate=rate==1 ? 48000:44100
            fails {_ = try io.changeSaffireEffects(.init(previous:state,current:invalid,forceFX:true),snapshot:after)}
            assert(io.writes.count==count)
        }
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
        let replay=stopped.writes.filter{$0.0==stoppedApp+0x5ec}.map {SaffireWire.word($0.1,0)}
        assert(replay==[0x20,0xb,0xe,0x11,0x14,0x17,8,0x1a,5])
        let bad=device(8);bad.corruptReadback=true
        let b=try bad.readSaffireMixer()
        fails {_ = try bad.changeSaffireEffects(.init(previous:p,current:p,forceFX:true),snapshot:b)}
        assert(bad.writes.count==1)
        print("DSP transactions passed: four rates, eight banks, notices, zero values, readback, Liquid lane order and source transition, invalid-state preflight and bus-reset cancellation.")
    }
}
