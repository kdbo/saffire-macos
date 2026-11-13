// Event-driven nominal rate display; no FireWire reads or recurring timer.
import Foundation
import CoreAudio

protocol SaffireSampleRateObserving: AnyObject {
    var onChange: ((Double?) -> Void)? { get set }
    func start(guid: UInt64)
    func stop()
}

protocol SaffireAudioSettingsManaging: SaffireSampleRateObserving {
    var onSettingsChange: ((SaffireAudioSettingsState) -> Void)? { get set }
    var onSettingsError: ((String) -> Void)? { get set }
    func setSampleRate(_ rate: Double) throws
    func setClockSource(_ source: UInt32) throws
    func setDefaultBuffer(_ frames: UInt32) throws
}

// Start/stop, Core Audio notifications and client callbacks use the main queue.
// Nominal rate, buffer and selector values are observed, never timer-polled.
final class SaffireSampleRateObserver: SaffireAudioSettingsManaging {
    var onChange: ((Double?) -> Void)?
    var onSettingsChange: ((SaffireAudioSettingsState) -> Void)?
    var onSettingsError: ((String) -> Void)?
    private var guid: UInt64?
    private var device: AudioObjectID = kAudioObjectUnknown
    private var clockControl: AudioObjectID = kAudioObjectUnknown
    private var devicesListener: AudioObjectPropertyListenerBlock?
    private var directoryObserver: NSObjectProtocol?
    private var listeners: [(AudioObjectID, AudioObjectPropertySelector, AudioObjectPropertyListenerBlock)] = []
    private var epoch = 0
    private var pendingToken = 0
    private var pending: (selector: AudioObjectPropertySelector, value: Double, text: String)?
    private var bufferDefault = SaffireBufferDefaultPolicy()
    private var state = SaffireAudioSettingsState()
    private let defaults: UserDefaults
    private static let system = AudioObjectID(kAudioObjectSystemObject)
    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    private static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                   mElement: kAudioObjectPropertyElementMain)
    }
    private func read<T>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, into value: inout T) -> Bool {
        var a = Self.address(selector)
        var size = UInt32(MemoryLayout<T>.size)
        return withUnsafeMutableBytes(of: &value) {
            AudioObjectGetPropertyData(object, &a, 0, nil, &size, $0.baseAddress!) == noErr && size == MemoryLayout<T>.size
        }
    }
    private func values<T>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, as: T.Type) -> [T] {
        var a = Self.address(selector)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(object, &a, 0, nil, &size) == noErr,
              size > 0, Int(size) % MemoryLayout<T>.stride == 0 else { return [] }
        let memory = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<T>.alignment)
        defer { memory.deallocate() }
        guard AudioObjectGetPropertyData(object, &a, 0, nil, &size, memory) == noErr else { return [] }
        return Array(UnsafeBufferPointer(start: memory.assumingMemoryBound(to: T.self), count: Int(size) / MemoryLayout<T>.stride))
    }
    private func settable(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> Bool {
        var a = Self.address(selector)
        var result = DarwinBoolean(false)
        return AudioObjectIsPropertySettable(object, &a, &result) == noErr && result.boolValue
    }
    private func set<T>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ value: T) throws {
        var a = Self.address(selector)
        var copy = value
        let status = withUnsafeBytes(of: &copy) {
            AudioObjectSetPropertyData(object, &a, 0, nil, UInt32(MemoryLayout<T>.size), $0.baseAddress!)
        }
        guard status == noErr else {
            throw SaffireMixerError.unavailable("The audio setting was refused (Core Audio \(status)). Stop audio clients before changing the clock, then retry.")
        }
    }
    private var defaultKey: String { String(format: "saffire.defaultBuffer.%016llX", guid ?? 0) }

    func start(guid: UInt64) {
        guard self.guid != guid else { return }
        stop()
        self.guid = guid
        let ticket = epoch
        let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            guard let self, self.epoch == ticket else { return }
            self.bindDevice()
        }
        var property = Self.address(kAudioHardwarePropertyDevices)
        if AudioObjectAddPropertyListenerBlock(Self.system, &property, .main, listener) == noErr { devicesListener = listener }
        // A unit joining or leaving a combined device moves its settings to
        // another Core Audio device.
        directoryObserver = NotificationCenter.default.addObserver(
            forName: .saffireAudioDeviceDirectoryChanged, object: nil, queue: .main) { [weak self] _ in
            guard let self, self.epoch == ticket else { return }
            self.bindDevice()
        }
        bindDevice()
    }
    func stop() {
        epoch += 1
        pendingToken += 1
        pending = nil
        unbindDevice()
        if let listener = devicesListener {
            var a = Self.address(kAudioHardwarePropertyDevices)
            _ = AudioObjectRemovePropertyListenerBlock(Self.system, &a, .main, listener)
        }
        devicesListener = nil
        if let directoryObserver { NotificationCenter.default.removeObserver(directoryObserver) }
        directoryObserver = nil
        guid = nil
        state = SaffireAudioSettingsState()
        onChange?(nil)
        onSettingsChange?(state)
    }
    private func resolveDevice(_ guid: UInt64) -> AudioObjectID {
        guard let name = SaffireAudioDeviceDirectory.shared.uid(for: guid) else { return kAudioObjectUnknown }
        let uid = name as CFString
        var a = Self.address(kAudioHardwarePropertyTranslateUIDToDevice)
        var found = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = withUnsafePointer(to: uid) {
            AudioObjectGetPropertyData(Self.system, &a, UInt32(MemoryLayout<CFString>.size), $0, &size, &found)
        }
        return status == noErr ? found : kAudioObjectUnknown
    }
    private func observe(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) {
        let ticket = epoch
        let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            guard let self, self.epoch == ticket else { return }
            self.publishSettings()
        }
        var a = Self.address(selector)
        if AudioObjectAddPropertyListenerBlock(object, &a, .main, listener) == noErr {
            listeners.append((object, selector, listener))
        }
    }
    private func bindDevice() {
        guard let guid else { return }
        let found = resolveDevice(guid)
        if found == device { publishSettings(); return }
        unbindDevice()
        device = found
        guard found != kAudioObjectUnknown else { publishSettings(); return }
        let saved = defaults.integer(forKey: defaultKey)
        bufferDefault = SaffireBufferDefaultPolicy(frames: saved > 0 && saved <= Int(UInt32.max) ? UInt32(saved) : nil)
        for selector in [kAudioDevicePropertyNominalSampleRate, kAudioDevicePropertyBufferFrameSize,
                         kAudioDevicePropertyDeviceIsRunningSomewhere, kAudioObjectPropertyControlList] { observe(found, selector) }
        publishSettings()
        // One initial default only. Client buffer/rate notifications below do
        // not reapply it, so a later client request has precedence.
        if let frames = bufferDefault.onBind(running: state.running), state.bufferChoices.contains(frames), state.canSetBuffer {
            do { try set(found, kAudioDevicePropertyBufferFrameSize, frames); publishSettings() }
            catch { onSettingsError?(error.localizedDescription) }
        }
    }
    private func unbindDevice() {
        pendingToken += 1
        pending = nil
        for (object, selector, listener) in listeners {
            var a = Self.address(selector)
            _ = AudioObjectRemovePropertyListenerBlock(object, &a, .main, listener)
        }
        listeners.removeAll()
        device = kAudioObjectUnknown
        clockControl = kAudioObjectUnknown
    }
    private func itemName(_ object: AudioObjectID, _ id: UInt32) -> String {
        var a = Self.address(kAudioSelectorControlPropertyItemName)
        var qualifier = id
        var text: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = AudioObjectGetPropertyData(object, &a, UInt32(MemoryLayout<UInt32>.size), &qualifier, &size, &text)
        if status == noErr, let text { return text.takeRetainedValue() as String }
        return "Source \(id)"
    }
    private func publishSettings() {
        guard device != kAudioObjectUnknown else {
            state = SaffireAudioSettingsState()
            onChange?(nil); onSettingsChange?(state)
            return
        }
        var next = SaffireAudioSettingsState(available: true)
        var rate: Float64 = 0
        if read(device, kAudioDevicePropertyNominalSampleRate, into: &rate), rate.isFinite, rate > 0 { next.sampleRate = rate }
        let ranges = values(device, kAudioDevicePropertyAvailableNominalSampleRates, as: AudioValueRange.self)
        next.sampleRates = [32000.0, 44100, 48000, 88200, 96000, 176400, 192000].filter { hz in ranges.contains { $0.mMinimum <= hz && hz <= $0.mMaximum } }
        next.canSetRate = settable(device, kAudioDevicePropertyNominalSampleRate)
        var running: UInt32 = 1 // Unknown running state must not override a client.
        _ = read(device, kAudioDevicePropertyDeviceIsRunningSomewhere, into: &running)
        next.running = running != 0
        var frames: UInt32 = 0
        if read(device, kAudioDevicePropertyBufferFrameSize, into: &frames), frames > 0 { next.bufferFrames = frames }
        var range = AudioValueRange()
        if read(device, kAudioDevicePropertyBufferFrameSizeRange, into: &range) {
            next.bufferChoices = [32, 64, 128, 256, 512, 1024, 2048].filter { Double($0) >= range.mMinimum && Double($0) <= range.mMaximum }
            if let frames = next.bufferFrames, !next.bufferChoices.contains(frames) { next.bufferChoices.append(frames); next.bufferChoices.sort() }
        }
        next.defaultBufferFrames = bufferDefault.frames.flatMap { next.bufferChoices.contains($0) ? $0 : nil } ?? next.bufferFrames
        next.canSetBuffer = settable(device, kAudioDevicePropertyBufferFrameSize)
        let controls = values(device, kAudioObjectPropertyControlList, as: AudioObjectID.self)
        let clock = controls.first { object in
            var kind: AudioClassID = 0
            return read(object, kAudioObjectPropertyClass, into: &kind) && kind == kAudioClockSourceControlClassID
        } ?? kAudioObjectUnknown
        if clock != clockControl {
            for (object, selector, listener) in listeners where object == clockControl {
                var a = Self.address(selector)
                _ = AudioObjectRemovePropertyListenerBlock(object, &a, .main, listener)
            }
            listeners.removeAll { $0.0 == clockControl }
            if clock != kAudioObjectUnknown { observe(clock, kAudioSelectorControlPropertyCurrentItem) }
            clockControl = clock
        }
        if clock != kAudioObjectUnknown {
            var selected: UInt32 = 0
            if read(clock, kAudioSelectorControlPropertyCurrentItem, into: &selected) { next.clockSource = selected }
            next.clockSources = values(clock, kAudioSelectorControlPropertyAvailableItems, as: UInt32.self).map { .init(id: $0, name: itemName(clock, $0)) }
            next.canSetClockSource = settable(clock, kAudioSelectorControlPropertyCurrentItem)
        }
        if let pending {
            let actual: Double? = pending.selector == kAudioDevicePropertyNominalSampleRate ? next.sampleRate :
                (pending.selector == kAudioSelectorControlPropertyCurrentItem ? next.clockSource.map(Double.init) : next.bufferFrames.map(Double.init))
            if actual == pending.value { self.pending = nil }
            else { next.pendingDescription = pending.text }
        }
        state = next
        onChange?(next.sampleRate)
        onSettingsChange?(next)
    }
    private func change<T>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ value: T, numeric: Double, text: String) throws {
        guard pending == nil else { throw SaffireMixerError.unavailable("Wait for the current audio setting to finish.") }
        try set(object, selector, value)
        pendingToken += 1
        let token = pendingToken
        pending = (selector, numeric, text)
        publishSettings()
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
            guard let self, self.pendingToken == token, self.pending != nil else { return }
            self.pending = nil
            self.onSettingsError?("The requested audio setting was not confirmed. The displayed value is the current device setting.")
            self.publishSettings()
        }
    }
    func setSampleRate(_ rate: Double) throws {
        guard state.canSetRate, state.sampleRates.contains(rate) else { throw SaffireMixerError.unavailable("This sample rate is not advertised by the connected audio device.") }
        try change(device, kAudioDevicePropertyNominalSampleRate, Float64(rate), numeric: rate, text: "Applying sample rate…")
    }
    func setClockSource(_ source: UInt32) throws {
        guard state.canSetClockSource, state.clockSources.contains(where: { $0.id == source }) else { throw SaffireMixerError.unavailable("Clock-source selection is not available for this audio device.") }
        try change(clockControl, kAudioSelectorControlPropertyCurrentItem, source, numeric: Double(source), text: "Applying sync source…")
    }
    func setDefaultBuffer(_ frames: UInt32) throws {
        guard state.canSetBuffer, state.bufferChoices.contains(frames) else { throw SaffireMixerError.unavailable("This audio buffer is outside the device's supported range.") }
        if !state.running { try change(device, kAudioDevicePropertyBufferFrameSize, frames, numeric: Double(frames), text: "Applying default buffer…") }
        _ = bufferDefault.choose(frames, running: state.running)
        defaults.set(Int(frames), forKey: defaultKey)
        publishSettings()
    }
    deinit { stop() }
}
