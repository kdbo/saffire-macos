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
