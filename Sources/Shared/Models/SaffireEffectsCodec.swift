// Wire plans derived from CPro24DSPUserDevice and CLS56UserDevice, original
// MixControl 3.9.3168. Quadlet indices are converted to byte offsets here.
import Foundation

enum SaffireEffectsCodec {
    static func floats(_ values:[Float]) throws -> Data {
        guard values.allSatisfy(\.isFinite) else {throw SaffireDSPError.invalid("Non-finite DSP coefficient.")}
        return values.reduce(into:Data()) { $0.append(SaffireWire.bytes($1.bitPattern)) }
    }
    static func plan(_ change:SaffireEffectsChange, hardware:SaffireEffectsHardware) throws -> [SaffireDSPAction] {
        if hardware.modelID==6 {return try liquid(change,hardware:hardware)}
        guard hardware.modelID==8 else {throw SaffireDSPError.invalid("This interface has no supported DSP controls.")}
        let old=change.previous,new=change.current
        guard old.dsp.count==2,new.dsp.count==2,new.liquid.count==2,new.inputModes.count==8,["FX","VRM"].contains(new.dspMode) else {throw SaffireDSPError.invalid("Invalid DSP state.")}
        guard [44100,48000,88200,96000].contains(new.rate) else {throw SaffireDSPError.invalid("DSP requires 44.1, 48, 88.2 or 96 kHz.")}
        let switching=hardware.mode != new.dspMode
        var actions:[SaffireDSPAction]=[]
        if switching {actions += [.patch(0x70,1,new.dspMode=="VRM" ? 1:0),.notice(0x1c)]}
        if new.dspMode=="VRM" {
            let selectionChanged = old.rate != new.rate || old.vrmRoomUID != new.vrmRoomUID || old.vrmSpeakerUID != new.vrmSpeakerUID || old.vrmPositionUID != new.vrmPositionUID
            func sceneLoad() throws -> [SaffireDSPAction] {
                guard let library=change.library,let scene=library.scene(new) else {throw SaffireDSPError.invalid("Load the original VRM library and select a valid scene first.")}
                // Both coefficient-family slots are staged. The active-family
                // notification comes after its data and identifier block.
                let family44=[44100,88200].contains(new.rate)
                let active=try library.coefficients(scene:scene,family44:family44)
                let alternate=try library.coefficients(scene:scene,family44:!family44)
                let activeOffset=family44 ? 0x45f0:0x145f0
                var ids=Data()
                for value in [scene.roomUID,scene.positionUID,scene.speakerUID,UInt32(new.rate)] {ids.append(SaffireWire.bytes(value))}
                // STORE_INSITU (0x1e) is issued by the explicit hardware-save
                // path; a scene audition must not implicitly wear flash.
                return [.write(0x5e0,SaffireWire.bytes(UInt32(active.count/2))),.write(activeOffset,active),
                        .write(0x5d0,ids),.notice(0x1b),.write(family44 ? 0x145f0:0x45f0,alternate)]
            }
            let bypass:[SaffireDSPAction]=[.write(0x7c,SaffireWire.bytes(new.vrmBypass ? 0:1)),.notice(5)]
            if switching {
                // MixControl's enableInSitu (0x10003e0cc) stages the scene and
                // bypass before DSP_REBOOT, so the VRM program boots with a valid
                // scene. The boot may still restore stored coefficients, so the
                // same load is activated again once the VRM program reports running.
                // Without both, VRM could run on no valid scene and produce noise
                // until the next scene selection.
                let load=try sceneLoad()
                actions += load+bypass+[.notice(0x20),.waitRunning("VRM")]+load+bypass
            } else {
                if selectionChanged || change.forceVRM {actions += try sceneLoad()}
                if old.vrmBypass != new.vrmBypass {actions += bypass}
            }
        } else {
            let force=change.forceFX
            for channel in 0..<2 {
                let a=old.dsp[channel],b=new.dsp[channel]
                guard a.frequencies.count==4,a.q.count==4,a.bands.count==4,a.pass.count==2,b.frequencies.count==4,b.q.count==4,b.bands.count==4,b.pass.count==2 else {throw SaffireDSPError.invalid("Invalid EQ band state.")}
                if force || a.eqInput != b.eqInput || a.eqOutput != b.eqOutput {
                    guard b.eqOutput.isFinite,(b.eqInput ?? 0).isFinite,(-36...36).contains(b.eqOutput),(-36...36).contains(b.eqInput ?? 0) else {throw SaffireDSPError.invalid("Invalid EQ gain.")}
                    let gains=try floats([powf(10,Float(b.eqInput ?? 0)/20),powf(10,Float(b.eqOutput)/20)])
                    for rate in 0..<4 {actions.append(.write((0x6a+rate*0x44+channel*0x22)*4,gains))}
                    actions.append(.notice(UInt32(9+channel)))
                }
                for band in 0..<4 {
                    let outer=band==0 ? 0:1
                    let changed = a.frequencies[band] != b.frequencies[band] || a.q[band] != b.q[band] || a.bands[band] != b.bands[band] || ((band==0 || band==3) && a.pass[outer] != b.pass[outer])
                    if force || changed {
                        let limits:[ClosedRange<Double>]=[40...320,100...3200,2000...12000,6000...18000]
                        guard limits[band].contains(b.frequencies[band]),(0.667...4).contains(b.q[band]) else {throw SaffireDSPError.invalid("EQ frequency or Q is outside this band’s range.")}
                        let mode:SaffireDSPMath.Filter = band==0 ? (b.pass[0] ? .highPass:.lowShelf) : (band==3 ? (b.pass[1] ? .lowPass:.highShelf):.peak)
                        for rate in 0..<4 {
                            let values=try SaffireDSPMath.filter(mode,frequency:Float(b.frequencies[band]),gain:Float(b.bands[band]),q:Float(b.q[band]),rate:SaffireDSPMath.rates[rate])
                            actions.append(.write((0x6c+rate*0x44+channel*0x22+band*5)*4,try floats(values)))
                        }
                        actions.append(.notice(UInt32(0x0c+band*3+channel)))
                    }
                }
                if force || a.compressorInput != b.compressorInput || a.makeup != b.makeup || a.threshold != b.threshold || a.ratio != b.ratio || a.attack != b.attack || a.release != b.release {
                    let active=SaffireDSPMath.rates.firstIndex(of:Float(new.rate))!
                    func existingPole(_ bank:Int,_ slot:Int)->Float {
                        Float(bitPattern:hardware.word((0x64+bank*0x44+channel*0x22+slot)*4))
                    }
                    func validPole(_ pole:Float,_ attack:Bool)->Bool {
                        pole.isFinite && (attack ? pole > -1 && pole < 0:pole > 0 && pole < 1)
                    }
                    func sameTiming(_ value:Double,_ slot:Int)->Bool {
                        let pole=existingPole(active,slot),attack=slot==4
                        guard validPole(pole,attack) else {return false}
                        let actual = -1000/(Double(new.rate)*log(Double(attack ? -pole:pole)))
                        return value.isFinite && abs(value-actual)<=max(0.000001,abs(actual)*0.000001)
                    }
                    let keepAttack=sameTiming(b.attack,4),keepRelease=sameTiming(b.release,5)
                    guard force || ((2...100).contains(b.attack) || keepAttack) && ((100...3000).contains(b.release) || keepRelease) else {
                        throw SaffireDSPError.invalid("Compressor timing is outside the control range. Read the hardware again.")
                    }
                    for rate in 0..<4 {
                        var values=try SaffireDSPMath.compressor(input:Float(b.compressorInput ?? 0),output:Float(b.makeup),threshold:Float(b.threshold),ratio:Float(b.ratio),attackMS:Float(b.attack),releaseMS:Float(b.release),rate:SaffireDSPMath.rates[rate],hardwareTiming:true)
                        // A gain/threshold edit must not retune the hardware's
                        // per-bank timing, including legacy out-of-range poles.
                        if keepAttack,validPole(existingPole(rate,4),true) {values[4]=existingPole(rate,4)}
                        if keepRelease,validPole(existingPole(rate,5),false) {values[5]=existingPole(rate,5)}
                        actions.append(.write((0x64+rate*0x44+channel*0x22)*4,try floats(values)))
                    }
                    actions.append(.notice(UInt32(6+channel)))
                }
            }
            if force || old.reverb != new.reverb || old.size != new.size || old.air != new.air || old.prefilter != new.prefilter {
                let values=try floats(SaffireDSPMath.reverb(size:Float(new.size),air:Float(new.air),prefilter:Float(new.prefilter),active:new.reverb))
                for rate in 0..<4 {for channel in 0..<2 {actions.append(.write((0x80+rate*0x44+channel*0x22)*4,values))}}
                actions.append(.notice(0x1a))
            }
            if force || old.dspLink != new.dspLink || zip(old.dsp,new.dsp).contains(where: {$0.eq != $1.eq || $0.compressor != $1.compressor || $0.eqAfterCompressor != $1.eqAfterCompressor}) {
                var flags:UInt32=new.dspLink ? 1<<24:0
                for channel in 0..<2 {
                    if new.dsp[channel].eq {flags |= 1 << (channel*16)}
                    if new.dsp[channel].compressor {flags |= 1 << (channel*16+1)}
                    if new.dsp[channel].eqAfterCompressor {flags |= 1 << (channel*16+2)}
                }
                actions += [.patch(0x78,0x01070007,flags),.notice(5)]
            }
            if switching && !force {
                // Existing FX banks remain in application RAM in VRM mode.
                // Reapply them without replacing unknown EQ parameters.
                actions += [0x0b,0x0e,0x11,0x14,0x17,8,0x1a,5].map { .notice(UInt32($0)) }
            }
        }
        if (switching && new.dspMode=="FX") || (change.forceFX && !hardware.running) {
            actions += [.notice(0x20),.waitRunning(new.dspMode)]
            if change.forceFX && !hardware.running { actions += [0x0b,0x0e,0x11,0x14,0x17,8,0x1a,5].map { .notice(UInt32($0)) } }
        }
        return actions
    }
    private static func liquid(_ change:SaffireEffectsChange,hardware:SaffireEffectsHardware) throws -> [SaffireDSPAction] {
        let old=change.previous,new=change.current
        guard old.inputModes.count==8,new.inputModes.count==8,old.liquid.count==2,new.liquid.count==2 else {throw SaffireDSPError.invalid("Invalid Liquid preamp state.")}
        var actions:[SaffireDSPAction]=[]
        for input in 0..<8 where old.inputModes[input] != new.inputModes[input] {
            let modes = input==2 || input==3 ? ["Line":0,"Mic":1,"Inst":2] : ["Line":0,"Mic":1]
            guard let value=modes[new.inputModes[input]] else {throw SaffireDSPError.invalid("This input does not support the requested source.")}
            let shift=(input%4)*8
            actions += [.patch(0x2b4+(input/4)*4,UInt32(0xff)<<shift,UInt32(value)<<shift),.notice(11)]
        }
        for input in 0..<2 {
            let a=old.liquid[input],b=new.liquid[input]
            guard (0...10).contains(b.emulation),b.harmonics.isFinite,(0...15).contains(b.harmonics),b.harmonics.rounded()==b.harmonics else {throw SaffireDSPError.invalid("Invalid Liquid emulation or harmonics.")}
            let modeChanged=old.inputModes[input] != new.inputModes[input]
            let mic=new.inputModes[input]=="Mic"
            if modeChanged || (mic && a.emulation != b.emulation) {actions += [.write(0x278+input*4,SaffireWire.bytes(UInt32(mic ? b.emulation:0))),.notice(UInt32(8+input))]}
            if modeChanged || (mic && a.harmonics != b.harmonics) {actions += [.write(0x280+input*4,SaffireWire.bytes(UInt32(mic ? b.harmonics:0))),.notice(UInt32(6+input))]}
            if a.phase != b.phase {actions += [.write(0x288+input*4,SaffireWire.bytes(b.phase ? 1:0)),.notice(10)]}
        }
        return actions
    }
}
