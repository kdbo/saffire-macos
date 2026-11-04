import Foundation
import CoreAudio

private enum HALFixture {
    static let device: AudioObjectID = 42
    static let clock: AudioObjectID = 77
    static var available = true
    static var rate: Float64 = 48000
    static var frames: UInt32 = 128
    static var source: UInt32 = 1
    static var running: UInt32 = 0
    static var writes: [AudioObjectPropertySelector] = []
    static var listeners: [(AudioObjectID, AudioObjectPropertySelector, AudioObjectPropertyListenerBlock)] = []
    static func bytes<T>(_ value: T) -> Data { var v = value; return withUnsafeBytes(of: &v) { Data($0) } }
    static func array<T>(_ values: [T]) -> Data { values.withUnsafeBufferPointer { Data(buffer: $0) } }
    static func data(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> Data? {
        switch selector {
        case kAudioHardwarePropertyTranslateUIDToDevice: return bytes(available ? device : kAudioObjectUnknown)
        case kAudioDevicePropertyNominalSampleRate: return bytes(rate)
        case kAudioDevicePropertyAvailableNominalSampleRates:
            return array([AudioValueRange(mMinimum: 44100, mMaximum: 44100), AudioValueRange(mMinimum: 48000, mMaximum: 48000)])
        case kAudioDevicePropertyBufferFrameSize: return bytes(frames)
        case kAudioDevicePropertyBufferFrameSizeRange: return bytes(AudioValueRange(mMinimum: 32, mMaximum: 512))
        case kAudioDevicePropertyDeviceIsRunningSomewhere: return bytes(running)
        case kAudioObjectPropertyControlList: return array([clock])
        case kAudioObjectPropertyClass: return bytes(AudioClassID(kAudioClockSourceControlClassID))
        case kAudioSelectorControlPropertyCurrentItem: return bytes(source)
        case kAudioSelectorControlPropertyAvailableItems: return array([UInt32(1), 2, 3, 5])
        default: return nil
        }
    }
    static func emit(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: 0)
        for (id, property, listener) in listeners where id == object && property == selector { listener(1, &address) }
    }
}

// Only the Core Audio C boundary is replaced; the production observer, property
// access, event delivery, default policy and source names all run unchanged.
func AudioObjectGetPropertyDataSize(_ object: AudioObjectID, _ address: UnsafePointer<AudioObjectPropertyAddress>,
                                    _ qualifierSize: UInt32, _ qualifier: UnsafeRawPointer?, _ size: UnsafeMutablePointer<UInt32>) -> OSStatus {
    guard let data = HALFixture.data(object, address.pointee.mSelector) else { return -1 }
    size.pointee = UInt32(data.count); return noErr
}
func AudioObjectGetPropertyData(_ object: AudioObjectID, _ address: UnsafePointer<AudioObjectPropertyAddress>,
                                _ qualifierSize: UInt32, _ qualifier: UnsafeRawPointer?, _ size: UnsafeMutablePointer<UInt32>,
                                _ output: UnsafeMutableRawPointer) -> OSStatus {
    if address.pointee.mSelector == kAudioSelectorControlPropertyItemName {
        let item = qualifier!.load(as: UInt32.self)
        let name = [UInt32(1): "Internal", 2: "S/PDIF", 3: "ADAT", 5: "Optical S/PDIF"][item]! as CFString
        output.storeBytes(of: Unmanaged.passRetained(name), as: Unmanaged<CFString>.self)
        size.pointee = UInt32(MemoryLayout<CFString>.size)
        return noErr
    }
    guard let data = HALFixture.data(object, address.pointee.mSelector), size.pointee >= data.count else { return -1 }
    data.withUnsafeBytes { output.copyMemory(from: $0.baseAddress!, byteCount: data.count) }
    size.pointee = UInt32(data.count); return noErr
}
func AudioObjectIsPropertySettable(_ object: AudioObjectID, _ address: UnsafePointer<AudioObjectPropertyAddress>,
                                   _ value: UnsafeMutablePointer<DarwinBoolean>) -> OSStatus {
    value.pointee = true; return noErr
}
func AudioObjectSetPropertyData(_ object: AudioObjectID, _ address: UnsafePointer<AudioObjectPropertyAddress>,
                                _ qualifierSize: UInt32, _ qualifier: UnsafeRawPointer?, _ size: UInt32,
                                _ input: UnsafeRawPointer) -> OSStatus {
    let property = address.pointee.mSelector
    HALFixture.writes.append(property)
    switch property {
    case kAudioDevicePropertyNominalSampleRate: HALFixture.rate = input.load(as: Float64.self)
    case kAudioDevicePropertyBufferFrameSize: HALFixture.frames = input.load(as: UInt32.self)
    case kAudioSelectorControlPropertyCurrentItem: HALFixture.source = input.load(as: UInt32.self)
    default: return -1
    }
    return noErr
}
func AudioObjectAddPropertyListenerBlock(_ object: AudioObjectID, _ address: UnsafePointer<AudioObjectPropertyAddress>,
                                         _ queue: DispatchQueue?, _ listener: @escaping AudioObjectPropertyListenerBlock) -> OSStatus {
    HALFixture.listeners.append((object, address.pointee.mSelector, listener)); return noErr
}
func AudioObjectRemovePropertyListenerBlock(_ object: AudioObjectID, _ address: UnsafePointer<AudioObjectPropertyAddress>,
                                            _ queue: DispatchQueue?, _ listener: @escaping AudioObjectPropertyListenerBlock) -> OSStatus {
    HALFixture.listeners.removeAll { $0.0 == object && $0.1 == address.pointee.mSelector }; return noErr
}

