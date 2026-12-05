// Hardware DSP parameters. No simulator source is modified by this file.
import Foundation
struct SaffireChannelEffects: Codable, Equatable {
    var frequencies = [80.0, 400.0, 2500.0, 10000.0]
    var q = [0.7, 1.0, 1.0, 0.7]
    var pass = [false, false]
    var eqInput: Double?
    var eqOutput = 0.0
    var eq = true
    var compressor = true
    var eqAfterCompressor = false
    var bands = [0.0, 0.0, 0.0, 0.0]
    var threshold = -18.0
    var ratio = 4.0
    var attack = 10.0
    var release = 120.0
    var compressorInput: Double?
    var makeup = 0.0
}
struct SaffireLiquidPreamp: Codable, Equatable {
    var emulation = 0
    var harmonics = 0.0
    var phase = false
}
struct SaffireEffectsSession: Codable, Equatable {
    var liquid = [SaffireLiquidPreamp(), SaffireLiquidPreamp()]
    var inputModes = Array(repeating: "Mic", count: 8)
    var clockSource = "Internal"
    var clockPeer: UInt64?

    var rate = 48000
    var dsp = [SaffireChannelEffects(), SaffireChannelEffects()]
    var dspMode = "FX"
    var dspLink = false
    var reverb = true
    var size = 0.45
    var air = 0.5
    var prefilter = 0.0
    var vrmBypass = false
    var room = "Studio"
    var speaker = "Nearfield"
    var vrmRoomUID: UInt32?
    var vrmSpeakerUID: UInt32?
    var vrmPositionUID: UInt32?
}

struct SaffireEffectsHardware {
    let modelID: UInt32
    var raw: Data
    var savedParameters: SaffireEffectsSession?
    var mode: String { modelID == 8 && word(0x70) & 1 != 0 ? "VRM" : "FX" }
    var running: Bool { word(modelID == 8 ? 0x74 : 0x274) & 1 != 0 }
    var busy: Bool { modelID == 8 && word(0x74) & 2 != 0 }
    func word(_ offset: Int) -> UInt32 { SaffireWire.word(raw,offset) }
}
struct SaffireEffectsChange {
    var previous: SaffireEffectsSession
    var current: SaffireEffectsSession
    var forceFX = false
    var forceVRM = false
    var library: SaffireVRMLibrary?
}
enum SaffireDSPAction {
    case write(Int, Data)
    case patch(Int, UInt32, UInt32)
    case notice(UInt32)
    case waitRunning(String)
}

extension SaffireChannelEffects {
    var eqInputGain:Double {get {eqInput ?? 0} set {eqInput=newValue}}
    var compressorInputGain:Double {get {compressorInput ?? 0} set {compressorInput=newValue}}
}
