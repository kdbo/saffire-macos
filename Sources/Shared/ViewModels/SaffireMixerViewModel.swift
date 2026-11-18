// Modified by saffire-macos: responsive UI with serialized, coalesced writes.
import Foundation
import Combine

// Meter publication invalidates only meter subviews, not the whole console and
// its live drag gestures. All access is on the main queue, as in the view model.
final class SaffireMeterState: ObservableObject {
    struct Reading: Equatable {
        var levels = SaffireMeterLevels()
        var available = false
    }
    @Published private(set) var reading = Reading()
    private var lastSampleTime: TimeInterval?
    var levels: SaffireMeterLevels { reading.levels }
    var available: Bool { reading.available }

    func update(_ sample: SaffireMeterLevels,
                at time: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        let elapsed = lastSampleTime.map { max(0, time - $0) } ?? 0
        let next = Reading(levels: levels.following(sample, elapsed: elapsed), available: true)
        lastSampleTime = time
        if reading != next { reading = next }
    }
    func clear() {
        lastSampleTime = nil
        if reading != Reading() { reading = Reading() }
    }
}

// The console observes this projection; the monitor panel observes the model
// directly. Monitor-only updates must not rebuild native source menus.
@MainActor final class SaffireMixerPresentation:ObservableObject {
    let objectWillChange=ObservableObjectPublisher()
    let model:SaffireMixerViewModel
    private var observer:AnyCancellable?
    init(_ model:SaffireMixerViewModel) {
        self.model=model
        observer=model.objectWillChange.sink { [weak self,weak model] in
            guard model?.publishingMonitorOnly==false else {return}
            self?.objectWillChange.send()
        }
    }
}

@MainActor final class SaffireMixerViewModel: ObservableObject {
    @Published var isSaving = false
    @Published var saveMessage: String?
    private(set) var publishingMonitorOnly=false
    @Published var snapshot: SaffireMixerSnapshot?
    // Published by hand: a held fader stream starts quietly, because any
    // published change redraws the whole console (~450 ms on hardware).
    // Observers see the stream end when the fader is released.
    private var quietLoading = false
    private let loadingSubject = CurrentValueSubject<Bool, Never>(false)
    var isLoading = false {
        willSet { if !quietLoading, newValue != isLoading { objectWillChange.send() } }
        didSet { if !quietLoading, oldValue != isLoading { loadingSubject.send(isLoading) } }
    }
    var isLoadingPublisher: AnyPublisher<Bool, Never> { loadingSubject.eraseToAnyPublisher() }
    /// Busy as the console shows it: reading, writing or saving, once that has
    /// lasted 0.4 s, and idle at once. A turning knob makes a stream of short
    /// writes; shown directly they dimmed the link and header buttons on and
    /// off. Those actions still refuse while busy (pendingCount, isLoading).
    var shownBusyPublisher: AnyPublisher<Bool, Never> {
        loadingSubject.combineLatest($pendingCount, $isSaving)
            .map { $0 || $1 > 0 || $2 }
            .removeDuplicates()
            .map { busy -> AnyPublisher<Bool, Never> in
                busy ? Just(true).delay(for: .milliseconds(400), scheduler: DispatchQueue.main).eraseToAnyPublisher()
                     : Just(false).eraseToAnyPublisher()
            }
            .switchToLatest()
            .removeDuplicates()
            .eraseToAnyPublisher()
    }
    @Published var pendingCount = 0
    @Published var errorMessage: String?
    @Published var lastUpdateTime: Date?
    @Published var layout = SaffireConsoleLayout()
    let meterState = SaffireMeterState()
    let effects = SaffireEffectsStore()
    var meters: SaffireMeterLevels { meterState.levels }
    var metersAvailable: Bool { meterState.available }
    @Published private(set) var coreAudioSampleRate: Double?
    @Published private(set) var audioSettings = SaffireAudioSettingsState()
    @Published private(set) var settingsError: String?
    @Published private(set) var clockLocked: Bool?
    @Published private(set) var clockSource: UInt32?
    private var clockReadActive = false
    private var lastClockRead: TimeInterval = 0
    @Published var mutedStrips: Set<String> = []
    @Published var soloStrips: Set<String> = []
    @Published var mutedMixes: Set<Int> = []
    // Published by hand so a moving master fader can update it quietly.
    private var quietMasterUpdate = false
    var masterLevels: [Int: Double] = [:] {
        willSet { if !quietMasterUpdate { objectWillChange.send() } }
    }
    private var consoleMatrix: Data?
    private var layoutGUID: UInt64?
    private var lastMonitorLevel: Int?
    private var pflSession: SaffirePFLSession?
    private var afterPFL: (() -> Void)?
    private var meterTimer: Timer?
    private var meterReadActive = false
    private var meterEpoch = 0
    private var visible = false
    private let connector: ASFWDriverConnector
    /// For views with their own driver calls (the interface's name).
    var driverConnector: ASFWDriverConnector { connector }
    private let selectedDeviceGUID: UInt64?
    private let sampleRateObserver: SaffireSampleRateObserving
    private let queue = DispatchQueue(label: "be.kdbo.saffire.mixer")
    private var connectionObserver: AnyCancellable?
    private var diceNotificationObserver:AnyCancellable?
    private var monitorReadRequested=false
    private var monitorReadActive=false
    private var monitorSequence:UInt64=0
    // These fields are accessed only on the main queue.
    private var confirmed: SaffireMixerSnapshot?
    private var pending = SaffireEditQueue()
    private var active: SaffireEdit?
    private var activeLiveGain: SaffireLiveGainTarget?
    private var smoothPendingKeys: Set<String> = []
    // Queued edits from a fader that is still being dragged: their stream is
    // held open and starts without republishing the console.
    private var heldPendingKeys: Set<String> = []
    private var stripPositions: [String: (db: Double, pan: Double)] = [:]
    private var epoch = 0
    private var routingRefreshRequested = false

