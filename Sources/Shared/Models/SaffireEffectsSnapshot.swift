// Original MixControl application storage: three big-endian quadlets
// (0xDECADE, compressed byte count, XML byte count), followed by zlib data
// carried as little-endian host uint32 words through the DICE API.
import Foundation

import zlib

enum SaffireEffectsSnapshot {
    static func xml(from wire:Data) throws -> Data {
        guard wire.count>=12,SaffireWire.word(wire,0)==0xdecade else {throw SaffireDSPError.invalid("No saved MixControl parameter snapshot.")}
        let count=Int(SaffireWire.word(wire,4)),size=Int(SaffireWire.word(wire,8))
        guard count>0,count<=4096-12,size>0,size<=1_000_000,12+((count+3)/4)*4<=wire.count else {throw SaffireDSPError.invalid("Invalid saved parameter snapshot length.")}
        var compressed=Data()
        for i in stride(from:12,to:12+((count+3)/4)*4,by:4) {compressed.append(contentsOf:wire[i..<i+4].reversed())}
        compressed=compressed.prefix(count)
        var result=Data(count:size),written=uLongf(size)
        let status=result.withUnsafeMutableBytes { out in compressed.withUnsafeBytes { input in
            uncompress(out.bindMemory(to:Bytef.self).baseAddress!,&written,input.bindMemory(to:Bytef.self).baseAddress!,uLong(count))
        }}
        guard status==Z_OK,Int(written)==size else {throw SaffireDSPError.invalid("Saved MixControl parameters could not be decompressed.")}
        return result
    }
    static func parameters(from data:Data) throws -> SaffireEffectsSession {
        let document=try XMLDocument(data:data,options:[.nodeLoadExternalEntitiesNever])
        guard let custom=try document.nodes(forXPath:"//Pro24DSPCustom").first as? XMLElement,
              let fx=custom.elements(forName:"FX").first,
              let eq=fx.elements(forName:"EQ").first,let comp=fx.elements(forName:"COMP").first,
              let rvb=fx.elements(forName:"RVB").first else {throw SaffireDSPError.invalid("Saved FX parameters are unavailable.")}
        func number(_ e:XMLElement,_ key:String,_ fallback:Double=0)->Double {Double(e.attribute(forName:key)?.stringValue ?? "") ?? fallback}
        func values(_ e:XMLElement?,_ count:Int) throws -> [Double] {
            let a=(e?.stringValue ?? "").split(whereSeparator:{$0.isWhitespace}).compactMap{Double($0)}
            guard a.count==count,a.allSatisfy({$0.isFinite && (0...1).contains($0)}) else {throw SaffireDSPError.invalid("Invalid normalized FX parameter.")};return a
        }
        func geometric(_ n:Double,_ lo:Double,_ hi:Double)->Double {lo*pow(hi/lo,n)}
        var state=SaffireEffectsSession()
        state.dspLink=number(fx,"ms") != 0
        for channel in 0..<2 {
            guard let e=eq.elements(forName:"e\(channel)").first,let c=comp.elements(forName:"c\(channel)").first else {throw SaffireDSPError.invalid("Saved channel parameters are unavailable.")}
            var p=SaffireChannelEffects()
            let g=try values(e.elements(forName:"g").first,2)
            p.eqInput=g[0]*72-36;p.eqOutput=g[1]*72-36
            let names=["lf","lmf","hmf","hf"],lows=[40.0,100,2000,6000],highs=[320.0,3200,12000,18000]
            for band in 0..<4 {
                let outer=band==0 || band==3
                let v=try values(e.elements(forName:names[band]).first,outer ? 4:3)
                let first=outer ? 1:0
                if outer {p.pass[band==0 ? 0:1]=v[0]>=0.5}
                p.bands[band]=v[first]*36-18
                p.frequencies[band]=geometric(v[first+1],lows[band],highs[band])
                p.q[band]=0.667+3.333*v[first+2]
            }
            p.eq=number(e,"EqAct",1) != 0
            p.eqAfterCompressor=fx.attribute(forName:channel==0 ? "lseq":"rseq")?.stringValue == "CE"
            let v=try values(c,6)
            p.compressorInput=v[0]*36-18;p.makeup=v[1]*72-36;p.threshold=v[2]*80-80
            p.ratio=1/(1-geometric(v[3],0.1,0.99));p.attack=geometric(v[4],2,100);p.release=geometric(v[5],0.1,3)*1000
            for (name,isAttack) in [("saffireAttackMS",true),("saffireReleaseMS",false)] {
                if let text=c.attribute(forName:name)?.stringValue {
                    guard let value=Double(text),value.isFinite,value>0 else {throw SaffireDSPError.invalid("Invalid saved compressor timing.")}
                    if isAttack {p.attack=value} else {p.release=value}
                }
            }
            p.compressor=number(c,"act",1) != 0
            state.dsp[channel]=p
        }
        state.size=number(rvb,"size",0.5);state.air=number(rvb,"damp",0.5)
        state.prefilter=2*number(rvb,"tone",0.5)-1;state.reverb=number(rvb,"act",1) != 0
        return state
    }
    static func read(_ hardware:SaffireEffectsHardware, into state:inout SaffireEffectsSession) {
        if hardware.modelID==8 {
            state.dspMode=hardware.mode
            let flags=hardware.word(0x78);state.dspLink=flags & (1<<24) != 0
            for channel in 0..<2 {
                state.dsp[channel].eq=flags & (1<<(channel*16)) != 0
                state.dsp[channel].compressor=flags & (1<<(channel*16+1)) != 0
                state.dsp[channel].eqAfterCompressor=flags & (1<<(channel*16+2)) != 0
            }
            state.vrmBypass=hardware.word(0x7c)==0
            state.vrmRoomUID=hardware.word(0x5d0);state.vrmPositionUID=hardware.word(0x5d4);state.vrmSpeakerUID=hardware.word(0x5d8)
        } else if hardware.modelID==6 {
            for channel in 0..<8 {
                let value=(hardware.word(0x2b4+channel/4*4) >> (channel%4*8)) & 0xff
                if [0,1,2].contains(value) {state.inputModes[channel]=value==0 ? "Line":(value==1 ? "Mic":"Inst")}
            }
            for channel in 0..<2 {
                if state.inputModes[channel]=="Mic" {
                    let emulation=hardware.word(0x278+channel*4),harmonics=hardware.word(0x280+channel*4)
                    if emulation<=10 {state.liquid[channel].emulation=Int(emulation)}
                    if harmonics<=15 {state.liquid[channel].harmonics=Double(harmonics)}
                }
                state.liquid[channel].phase=hardware.word(0x288+channel*4) != 0
            }
        }
    }
}

