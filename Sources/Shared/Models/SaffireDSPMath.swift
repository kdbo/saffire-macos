// Independently implemented from original MixControl 3.9.3168 behavior.
// See docs/SAFFIRE-DSP-PROTOCOL.md and the isolated-emulation fixtures.
// No vendor code or firmware is bundled or invoked at runtime.
import Foundation

enum SaffireDSPError: LocalizedError {
    case invalid(String)
    var errorDescription: String? { if case .invalid(let message) = self { return message }; return nil }
}
enum SaffireDSPMath {
    enum Filter: String, Codable { case peak, lowShelf, highShelf, highPass, lowPass }
    static let rates: [Float] = [44100,48000,88200,96000]
    static func filter(_ mode: Filter, frequency f: Float, gain g: Float, q: Float, rate fs: Float) throws -> [Float] {
        guard rates.contains(fs), f.isFinite, g.isFinite, q.isFinite,
              f > 0, f < fs/2, (-18...18).contains(g), q > 0 else {
            throw SaffireDSPError.invalid("Invalid EQ parameters or sample rate.")
        }
        if mode == .highShelf { return highShelf(frequency:f,gain:g,rate:fs) }
        let k: Float = mode == .peak ? Float(tan(Double(f) * Double.pi / Double(fs))) : tanf(f * Float.pi / fs)
        let k2 = k*k
        switch mode {
        case .peak:
            let v=powf(10,abs(g)/20), x=k/q
            let n: Float = 1 / ((1 + (g < 0 ? v*x : x)) + k2)
            let b: Float = 2*(k2-1)*n
            return [(1+(g < 0 ? x : v*x)+k2)*n,b,(1-(g < 0 ? x : v*x)+k2)*n,b,(1-(g < 0 ? v*x : x)+k2)*n]
        case .highPass:
            let x=k/q, n: Float=1/(1+x+k2)
            return [n,-2*n,n,2*(k2-1)*n,(1-x+k2)*n]
        case .lowPass:
            let t: Float=1/k, t2=t*t, x=t/q, n: Float=1/(1+x+t2)
            return [n,2*n,n,2*(1-t2)*n,(1-x+t2)*n]
        case .lowShelf:
            let shape: Float=1+abs(g)/18
            let v=powf(10,g > 0 ? g / -20 : g/20)
            let x=sqrtf(shape*v)*k
            if g > 0 {
                let v2=v*k2, n: Float=1/(1+x+v2)
                return [(1+k+k2)*n,2*(k2-1)*n,(1-k+k2)*n,2*(v2-1)*n,(1-x+v2)*n]
            }
            let n: Float=1/(1+k+k2), v2=v*k2
            return [(1+x+v2)*n,2*(v2-1)*n,(1-x+v2)*n,2*(k2-1)*n,(1-k+k2)*n]
        case .highShelf: preconditionFailure("Handled above")
        }
    }
    // Original SaffireHF::NeveHFShelf 0x10005e750 and bilinearTransform
    // 0x10005e8e6. This is the device's high shelf, not an RBJ approximation.
    private static func highShelf(frequency: Float, gain: Float, rate: Float) -> [Float] {
        let t=1+Double(max(0,min(14700,frequency-3300)) / -14700)
        let position=Double(gain/36+0.5)
        let ra=(1-position)*22000+820, rb=position*22000+820
        let c1=(68*t+10*(1-t))/1e9, c2=(150*t+25*(1-t))/1e9
        let common=(c1+c2)*(ra+rb)*21840000+ra*rb*c1*11500
        let high=(ra+rb)*11500
        let product=c1*c2*9100*2400, linear=c1*2400*10000
        let numerator=[(ra+10000)*product*rb,rb*linear+common,high]
        let denominator=[(rb+10000)*product*ra,ra*linear+common,high]
        let w=2*Double.pi*1e-6, k=tan(w/(2*Double(rate)))
        func transform(_ p: [Double]) -> [Double] {
            let a=p[0]*w*w,b=p[1]*w*k,c=p[2]*k*k
            return [a+b+c,2*(c-a),a-b+c]
        }
        let b=transform(numerator),a=transform(denominator)
        return [Float(b[0]/a[0]),Float(b[1]/a[0]),Float(b[2]/a[0]),Float(a[1]/a[0]),Float(a[2]/a[0])]
    }
    // Six words: input gain, output gain, threshold, reduction slope,
    // negative attack pole, positive release pole. Attack is ms, release ms.
    static func compressor(input: Float, output: Float, threshold: Float, ratio: Float, attackMS: Float, releaseMS: Float, rate: Float, hardwareTiming:Bool=false) throws -> [Float] {
        guard rates.contains(rate), [input,output,threshold,ratio,attackMS,releaseMS].allSatisfy(\.isFinite),
              (-18...18).contains(input), (-36...36).contains(output), (-80...0).contains(threshold),
              (1...100).contains(ratio),
              (hardwareTiming ? attackMS>0 && releaseMS>0 : (2...100).contains(attackMS) && (100...3000).contains(releaseMS)) else {
            throw SaffireDSPError.invalid("Invalid compressor parameter.")
        }
        let attack = -expf(-1/(attackMS/1000*rate)), release=expf(-1/(releaseMS/1000*rate))
        guard attack > -1,attack < 0,release > 0,release < 1 else {
            throw SaffireDSPError.invalid("Invalid compressor timing coefficient.")
        }
        return [powf(10,input/20),powf(10,output/20),threshold/64,(1-1/ratio)/2,attack,release]
    }
    // Original SaffireReverb::CalcOnePoleCoef 0x10005f374. The UI's -1...1
    // prefilter is converted to the vendor's normalized 0...1 parameter.
    static func reverb(size: Float, air: Float, prefilter: Float, active: Bool) throws -> [Float] {
        guard [size,air,prefilter].allSatisfy(\.isFinite), (0...1).contains(size), (0...1).contains(air), (-1...1).contains(prefilter) else {
            throw SaffireDSPError.invalid("Invalid reverb parameter.")
        }
        let p=(prefilter+1)/2, low=p < 0.5
        let base: Float=2*(low ? p*0.8+0.1 : p-0.5)
        let pole=expf(powf(base,low ? 3 : 5)*0.5*(-2*Float.pi))
        return [size,1-air,active ? 1 : 0,active ? 0 : 1,pole,low ? 0 : 1]
    }
}

// MixControl SaffireCompressor uses a logarithmic 0.1...0.99 reduction
// parameter, displayed as 1/(1-slope). Keep the finite endpoint in DSP data;
// the original formatter presents that limiting position as infinity.
enum SaffireFXControlScale {
    static func ratio(position:Double)->Double {
        let n=max(0,min(1,position))
        if n==0 {return 1/0.9}
        if n==1 {return 100}
        return 1/(1-0.1*pow(9.9,n))
    }
    static func ratioPosition(_ ratio:Double)->Double {
        guard ratio.isFinite,ratio>1 else {return 0}
        return max(0,min(1,log((1-1/ratio)/0.1)/log(9.9)))
    }
}