    init(connector: ASFWDriverConnector,
         sampleRateObserver: SaffireSampleRateObserving? = nil, deviceGUID: UInt64? = nil) {
        self.connector = connector
        self.selectedDeviceGUID = deviceGUID
        let sampleRateObserver = sampleRateObserver ?? SaffireSampleRateObserver()
        self.sampleRateObserver = sampleRateObserver
        effects.onReadRequested = { [weak self] in self?.refreshEffects() }
        effects.onEdit = { [weak self] change in
            guard let self,!self.isSaving,!self.routingRefreshRequested,self.confirmed != nil else {return false}
            self.change(.effects(change));return true
        }

        sampleRateObserver.onChange = { [weak self] rate in
            guard let self, self.visible else { return }
            if self.coreAudioSampleRate != rate {
                self.coreAudioSampleRate = rate
                if let rate, let bank = SaffireRateBank(rateHz: rate), let state = self.confirmed,
                   (state.rateBank != bank || state.device.modelId==8) { self.requestRoutingRefresh() }
            }
        }
        if let settings = sampleRateObserver as? SaffireAudioSettingsManaging {
            settings.onSettingsChange = { [weak self] state in
                guard let self, self.visible else { return }
                if self.audioSettings != state { self.audioSettings = state }
                self.lastClockRead = 0
            }
            settings.onSettingsError = { [weak self] in self?.settingsError = $0 }
        }
        diceNotificationObserver=connector.diceNotificationSubject.receive(on:DispatchQueue.main).sink { [weak self] event in
            guard let self,self.visible,let state=self.confirmed,event.guid==state.device.guid,
                  event.generation==state.device.generation,event.bits & DiceDeviceNotification.monitorMask != 0,
                  event.sequence>self.monitorSequence else {return}
            self.monitorSequence=event.sequence
            self.monitorReadRequested=true
            self.refreshMonitorStatusIfNeeded()
        }
        connectionObserver = connector.$isConnected.receive(on: DispatchQueue.main).sink { [weak self] connected in
            if !connected { self?.invalidate() }
            else if self?.visible == true { self?.refresh() }
        }
    }
    private func invalidate() {
        closePFL()
        afterPFL = nil
        sampleRateObserver.stop()
        coreAudioSampleRate = nil
        audioSettings = SaffireAudioSettingsState()
        settingsError = nil
        clockLocked = nil
        clockSource = nil
        clockReadActive = false
        lastClockRead = 0
        monitorReadRequested=false;monitorReadActive=false;monitorSequence=0
        routingRefreshRequested = false
        isSaving = false
        saveMessage = nil
        consoleMatrix = nil
        snapshotFileURL=nil;snapshotTemplate=nil
        layoutGUID = nil
        lastMonitorLevel = nil
        meterEpoch += 1
        meterState.clear()
        effects.clear()
        mutedStrips = []; soloStrips = []; mutedMixes = []
        masterLevels = [:]
        epoch += 1
        pending.clear()
        activeLiveGain?.cancel()
        activeLiveGain = nil
        smoothPendingKeys.removeAll()
        heldPendingKeys.removeAll()
        stripPositions.removeAll()
        active = nil
        confirmed = nil
        snapshot = nil
        pendingCount = 0
        isLoading = false
    }
    // A retry reads only FX/clock registers. It must not restore PFL routes,
    // initialize DSP parameters or refresh the whole mixer presentation.
    private func refreshEffects() {
        guard !isSaving,!isLoading,pendingCount==0,let state=confirmed else {return}
        let ticket=epoch,connector=connector
        isLoading=true;errorMessage=nil
        queue.async { [weak self] in
            let result=Result {
                try connector.saffireEffectsCheckClock(state)
                let hardware=try connector.readSaffireEffects(state)
                try connector.saffireEffectsCheckClock(state)
                return hardware
            }
            DispatchQueue.main.async {
                guard let self,self.epoch==ticket else {return}
                self.isLoading=false
                switch result {
                case .success(let hardware):
                    self.confirmed?.effectsHardware=hardware
                    self.publishPreview()
                case .failure(let error):
                    self.errorMessage="Could not read FX from hardware: \(error.localizedDescription)"
                }
            }
        }
    }
    func refresh() {
        guard !isSaving else { return }
        saveMessage = nil
        guard !isLoading else { return }
        let ticket = epoch
        let connector = connector
        let guid = confirmed?.device.guid ?? selectedDeviceGUID
        let pfl = pflSession
        isLoading = true
        errorMessage = nil
        queue.async { [weak self] in
            let result = Result {
                let state = try connector.readSaffireMixer(guid: guid)
                return try pfl?.refresh(connector,state) ?? SaffirePFLSession.recover(connector,state)
            }
            DispatchQueue.main.async {
                guard let self, self.epoch == ticket else { return }
                self.isLoading = false
                switch result {
                case .success(let state):
                    self.adoptConsole(state)
                    self.confirmed = state
                    self.routingRefreshRequested = false
                    self.lastUpdateTime = Date()
                    self.publishPreview()
                    self.startNext()
                case .failure(let error):
                    self.invalidate()
                    self.errorMessage = error.localizedDescription
                }
            }
        }
    }
    // SAFFIRE_CONTROL_TIMING=1: one line per fader update, to show whether a
    // drag's pointer moves reach the live gain stream or where they stop.
    private static let traceControls = ProcessInfo.processInfo.environment["SAFFIRE_CONTROL_TIMING"] == "1"
    private func traceControl(_ event: @autoclosure () -> String) {
        guard Self.traceControls else { return }
        print(String(format: "[SaffireControl] control t=%.1fms ", ProcessInfo.processInfo.systemUptime * 1000) + event())
    }
    /// `publish: false` (a fader being dragged) hands a live gain update to
    /// the running stream without republishing the snapshot: redrawing the
    /// whole console took ~450 ms per pointer move on hardware, so pointer
    /// moves and the stream's completion queued behind it.
    func change(_ edit: SaffireEdit, smoothGain: Bool = false, publish: Bool = true) {
        guard !isSaving, !routingRefreshRequested else {
            traceControl("\(edit.key) dropped saving=\(isSaving) routingRefresh=\(routingRefreshRequested)")
            return
        }
        // Assigning a @Published value republishes the whole console even when
        // it does not change; a fader calls this for every pointer move.
        if saveMessage != nil { saveMessage = nil }
        guard confirmed != nil else { traceControl("\(edit.key) dropped: no snapshot"); return }
        if case .pfl = edit, pflSession == nil { pflSession = SaffirePFLSession() }
        if case .matrix(let key, let cells) = edit,
           let current = active, case .matrix(let activeKey, _) = current, key == activeKey,
           let live = activeLiveGain {
            do {
                if let latest = try live.update(cells) {
                    traceControl("\(edit.key) live update cells=\(cells.count)")
                    active = .matrix(key, latest)
                    // A dragged fader keeps its stream through pauses; the
                    // release commit lets it settle and close.
                    if publish { live.release() } else { live.hold() }
                    // Mute/solo/clear on this bus supersede the moving fader;
                    // never finish an obsolete gain increase before muting.
                    if !smoothGain { live.freeze() }
                    if publish { publishPreview() }
                    return
                }
            } catch {
                invalidate()
                errorMessage = error.localizedDescription
                return
            }
        }
        // Other controls get their turn after the last accepted gain has been
        // reached; a continuously moving pointer must not starve mute/routing.
        traceControl("\(edit.key) queued smooth=\(smoothGain) active=\(active?.key ?? "none") live=\(activeLiveGain != nil) loading=\(isLoading) pending=\(pending.waiting.count)")
        activeLiveGain?.freeze()
        if smoothGain { smoothPendingKeys.insert(edit.key) }
        else { smoothPendingKeys.remove(edit.key) }
        if smoothGain && !publish { heldPendingKeys.insert(edit.key) }
        else { heldPendingKeys.remove(edit.key) }
        pending.enqueue(edit)
        if publish { publishPreview() }
        startNext()
    }
    private func publishPreview() {
        guard var preview = confirmed else { return }
        do {
            if let active { try preview.preview(active) }
            for edit in pending.waiting { try preview.preview(edit) }
            snapshot = preview
            if active == nil && pending.waiting.isEmpty { effects.adopt(preview) }
            let count = pending.waiting.count + (active == nil ? 0 : 1)
            if pendingCount != count { pendingCount = count }
        } catch {
            invalidate()
            errorMessage = error.localizedDescription
        }
    }
    private func startNext() {
        if !isLoading, pending.waiting.isEmpty, let work = afterPFL {
            afterPFL = nil
            work()
            return
        }
        if routingRefreshRequested && !isLoading && !isSaving {
            refresh()
            return
        }
        guard !isLoading, let baseline = confirmed, let edit = pending.pop() else { return }
        traceControl("\(edit.key) start live=\(smoothPendingKeys.contains(edit.key))")
        active = edit
        if case .effects(let change)=edit,change.previous.dspMode != change.current.dspMode {
            effects.setSwitchingMode(change.current.dspMode)
            meterEpoch += 1
            meterState.clear()
        }
        activeLiveGain = nil
        if smoothPendingKeys.remove(edit.key) != nil, case .matrix(_, let cells) = edit {
            do { activeLiveGain = try SaffireLiveGainTarget(cells) }
            catch { invalidate(); errorMessage = error.localizedDescription; return }
        }
        // A drag republishes the console once, when the fader is released.
        let held = heldPendingKeys.remove(edit.key) != nil && activeLiveGain != nil
        if held { activeLiveGain?.hold() }
        quietLoading = held
        isLoading = true
        quietLoading = false
        if errorMessage != nil { errorMessage = nil }
        if !held { publishPreview() }
        let ticket = epoch
        let connector = connector
        let pfl = pflSession
        let complete: @Sendable (Result<SaffireMixerSnapshot, Error>) -> Void = { [weak self] result in
            let result = result.map { pfl?.decorate($0) ?? $0 }
            DispatchQueue.main.async {
                guard let self, self.epoch == ticket else { return }
                self.effects.setSwitchingMode(nil)
                self.active = nil
                self.activeLiveGain = nil
                self.isLoading = false
                switch result {
                case .success(let state):
                    if self.confirmed?.routes != state.routes { self.meterState.clear() }
                    self.confirmed = state
                    self.lastUpdateTime = Date()
                    self.publishPreview()
                    self.startNext()
                case .failure(let error):
                    // Do not issue queued changes against an uncertain device state.
                    self.invalidate()
                    self.errorMessage = error.localizedDescription + " Pending changes were cancelled."
                }
            }
        }
        if let live = activeLiveGain {
            connector.streamSaffireGains(live, cached: baseline, on: queue, completion: complete)
        } else {
            queue.async {
                complete(Result {
                    if let pfl { return try pfl.apply(edit,connector:connector,snapshot:baseline) }
                    return try connector.changeSaffireMixer(edit, guid: baseline.device.guid, cached: baseline)
                })
            }
        }
    }
    // File operations share the serial device queue and require an idle editor.
    @Published var snapshotFileURL: URL?
    private var snapshotTemplate: Data?
    var snapshotEffectsProvider:(() -> SaffireEffectsSession?)?
    var onSnapshotEffectsLoaded:((SaffireEffectsSession) -> Void)?
    var canUseSnapshotFile: Bool {confirmed != nil && !isSaving && !isLoading && pendingCount==0 && !routingRefreshRequested}
    private func fileConsole(_ state:SaffireMixerSnapshot) -> SaffireSnapshotConsole {
        .init(layout:layout,matrix:consoleMatrix ?? state.mixer,muted:mutedStrips,solo:soloStrips,mutedMixes:mutedMixes,master:masterLevels)
    }
    func saveSnapshot(to url:URL) {
        guard canUseSnapshotFile,let state=confirmed else {return}
        let console=fileConsole(state),fx=snapshotEffectsProvider?() ?? (effects.ready ? effects.session:nil),template=snapshotTemplate
        let ticket=epoch;isSaving=true;saveMessage=nil;errorMessage=nil
        queue.async { [weak self] in
            let result=Result { () -> Data in
                let data=try SaffireSnapshotFile.encode(state:state,console:console,effects:fx,name:url.deletingPathExtension().lastPathComponent,template:template)
                try data.write(to:url,options:.atomic);return data
            }
            DispatchQueue.main.async {
                guard let self,self.epoch==ticket else {return};self.isSaving=false
                switch result {
                case .success(let data):self.snapshotFileURL=url;self.snapshotTemplate=data;self.saveMessage="Snapshot saved to \(url.lastPathComponent)."
                case .failure(let error):self.errorMessage=error.localizedDescription
                };self.startNext()
            }
        }
    }
    func openSnapshot(from url:URL) {
        guard canUseSnapshotFile,let state=confirmed else {return}
        let ticket=epoch,model=state.device.modelId
        isSaving=true;isLoading=true;errorMessage=nil;saveMessage=nil
        queue.async { [weak self] in
            let parsed=Result {try SaffireSnapshotFile(data:Data(contentsOf:url,options:.mappedIfSafe),modelID:model)}
            DispatchQueue.main.async {
                guard let self,self.epoch==ticket else {return}
                switch parsed {
                case .success(let file):self.applySnapshot(file,url:url,ticket:ticket)
                case .failure(let error):self.isSaving=false;self.isLoading=false;self.errorMessage=error.localizedDescription
                }
            }
        }
    }
    private func applySnapshot(_ file:SaffireSnapshotFile,url:URL,ticket:Int) {
        guard let initial=confirmed else {isSaving=false;isLoading=false;return}
        if snapshotEffectsProvider == nil,file.effects?.dspMode == "VRM",effects.library == nil {
            effects.loadBundledLibrary()
        }
        // HAL changes must run on the main actor; wait for their device readback
        // on the worker before validating any model/rate-specific endpoints.
        do {
            let rateMatches=displayedSampleRate==file.sampleRate
            let clockMatches=initial.global.clockSourceIndex==file.clockSource
            if !rateMatches || !clockMatches {
                guard let manager=sampleRateObserver as? SaffireAudioSettingsManaging else {throw SaffireMixerError.unavailable("Select the snapshot sample rate and clock source before opening it.")}
                if !clockMatches {
                    guard audioSettings.canSetClockSource,audioSettings.clockSources.contains(where:{$0.id==file.clockSource}) else {throw SaffireMixerError.unavailable("The snapshot clock source is unavailable.")}
                }
                if !rateMatches {
                    guard audioSettings.canSetRate,audioSettings.sampleRates.contains(file.sampleRate) else {throw SaffireMixerError.unavailable("The snapshot sample rate is unavailable while this device is in use.")}
                }
                // Restore a temporary PFL route in its current rate bank first.
                if initial.pflInputs != nil {throw SaffireMixerError.unavailable("Turn PFL off before opening a snapshot with a different clock or sample rate.")}
                if !clockMatches {try manager.setClockSource(file.clockSource)}
                if !rateMatches {try manager.setSampleRate(file.sampleRate)}
            }
        } catch {isSaving=false;isLoading=false;errorMessage=error.localizedDescription;return}
        let connector=connector,pfl=pflSession,library=effects.library,previousFX=effects.session
        let simulatedEffects=snapshotEffectsProvider != nil
        queue.async { [weak self] in
            let result=Result { () -> SaffireMixerSnapshot in
                var fresh=try connector.readSaffireMixer(guid:initial.device.guid)
                for _ in 0..<40 {
                    if fresh.global.sourceLocked, fresh.global.clockSourceIndex==file.clockSource,Int(fresh.global.nominalRateIndex)<SaffireSnapshotFile.rates.count,SaffireSnapshotFile.rates[Int(fresh.global.nominalRateIndex)]==file.sampleRate {break}
                    Thread.sleep(forTimeInterval:0.05);fresh=try connector.readSaffireMixer(guid:initial.device.guid)
                }
                try file.validate(for:fresh,requireEffectsHardware:!simulatedEffects)
                guard fresh.device.generation==initial.device.generation,fresh.global.clockSourceIndex==file.clockSource else {throw SaffireMixerError.unavailable("Device connection or clock changed while opening the snapshot. Try again after the device has settled.")}
                if let target=file.effects,let hw=fresh.effectsHardware {
                    let edit=SaffireEffectsChange(previous:previousFX,current:target,forceFX:target.dspMode=="FX",library:library)
                    _ = try SaffireEffectsCodec.plan(edit,hardware:hw)
                }
                if let pfl {fresh=try pfl.apply(.pfl(nil),connector:connector,snapshot:fresh)}
                func apply(_ edit:SaffireEdit) throws {fresh=try connector.changeSaffireMixer(edit,guid:fresh.device.guid,cached:fresh)}
                // Validate the whole document before writing; mute the monitor
                // group while changing routes and coefficients, then restore it.
                try apply(.masterMute(true))
                fresh=try connector.changeSaffireMixer(.matrix("snapshot",file.console.effectiveCells(includeHiddenMixes:file.modelID==8)),guid:fresh.device.guid,cached:fresh,restoringSnapshot:true)
                fresh=try connector.changeSaffireMixer(.routes(file.routes),guid:fresh.device.guid,cached:fresh,restoringSnapshot:true)
                for edit in file.customEdits {try apply(edit)}
                if !simulatedEffects,let target=file.effects {try apply(.effects(.init(previous:previousFX,current:target,forceFX:target.dspMode=="FX",library:library)))}
                for (i,mode) in file.monitorModes.enumerated() {
                    try apply(.mute(i,true))
                    try apply(.assignMute(i,mode==1));try apply(.assignDim(i,mode==1))
                    try apply(.level(i,mode==0 ? 127:Int(max(0,min(127,127+file.monitorDB.rounded())))))
                    try apply(.mute(i,mode == -1))
                    if [5,6,222].contains(initial.device.modelId) {try apply(.hardwareControl(i,file.hardwareControl && mode==1))}
                }
                try apply(.masterDim(false));try apply(.masterMute(false))
                return fresh
            }
            DispatchQueue.main.async {
                guard let self,self.epoch==ticket else {return};self.isSaving=false;self.isLoading=false
                switch result {
                case .success(let state):
                    self.confirmed=state;self.layout=file.console.layout;self.layoutGUID=state.device.guid
                    self.consoleMatrix=file.console.matrix;self.stripPositions.removeAll()
                    self.mutedStrips=file.console.muted;self.soloStrips=file.console.solo;self.mutedMixes=file.console.mutedMixes;self.masterLevels=file.console.master
                    self.lastMonitorLevel=Int(max(0,min(127,127+file.monitorDB.rounded())))
                    self.rememberLayout();self.effects.adopt(state);self.publishPreview()
                    if let fx=file.effects {self.onSnapshotEffectsLoaded?(fx)}
                    self.snapshotTemplate=file.data;self.snapshotFileURL=url
                    self.saveMessage="Opened \(url.lastPathComponent). Use Save To Device to store these settings in hardware."
                case .failure(let error):
                    self.refresh()
                    self.errorMessage="Snapshot could not be fully applied: \(error.localizedDescription) Read the device state before continuing."
                };self.startNext()
            }
        }
    }