// Recover live controls from the active sample-rate bank. Saved XML is only a
// hint for parameters which do not affect the current filter (e.g. shelf Q).
// Every recovered block must round-trip through the production DSP math.
extension SaffireEffectsSnapshot {
    static func liveParameters(_ hardware:SaffireEffectsHardware,rate:Int,hint:SaffireEffectsSession,onFailure:((String)->Void)?=nil)->SaffireEffectsSession? {
        func failure(_ block:String)->SaffireEffectsSession? {onFailure?(block);return nil}
        guard hardware.modelID==8,let bank=SaffireDSPMath.rates.firstIndex(of:Float(rate)) else {return failure("the active DSP sample rate")}
        var result=hint;result.rate=rate
        func words(_ offset:Int,_ count:Int)->[Double]? {
            guard offset>=0,offset+count*4<=hardware.raw.count else {return nil}
            let values=(0..<count).map {Double(Float(bitPattern:hardware.word(offset+$0*4)))}
            return values.allSatisfy(\.isFinite) ? values:nil
        }
        func db(_ value:Double)->Double {20*log10(value)}
        for channel in 0..<2 {
            let base=(0x64+bank*0x44+channel*0x22)*4
            guard let c=words(base,6),c[0]>0,c[1]>0,c[3]>=0,c[3]<0.5,
                  c[4]<0,c[4] > -1,c[5]>0,c[5]<1,
                  let gains=words(base+24,2),gains.allSatisfy({$0>0}) else {return failure("Input \(channel+1) compressor or EQ gains")}
            var p=result.dsp[channel]
            p.compressorInput=min(18,max(-18,db(c[0])));p.makeup=min(36,max(-36,db(c[1])));p.threshold=min(0,max(-80,c[2]*64))
            p.ratio=min(100,max(1,1/(1-2*c[3])));p.attack = -1000/(Double(rate)*log(-c[4]));p.release = -1000/(Double(rate)*log(c[5]))
            // Hardware banks can contain stable timing poles outside the UI
            // knob range. Preserve their actual times; never clamp on read.
            p.eqInput=min(36,max(-36,db(gains[0])));p.eqOutput=min(36,max(-36,db(gains[1])))
            guard let check=try? SaffireDSPMath.compressor(input:Float(p.compressorInputGain),output:Float(p.makeup),threshold:Float(p.threshold),ratio:Float(p.ratio),attackMS:Float(p.attack),releaseMS:Float(p.release),rate:Float(rate),hardwareTiming:true),close(check,c) else {return failure("Input \(channel+1) compressor")}
            for band in 0..<4 {
                guard let coefficients=words(base+32+band*20,5),
                      let recovered=decodeFilter(coefficients,band:band,rate:rate,hint:p) else {return failure("Input \(channel+1) EQ band \(band+1)")}
                p.frequencies[band]=recovered.frequency;p.bands[band]=recovered.gain;p.q[band]=recovered.q
                if band==0 || band==3 {p.pass[band==0 ? 0:1]=recovered.pass}
            }
            result.dsp[channel]=p
        }
        guard let r=words((0x80+bank*0x44)*4,6),(0...1).contains(r[0]),(0...1).contains(r[1]),
              r[4]>0,r[4]<=1,[0.0,1].contains(r[5]),
              (abs(r[2]-1)<0.00001 && abs(r[3])<0.00001) || (abs(r[2])<0.00001 && abs(r[3]-1)<0.00001) else {return failure("reverb")}
        result.size=r[0];result.air=1-r[1];result.reverb=r[2]>0.5
        let base=pow(max(0,-log(r[4])/Double.pi),1/(r[5]==0 ? 3.0:5.0))
        let normalized=r[5]==0 ? (base/2-0.1)/0.8:base/2+0.5
        result.prefilter=min(1,max(-1,2*normalized-1))
        guard let check=try? SaffireDSPMath.reverb(size:Float(result.size),air:Float(result.air),prefilter:Float(result.prefilter),active:result.reverb),close(check,r) else {return failure("reverb")}
        read(hardware,into:&result)
        return result
    }
    private static func close(_ actual:[Float],_ expected:[Double])->Bool {
        actual.count==expected.count && zip(actual,expected).allSatisfy {abs(Double($0)-$1)<=max(0.00001,abs($1)*0.00001)}
    }
    private struct FilterControls {var frequency:Double;var gain:Double;var q:Double;var pass:Bool}
    private static func decodeFilter(_ c:[Double],band:Int,rate:Int,hint:SaffireChannelEffects)->FilterControls? {
        let bounds:[ClosedRange<Double>]=[40...320,100...3200,2000...12000,6000...18000]
        let range=bounds[band]
        func verified(_ mode:SaffireDSPMath.Filter,_ f:Double,_ g:Double,_ q:Double)->FilterControls? {
            guard f.isFinite,g.isFinite,q.isFinite else {return nil}
            // Inverse float arithmetic can stray outside a valid endpoint.
            // Clamp the candidate, then still verify every coefficient; this
            // does not accept an unrelated or corrupt hardware block.
            let frequency=min(range.upperBound,max(range.lowerBound,f))
            let gain=min(18,max(-18,g)),quality=min(4,max(0.667,q))
            guard let values=try? SaffireDSPMath.filter(mode,frequency:Float(frequency),gain:Float(gain),q:Float(quality),rate:Float(rate)),close(values,c) else {return nil}
            return .init(frequency:frequency,gain:gain,q:quality,pass:mode == .highPass || mode == .lowPass)
        }
        let denominator=1+c[4]-c[3],numerator=1+c[4]+c[3]
        if denominator>0,numerator>0 {
            let k=sqrt(numerator/denominator),n=denominator/4
            let frequency=atan(k)*Double(rate)/Double.pi
            let x=(1-c[4])/(2*n)
            if band==1 || band==2 {
                let v=c[0]>=1 ? (c[0]-c[2])/(1-c[4]):(1-c[4])/(c[0]-c[2])
                if v>0 {
                    let gain=(c[0]>=1 ? 1.0:-1.0)*20*log10(v)
                    let q=k*(c[0]>=1 ? 1:v)/x
                    if let value=verified(.peak,frequency,gain,q) {return value}
                }
            } else if let value=verified(band==0 ? .highPass:.lowPass,frequency,hint.bands[band],k/x) {return value}
        }
        guard band==0 || band==3 else {return nil}
        let mode:SaffireDSPMath.Filter=band==0 ? .lowShelf:.highShelf
        // Two-dimensional bounded fit for the original proprietary shelves.
        // Fit all five coefficients, then require a forward round-trip.
        func error(_ f:Double,_ g:Double)->Double {
            guard let values=try? SaffireDSPMath.filter(mode,frequency:Float(f),gain:Float(g),q:Float(hint.q[band]),rate:Float(rate)) else {return .infinity}
            return zip(values,c).reduce(0) {$0+pow(Double($1.0)-$1.1,2)}
        }
        let lo=log(range.lowerBound),width=log(range.upperBound)-lo
        func frequency(_ x:Double)->Double {exp(lo+x*width)}
        var best=(x:0.5,y:0.5,error:Double.infinity)
        for i in 0...8 {for j in 0...12 {
            let x=Double(i)/8,y=Double(j)/12,e=error(frequency(x),y*36-18)
            if e<best.error {best=(x,y,e)}
        }}
        let hintX=min(1,max(0,(log(hint.frequencies[band])-lo)/width)),hintY=(hint.bands[band]+18)/36
        let hintError=error(frequency(hintX),hintY*36-18)
        if hintError<best.error {best=(hintX,hintY,hintError)}
        var step=0.125
        for _ in 0..<100 {
            let previous=best
            for dx in [-1.0,0,1] {for dy in [-1.0,0,1] where dx != 0 || dy != 0 {
                let x=min(1,max(0,previous.x+dx*step)),y=min(1,max(0,previous.y+dy*step))
                let e=error(frequency(x),y*36-18)
                if e<best.error {best=(x,y,e)}
            }}
            if best.error==previous.error {step/=2}
            if step<0.0000001 {break}
        }
        return verified(mode,min(range.upperBound,max(range.lowerBound,frequency(best.x))),best.y*36-18,hint.q[band])
    }
}
