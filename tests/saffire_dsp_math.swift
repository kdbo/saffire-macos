import Foundation
@main struct DSPMathTests {
    struct Fixtures: Decodable { var cases: [Case];var compressors:[Compressor];var reverbs:[Reverb] }
    struct Case: Decodable {var mode: SaffireDSPMath.Filter; var frequency,gain,q,rate: Float; var coefs: [Float]}
    struct Compressor:Decodable {var rate:Float;var parameters:[Float];var coefs:[Float]}
    struct Reverb:Decodable {var size,air,prefilter:Float;var active:Bool;var coefs:[Float]}
    static func compare(_ actual:[Float],_ expected:[Float]) {for (a,b) in zip(actual,expected) {precondition(abs(a-b)<max(0.000003,abs(b)*0.000003),"Effect math differs from original: \(actual) != \(expected)")}}
    // Original CIF log reduction-slope law, then displayed as 1/(1-slope).
    static func controlScales() {
        let positions:[(Double,Double)]=[(0,1.1111111111111112),(0.25,1.2156306186918218),(0.5,1.4590928462275754),(0.75,2.263050014196805),(0.9,4.698711410852148),(0.95,8.531107878322269),(1,100)]
        for (position,expected) in positions {
            precondition(abs(SaffireFXControlScale.ratio(position:position)-expected)<0.000001)
        }
        var last=0.0
        for i in 0...1000 {
            let p=Double(i)/1000,value=SaffireFXControlScale.ratio(position:p)
            precondition(value.isFinite && value>last)
            precondition(abs(SaffireFXControlScale.ratioPosition(value)-p)<0.000001)
            last=value
        }
        print("Compressor ratio: original scale positions, continuous monotonic travel and inverse passed.")
    }
    static func main() throws {
        controlScales()
        let fixtures=try JSONDecoder().decode(Fixtures.self,from:Data(contentsOf:URL(fileURLWithPath:CommandLine.arguments[1])))
        for c in fixtures.cases {
            let actual=try SaffireDSPMath.filter(c.mode,frequency:c.frequency,gain:c.gain,q:c.q,rate:c.rate)
            for (a,b) in zip(actual,c.coefs) { precondition(abs(a-b)<max(0.000003,abs(b)*0.000003),"\(c.mode) rate=\(c.rate), gain=\(c.gain): \(actual) != \(c.coefs)") }
        }
        for c in fixtures.compressors {let p=c.parameters;compare(try SaffireDSPMath.compressor(input:p[0],output:p[1],threshold:p[2],ratio:p[3],attackMS:p[4],releaseMS:p[5],rate:c.rate),c.coefs)}
        for c in fixtures.reverbs {compare(try SaffireDSPMath.reverb(size:c.size,air:c.air,prefilter:c.prefilter,active:c.active),c.coefs)}
        print("Compressor/reverb: \(fixtures.compressors.count+fixtures.reverbs.count) original emulation cases passed.")
        print("DSP math: \(fixtures.cases.count) independently emulated original EQ cases passed.")
    }
}