@MainActor @main struct AudioSettingsChecks {
    static func main() throws {
        let suite = "saffire-settings-\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let observer = SaffireSampleRateObserver(defaults: defaults)
        var state = SaffireAudioSettingsState()
        var rate: Double?
        observer.onSettingsChange = { state = $0 }
        observer.onChange = { rate = $0 }
        observer.start(guid: 1)
        assert(state.available && state.sampleRates == [44100, 48000] && rate == 48000)
        assert(state.clockSources.map(\.name) == ["Internal", "S/PDIF", "ADAT", "Optical S/PDIF"])
        try observer.setSampleRate(44100)
        assert(state.sampleRate == 44100 && state.pendingDescription == nil)
        try observer.setClockSource(3)
        assert(state.clockSource == 3 && HALFixture.source == 3)
        try observer.setClockSource(5)
        assert(state.clockSource == 5 && HALFixture.source == 5, "Device-specific optical clock item must round-trip")
        try observer.setDefaultBuffer(256)
        assert(state.defaultBufferFrames == 256 && state.bufferFrames == 256)
        let explicitWrites = HALFixture.writes.count
        HALFixture.frames = 64
        HALFixture.emit(HALFixture.device, kAudioDevicePropertyBufferFrameSize)
        assert(state.bufferFrames == 64 && state.defaultBufferFrames == 256 && HALFixture.writes.count == explicitWrites,
               "A DAW's buffer request must be displayed without reasserting the saved default")
        HALFixture.running = 1
        HALFixture.emit(HALFixture.device, kAudioDevicePropertyDeviceIsRunningSomewhere)
        try observer.setDefaultBuffer(128)
        assert(state.defaultBufferFrames == 128 && state.bufferFrames == 64 && HALFixture.writes.count == explicitWrites,
               "A default selected while clients run must not change their active stream")
        HALFixture.running = 0
        HALFixture.emit(HALFixture.device, kAudioDevicePropertyDeviceIsRunningSomewhere)
        assert(state.bufferFrames == 64 && HALFixture.writes.count == explicitWrites,
               "Client stop notifications must not fight the client's buffer decision")
        observer.stop()
        observer.start(guid: 1)
        assert(state.bufferFrames == 128 && state.defaultBufferFrames == 128,
               "A saved default applies once to a newly bound idle device")
        let beforeUnsupported = HALFixture.writes.count
        do { try observer.setSampleRate(96000); fatalError("Unadvertised rates must be refused") } catch is SaffireMixerError {}
        do { try observer.setDefaultBuffer(1024); fatalError("Out-of-range buffers must be refused") } catch is SaffireMixerError {}
        assert(HALFixture.writes.count == beforeUnsupported)
        HALFixture.available = false
        HALFixture.emit(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDevices)
        assert(!state.available && rate == nil)
        observer.stop()
        assert(HALFixture.listeners.isEmpty, "Listeners were not removed: \(HALFixture.listeners.map { ($0.0, $0.1) })")
        print("Audio settings: real HAL setters, advertised rates, source names, client buffer priority, saved defaults and disconnect passed")
    }
}