    func saveToDevice() {
        guard !isLoading, !isSaving, pendingCount == 0,
              let state = confirmed, state.caps.storageAvailable else { return }
        isSaving = true
        isLoading = true
        saveMessage = nil
        errorMessage = nil
        let ticket = epoch
        let connector = connector
        let library=effects.library
        let pfl=pflSession
        queue.async { [weak self] in
            let result = Result {
                let save = {
                    try connector.saveSaffireEffectsToDevice(state,library:library)
                    try connector.saveSaffireToDevice(guid: state.device.guid)
                }
                if let pfl {try pfl.saving(connector,snapshot:state,work:save)}
                else {try save()}
            }
            DispatchQueue.main.async {
                guard let self, self.epoch == ticket else { return }
                self.isSaving = false
                self.isLoading = false
                switch result {
                case .success:
                    self.saveMessage = "Device confirmed saving settings to flash."
                    self.startNext()
                case .failure(let error):
                    self.invalidate()
                    self.errorMessage = error.localizedDescription
                }
            }
        }
    }
    func startAutoRefresh() {
        visible = true
        if let state = confirmed { sampleRateObserver.start(guid: state.device.guid) }
        refresh()
        guard meterTimer == nil else { return }
        let timer = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in
            DispatchQueue.main.async { self?.refreshMeters() }
        }
        timer.tolerance = 0.005
        RunLoop.main.add(timer, forMode: .common)
        meterTimer = timer
    }
    func stopAutoRefresh() {
        closePFL()
        visible = false
        activeLiveGain?.freeze()
        meterEpoch += 1
        meterState.clear()
        sampleRateObserver.stop()
        coreAudioSampleRate = nil
        meterTimer?.invalidate()
        meterTimer = nil
    }
    private func closePFL() {
        guard let pfl=pflSession else { return }
        pflSession=nil;pfl.close()
        guard let state=confirmed else { return }
        let connector=connector,ticket=epoch
        queue.async { [weak self] in
            let result=try? pfl.restore(connector,guid:state.device.guid)
            DispatchQueue.main.async {
                guard let self,self.epoch==ticket,!self.visible,let result else {return}
                self.confirmed=result;self.publishPreview()
            }
        }
    }
    deinit {
        activeLiveGain?.freeze();meterTimer?.invalidate();sampleRateObserver.stop()
        if let pfl=pflSession,let state=confirmed {
            pfl.close();let connector=connector
            queue.async {_ = try? pfl.restore(connector,guid:state.device.guid)}
        }
    }

    var displayedSampleRate: Double {
        coreAudioSampleRate ?? Double(snapshot?.global.measuredRate ?? 0)
    }
    var sampleRateText: String {
        (displayedSampleRate / 1000).formatted(.number.precision(.fractionLength(0...3)))
    }

    private func adoptConsole(_ state: SaffireMixerSnapshot) {
        clockLocked = state.global.sourceLocked
        clockSource = state.global.clockSourceIndex
        lastClockRead = ProcessInfo.processInfo.systemUptime
        if confirmed?.routes != state.routes { meterState.clear() }
        if visible { sampleRateObserver.start(guid: state.device.guid) }
        if layoutGUID != state.device.guid {
            stripPositions.removeAll()
            layoutGUID = state.device.guid
            lastMonitorLevel = nil
            layout = SaffireConsoleLayout.load(guid: state.device.guid)
            mutedStrips = []; soloStrips = []; mutedMixes = []; masterLevels = [:]
            consoleMatrix = state.mixer
        } else if active == nil && pending.waiting.isEmpty &&
                    mutedStrips.isEmpty && soloStrips.isEmpty && mutedMixes.isEmpty &&
                    masterLevels.values.allSatisfy({ $0 == 0 }) {
            stripPositions.removeAll()
            consoleMatrix = state.mixer
        }
        layout.mixCountLimit = Int(state.caps.mixerOutputCount)
        if state.device.modelId==8,state.caps.mixerOutputCount==10 {
            layout.stereoMixes.insert(8)
            layout.mixNames[8]="Reverb Send"
        }
    }
    private func refreshMeters() {
        // Drain an event latched during a busy edit/save. No device read is
        // performed here unless an actual monitor notification requested it.
        refreshMonitorStatusIfNeeded()
        refreshClockStatusIfDue()
        // Simple edits and meter reads share the serial I/O queue. Let one
        // bounded peak read interleave with continuous fader changes rather
        // than freezing meters until the drag ends. Refresh/routing/flash save
        // still take precedence. Never enqueue more than one meter read.
        guard visible, effects.switchingMode == nil, !meterReadActive, !isSaving,
              (!isLoading || active != nil), active?.isRoute != true,
              !pending.waiting.contains(where: { $0.isRoute }),
              let state = confirmed else { return }
        meterReadActive = true
        let ticket = epoch
        let meterTicket = meterEpoch
        let connector = connector
        queue.async { [weak self] in
            let result = Result { try connector.readSaffireMeters(state) }
            let reduction = state.device.modelId == 8 ? (try? connector.readSaffireGainReduction(state)) : nil
            DispatchQueue.main.async {
                guard let self else { return }
                self.meterReadActive = false
                guard self.epoch == ticket, self.meterEpoch == meterTicket, self.visible,
                      self.confirmed?.device.guid == state.device.guid,
                      self.confirmed?.device.generation == state.device.generation,
                      self.confirmed?.routes == state.routes else { return }
                if let reduction {self.effects.setGainReduction(reduction)}
                switch result {
                case .success(let levels): self.meterState.update(levels)
                case .failure: self.meterState.clear()
                }
            }
        }
    }

    private func publishMonitorPreview() {
        publishingMonitorOnly=true
        defer {publishingMonitorOnly=false}
        publishPreview()
    }

    private func refreshMonitorStatusIfNeeded() {
        guard monitorReadRequested,!monitorReadActive,visible,!isLoading,!isSaving,
              active==nil,pendingCount==0,let state=confirmed else {return}
        monitorReadRequested=false;monitorReadActive=true
        let ticket=epoch,connector=connector
        queue.async { [weak self] in
            let result=Result {try connector.readSaffireOutputs(state)}
            DispatchQueue.main.async {
                guard let self,self.epoch==ticket else {return}
                self.monitorReadActive=false
                guard self.visible,self.confirmed?.device.guid==state.device.guid,
                      self.confirmed?.device.generation==state.device.generation else {return}
                if case .success(let outputs)=result {
                    if self.active==nil,self.pendingCount==0,!self.isLoading,!self.isSaving,
                       self.confirmed?.outputs.raw==state.outputs.raw {
                        let changed = !outputs.sameControls(as:state.outputs)
                        // Keep fresh raw words for later read/modify/write, but
                        // do not redraw menus for reserved/telemetry changes.
                        self.confirmed?.outputs=outputs
                        if changed {self.publishMonitorPreview()}
                    } else {self.monitorReadRequested=true}
                } else {self.errorMessage="Could not read the changed hardware monitor status. Refresh to retry."}
                self.refreshMonitorStatusIfNeeded()
            }
        }
    }

    private func refreshClockStatusIfDue() {
        let now = ProcessInfo.processInfo.systemUptime
        guard visible, !isLoading, !isSaving, active == nil, pendingCount == 0,
              !clockReadActive, now - lastClockRead >= 0.5, let state = confirmed else { return }
        clockReadActive = true
        lastClockRead = now
        let ticket = epoch
        let connector = connector
        queue.async { [weak self] in
            let result = Result { try connector.readSaffireClockStatus(state) }
            DispatchQueue.main.async {
                guard let self, self.epoch == ticket else { return }
                self.clockReadActive = false
                guard self.visible,self.confirmed?.device.guid==state.device.guid,
                      self.confirmed?.device.generation==state.device.generation else { return }
                if case .success(let global) = result {
                    if self.clockLocked != global.sourceLocked { self.clockLocked = global.sourceLocked }
                    if self.clockSource != global.clockSourceIndex { self.clockSource = global.clockSourceIndex }
                    let bank = SaffireRateBank(rateIndex: global.sourceLocked ? global.nominalRateIndex : global.clockRateIndex)
                    // The menus use confirmed.global, not the separate header
                    // indicator. A snapshot read while a new rate is settling
                    // must be refreshed when lock returns, even in the same bank.
                    if self.confirmed?.global.sourceLocked != global.sourceLocked ||
                       (bank != nil && self.confirmed?.rateBank != bank) ||
                       (state.device.modelId==8 && self.confirmed?.global.nominalRateIndex != global.nominalRateIndex) {
                        self.requestRoutingRefresh()
                    }
                } else {
                    self.clockLocked = nil
                }
            }
        }
    }
    private func requestRoutingRefresh() {
        guard !isSaving,!routingRefreshRequested else { return }
        routingRefreshRequested = true
        // Queued routes may refer to an old bank or an unlocked clock.
        // Let an acknowledged in-flight edit settle, then re-read device state.
        pending.clear()
        smoothPendingKeys.removeAll()
        heldPendingKeys.removeAll()
        activeLiveGain?.freeze()
        startNext()
    }
    func setSampleRate(_ rate: Double) { changeAudioSetting { try $0.setSampleRate(rate) } }
    func setClockSource(_ source: UInt32) { changeAudioSetting { try $0.setClockSource(source) } }
    func setDefaultBuffer(_ frames: UInt32) { changeAudioSetting { try $0.setDefaultBuffer(frames) } }
    private func changeAudioSetting(_ work: @escaping (SaffireAudioSettingsManaging) throws -> Void) {
        settingsError = nil
        if confirmed?.pflInputs != nil || active?.key == "pfl" || pending.waiting.contains(where: { $0.key == "pfl" }) {
            afterPFL = { [weak self] in self?.changeAudioSetting(work) }
            change(.pfl(nil))
            return
        }
        guard let manager = sampleRateObserver as? SaffireAudioSettingsManaging else {
            settingsError = "Audio settings are unavailable."
            return
        }
        do { try work(manager); lastClockRead = 0 }
        catch { settingsError = error.localizedDescription }
    }

    func stripKey(mix: Int, input: Int) -> String { "\(layout.mix(mix)[0]):\(input)" }
    private func positionKey(mix: Int, inputs: [Int]) -> String {
        "\(layout.mix(mix)[0]):" + inputs.map { String($0) }.joined(separator: ",")
    }
    func strip(mix: Int, inputs: [Int]) -> (db: Double, pan: Double) {
        if let position = stripPositions[positionKey(mix: mix, inputs: inputs)] { return position }
        guard let state = snapshot else { return (-60, 0) }
        return SaffireConsole.strip(outputs: layout.mix(mix), inputs: inputs, mixer: consoleMatrix ?? state.mixer)
    }
    func inputName(_ inputs: [Int], state: SaffireMixerSnapshot) -> String {
        layout.channelNames[inputs[0]] ?? SaffireConsole.inputName(inputs, state: state)
    }
    private func rememberLayout() { if let guid = layoutGUID { layout.save(guid: guid) } }
    func renameInput(_ input: Int, name: String) {
        let value = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(32))
        layout.channelNames[input] = value.isEmpty ? nil : value
        rememberLayout()
    }
    func renameMix(_ output: Int, name: String) {
        let value = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(32))
        layout.mixNames[output] = value.isEmpty ? nil : value
        rememberLayout()
    }
    func toggleStereoInput(_ input: Int, mix: Int) {
        guard !isSaving, !isLoading, pendingCount == 0, let state = snapshot else { return }
        stripPositions.removeAll()
        let pair = input / 2 * 2
        var affected = Set(layout.mixes.map { $0[0] }.filter { base in
            [pair, pair + 1].contains { input in
                let key = stripKey(mix: base, input: input)
                return mutedStrips.contains(key) || soloStrips.contains(key)
            }
        })
        // Preserve the two diagonal gains and clear only the cross-feeds when
        // making a stereo input. This takes effect without touching the fader.
        layout.toggleInput(pair)
        for group in layout.mixes {
            mutedStrips.remove(stripKey(mix: group[0], input: pair))
            mutedStrips.remove(stripKey(mix: group[0], input: pair + 1))
            soloStrips.remove(stripKey(mix: group[0], input: pair))
            soloStrips.remove(stripKey(mix: group[0], input: pair + 1))
        }
        rememberLayout()
        if consoleMatrix == nil { consoleMatrix = state.mixer }
        if layout.stereoInputs.contains(pair) {
            for outputs in layout.mixes where outputs.count == 2 {
                if separateStereo(outputs: outputs, inputs: [pair, pair + 1]) { affected.insert(outputs[0]) }
            }
        }
        // Re-apply audition state so an unlinked muted/soloed member cannot
        // remain accidentally silenced after its control disappears.
        for base in affected { applyMix(base) }
    }
    func toggleStereoMix(_ mix: Int) {
        guard snapshot?.device.modelId != 8 || mix<8 else {return}
        guard !isSaving, !isLoading, pendingCount == 0 else { return }
        stripPositions.removeAll()
        let pair = mix / 2 * 2
        let hadAudition = [pair, pair + 1].contains { index in
            mutedMixes.contains(index) || mutedStrips.contains { $0.hasPrefix("\(index):") } ||
            soloStrips.contains { $0.hasPrefix("\(index):") }
        }
        // Restore each bus before changing its grouping. This preserves the
        // underlying matrix and avoids leaving a hidden solo/mute behind.
        for index in [pair, pair + 1] {
            mutedMixes.remove(index)
            mutedStrips = mutedStrips.filter { !$0.hasPrefix("\(index):") }
            soloStrips = soloStrips.filter { !$0.hasPrefix("\(index):") }
        }
        layout.toggleMix(pair)
        var changed = false
        if layout.stereoMixes.contains(pair) {
            for inputs in layout.inputs where inputs.count == 2 {
                if separateStereo(outputs: [pair, pair + 1], inputs: inputs) { changed = true }
            }
        }
        rememberLayout()
        if hadAudition || changed {
            applyMix(pair)
            if !layout.stereoMixes.contains(pair) { applyMix(pair + 1) }
        }
    }
    private func separateStereo(outputs: [Int], inputs: [Int]) -> Bool {
        guard var matrix = consoleMatrix ?? snapshot?.mixer else { return false }
        var changed = false
        for (output, input) in [(outputs[0], inputs[1]), (outputs[1], inputs[0])] {
            let offset = 4 + (output * 18 + input) * 4
            if SaffireWire.word(matrix, offset) & 0xffff != 0 {
                SaffireWire.replace(&matrix, at: offset, mask: 0xffff, value: 0)
                changed = true
            }
        }
        consoleMatrix = matrix
        return changed
    }

    /// `editing`: the fader is still being dragged. It draws its own position
    /// meanwhile; the console is republished once when the drag ends.
    func setStrip(mix: Int, inputs: [Int], db: Double, pan: Double, editing: Bool = false) {
        guard !isSaving, !routingRefreshRequested, db.isFinite, pan.isFinite, let state = snapshot else {
            traceControl("strip \(mix):\(inputs) dropped saving=\(isSaving) routingRefresh=\(routingRefreshRequested) snapshot=\(snapshot != nil)")
            return
        }
        traceControl(String(format: "strip %d:%@ db=%.2f", mix, inputs.description, db))
        // Pointer position is not a hardware coefficient. In the bottom part
        // of the range several pointer positions map to the same 14-bit word.
        // Keep the requested position exact, even when no bus write is needed.
        if !editing { objectWillChange.send(); releaseDraggedFader() }
        stripPositions[positionKey(mix: mix, inputs: inputs)] = (max(-60, min(12, db)), max(-1, min(1, pan)))
        var matrix = consoleMatrix ?? state.mixer
        for cell in SaffireConsole.cells(outputs: layout.mix(mix), inputs: inputs, level: db, pan: pan) {
            SaffireWire.replace(&matrix, at: cell.offset, mask: 0xffff, value: UInt32(cell.value))
        }
        consoleMatrix = matrix
        applyMix(mix, smoothGain: true, publish: !editing)
    }
    func toggleMute(mix: Int, input: Int) {
        guard !isSaving else { return }
        let key = stripKey(mix: mix, input: input)
        if mutedStrips.contains(key) { mutedStrips.remove(key) } else { mutedStrips.insert(key) }
        applyMix(mix)
    }
    func toggleSolo(mix: Int, input: Int) {
        guard !isSaving else { return }
        let key = stripKey(mix: mix, input: input)
        if soloStrips.contains(key) { soloStrips.remove(key) } else { soloStrips.insert(key) }
        applyMix(mix)
    }
    func toggleMixMute(_ mix: Int) {
        guard !isSaving else { return }
        let base = layout.mix(mix)[0]
        if mutedMixes.contains(base) { mutedMixes.remove(base) } else { mutedMixes.insert(base) }
        applyMix(mix)
    }
    func setMaster(_ mix: Int, db: Double, editing: Bool = false) {
        guard !isSaving else { traceControl("master \(mix) dropped: saving"); return }
        traceControl(String(format: "master %d db=%.2f", mix, db))
        if !editing { releaseDraggedFader() }
        quietMasterUpdate = editing
        masterLevels[layout.mix(mix)[0]] = min(0, max(-60, db))
        quietMasterUpdate = false
        applyMix(mix, smoothGain: true, publish: !editing)
    }
    // A released fader may land on a gain the stream already holds, so no
    // commit edit reaches change(); release the held stream here instead.
    private func releaseDraggedFader() {
        heldPendingKeys.removeAll()
        activeLiveGain?.release()
    }
    // The published snapshot plus the in-flight and queued edits, without
    // publishing it. A quiet update must compare against what the stream is
    // heading for, or dragging back to the starting value would be skipped.
    private func currentPreview() -> SaffireMixerSnapshot? {
        guard var preview = confirmed else { return snapshot }
        if let active { try? preview.preview(active) }
        for edit in pending.waiting { try? preview.preview(edit) }
        return preview
    }
    private func applyMix(_ mix: Int, smoothGain: Bool = false, publish: Bool = true) {
        // Compare against where the device is heading, never the published
        // snapshot: a held drag does not republish, so releasing at the
        // starting value would otherwise look like no change.
        guard !isSaving, let state = currentPreview() else { return }
        let outputs = layout.mix(mix)
        let base = outputs[0]
        let matrix = consoleMatrix ?? state.mixer
        let hasSolo = soloStrips.contains { $0.hasPrefix("\(base):") }
        let scale = SaffireConsole.linear(masterLevels[base] ?? 0)
        var cells: [SaffireGainChange] = []
        for inputs in layout.inputs {
            let key = stripKey(mix: base, input: inputs[0])
            let silent = mutedMixes.contains(base) || mutedStrips.contains(key) ||
                         (hasSolo && !soloStrips.contains(key))
            for output in outputs {
                for input in inputs {
                    let value = SaffireWire.word(matrix, 4 + (output * 18 + input) * 4) & 0xffff
                    let desired: UInt16 = silent ? 0 : UInt16(min(65535, (Double(value) * scale).rounded()))
                    if desired != state.gain(output: output, input: input) {
                        cells.append(.init(output: output, input: input, value: desired))
                    }
                }
            }
        }
        if !cells.isEmpty { change(.matrix("mix-\(base)", cells), smoothGain: smoothGain, publish: publish) }
        else if smoothGain { traceControl("mix-\(base) no gain change") }
    }
    func clearMix(_ mix: Int) {
        guard let state = snapshot, !isSaving else { return }
        stripPositions = stripPositions.filter { !$0.key.hasPrefix("\(layout.mix(mix)[0]):") }
        var matrix = consoleMatrix ?? state.mixer
        for output in layout.mix(mix) {
            for input in 0..<18 { SaffireWire.replace(&matrix, at: 4 + (output * 18 + input) * 4, mask: 0xffff, value: 0) }
        }
        consoleMatrix = matrix
        applyMix(mix)
    }
    func copyMix(_ source: Int, to target: Int) {
        guard snapshot?.device.modelId != 8 || (source<8 && target<8) else {return}
        guard let state = snapshot, !isSaving else { return }
        let sourceOutputs = layout.mix(source)
        let targetOutputs = layout.mix(target)
        stripPositions = stripPositions.filter { !$0.key.hasPrefix("\(targetOutputs[0]):") }
        let baseline = consoleMatrix ?? state.mixer
        var matrix = baseline
        for (side, output) in targetOutputs.enumerated() {
            for input in 0..<18 {
                let value: UInt32
                if sourceOutputs.count == 2 && targetOutputs.count == 1 {
                    let left = SaffireWire.word(baseline, 4 + (sourceOutputs[0] * 18 + input) * 4) & 0xffff
                    let right = SaffireWire.word(baseline, 4 + (sourceOutputs[1] * 18 + input) * 4) & 0xffff
                    value = (left + right) / 2
                } else {
                    value = SaffireWire.word(baseline, 4 + (sourceOutputs[min(side, sourceOutputs.count - 1)] * 18 + input) * 4) & 0xffff
                }
                SaffireWire.replace(&matrix, at: 4 + (output * 18 + input) * 4, mask: 0xffff, value: value)
            }
        }
        consoleMatrix = matrix
        applyMix(target)
    }
    func routeInput(_ inputs: [Int], source: UInt8) {
        var changes = [SaffireRouteChange(destination: SaffireConsole.inputDestination(inputs[0]), source: source)]
        if inputs.count == 2 {
            let next = source == 0xf0 ? source : source &+ 1
            let available = confirmed?.panelConfiguration?.sources.map(\.id) ?? SaffireLabels.sources.map(\.0)
            guard available.contains(next) else { return }
            changes.append(.init(destination: SaffireConsole.inputDestination(inputs[1]), source: next))
        }
        change(.routes(changes))
    }
    func togglePFL(_ inputs: [Int]) {
        guard let state=snapshot,state.canRoute else {return}
        change(.pfl(state.pflInputs == inputs ? nil:inputs))
    }
    func setMixOutput(_ output: Int, destination: UInt8, enabled: Bool) {
        guard let state = snapshot else { return }
        do {
            if let route = try state.mixOutputChange(output: output, destination: destination, enabled: enabled) {
                change(.routes([route]))
            }
        } catch { errorMessage = error.localizedDescription }
    }
    func setVRMHeadphoneLink(_ linked: Bool) {
        guard let state = snapshot else { return }
        do {
            let routes = try SaffireDSPRouting.linkChanges(state, linked: linked)
            if !routes.isEmpty { change(.routes(routes)) }
        } catch { errorMessage = error.localizedDescription }
    }
    func routeOutputs(_ destinations: [UInt8], source: UInt8) {
        let changes = destinations.enumerated().map { side, destination in
            SaffireRouteChange(destination: destination, source: source == 0xf0 ? source : source &+ UInt8(side))
        }
        change(.routes(changes))
    }
    func routingPreset(_ preset: SaffireRoutingPreset) {
        guard let state = snapshot else { return }
        change(.routes(preset.changes(for: state)))
    }
    func routingPreset(daw: Bool) {
        routingPreset(daw ? .dawTracking : .zeroLatencyTracking)
    }
    func monitorPreset(_ preset: SaffireMonitorPreset) {
        guard let state = snapshot,
              SaffireMonitorPreset.presets(model: state.device.modelId).contains(preset),
              preset.channels.allSatisfy({ $0 < state.outputs.channelCount }) else { return }
        let level = monitorValue(state)
        lastMonitorLevel = level
        for channel in 0..<state.outputs.channelCount {
            let selected = preset.channels.contains(channel)
            // Original presets retain grey (uncontrolled/full-level) outputs,
            // except Off, which explicitly mutes every analogue output.
            let grey = !state.outputs.assigned(channel, dim: false) && !state.outputs.muted(channel)
            if selected {
                change(.level(channel, level))
                change(.mute(channel, false))
                change(.assignMute(channel, true))
                change(.assignDim(channel, true))
            } else if preset.channels.isEmpty || !grey {
                change(.mute(channel, true))
                change(.assignMute(channel, false))
                change(.assignDim(channel, false))
            }
        }
    }
    func monitorValue(_ state: SaffireMixerSnapshot) -> Int {
        state.outputs.monitorChannels.map { state.outputs.level($0) }.max()
            ?? lastMonitorLevel ?? state.outputs.level(0)
    }
    func cycleMonitorOutput(_ channel: Int, independent: Bool = false) {
        guard let state=snapshot,(0..<state.outputs.channelCount).contains(channel) else {return}
        let next:SaffireMonitorOutputMode
        switch state.outputs.monitorMode(channel) {
        case .controlled: next = .muted
        case .muted: next = .independent
        case .independent: next = .controlled
        }
        setMonitorOutput(channel,mode:independent ? .independent:next)
    }
    func setMonitorOutput(_ channel: Int, mode: SaffireMonitorOutputMode) {
        guard let state = snapshot, (0..<state.outputs.channelCount).contains(channel) else { return }
        let level = monitorValue(state)
        lastMonitorLevel = level
        switch mode {
        case .controlled:
            change(.level(channel, level))
            change(.assignMute(channel, true))
            change(.assignDim(channel, true))
            change(.mute(channel, false))
        case .muted:
            change(.mute(channel, true))
            change(.assignMute(channel, false))
            change(.assignDim(channel, false))
        case .independent:
            change(.assignMute(channel, false))
            change(.assignDim(channel, false))
            change(.level(channel, 127))
            change(.mute(channel, false))
        }
    }
    func monitorLevel(_ value: Int) {
        guard let state = snapshot, (0...127).contains(value) else { return }
        lastMonitorLevel = value
        for channel in state.outputs.monitorChannels where ![5,6,222].contains(state.device.modelId) || !state.outputs.hardwareControlled(channel) {
            change(.level(channel, value))
        }
    }
    func monitorHardwareControl() {
        guard let state = snapshot, [5,6,222].contains(state.device.modelId) else { return }
        let channels = state.outputs.monitorChannels
        let enabled = !channels.allSatisfy { state.outputs.hardwareControlled($0) }
        for channel in channels { change(.hardwareControl(channel, enabled)) }
    }
    func monitorSideMute(side: Int) {
        guard let state = snapshot else { return }
        let channels = state.outputs.monitorChannels.filter { $0 % 2 == side }
        let mute = !channels.allSatisfy { state.outputs.muted($0) }
        for channel in channels { change(.mute(channel, mute)) }
    }
}
