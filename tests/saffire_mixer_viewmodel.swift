import Foundation
import Combine

final class TestSampleRateObserver: SaffireSampleRateObserving {
    var onChange: ((Double?) -> Void)?
    var guid: UInt64?
    var starts = 0
    var stops = 0
    func start(guid: UInt64) { self.guid = guid; starts += 1 }
    func stop() { guid = nil; stops += 1 }
    func emit(_ rate: Double?) { onChange?(rate) }
}

@MainActor @main struct MixerViewModelTests {
    static func waitFor(_ predicate: () -> Bool) {
        let limit = Date().addingTimeInterval(5)
        while !predicate() && Date() < limit {
            RunLoop.main.run(until: Date().addingTimeInterval(0.005))
        }
        assert(predicate(), "View model did not complete within the test deadline")
    }
    static func main() {
        // Exercise the real write path for both reverb-send channels.
        let reverbBus=ASFWDriverConnector()
        reverbBus.device.modelId=8
        reverbBus.word(reverbBus.ext+0x50,0x0a120001)
        let reverb=SaffireMixerViewModel(connector:reverbBus,sampleRateObserver:TestSampleRateObserver())
        reverb.startAutoRefresh()
        waitFor {reverb.snapshot != nil && !reverb.isLoading}
        assert(reverb.layout.mix(8)==[8,9])
        for input in [0,1] {
            for pan:Double in [0,-1,1] {
                reverb.setStrip(mix:8,inputs:[input],db:0,pan:pan)
                waitFor {reverb.pendingCount==0 && !reverb.isLoading}
                assert(reverb.errorMessage==nil)
                let actual=try! reverbBus.readSaffireMixer(guid:reverbBus.device.guid)
                assert(actual.gain(output:8,input:input)==(pan==1 ? 0:16384))
                assert(actual.gain(output:9,input:input)==(pan == -1 ? 0:16384))
            }
        }
        let fxRetryWrites=reverbBus.writes.count,fxRetryReads=reverbBus.bytesRead
        let mixerBeforeRetry=reverb.snapshot!.mixer,routesBeforeRetry=reverb.snapshot!.routes
        reverb.effects.readFromHardware()
        waitFor {!reverb.isLoading}
        assert(reverbBus.bytesRead>fxRetryReads && reverbBus.writes.count==fxRetryWrites,"FX retry must read hardware without writes")
        assert(reverb.snapshot!.mixer==mixerBeforeRetry && reverb.snapshot!.routes==routesBeforeRetry,"FX retry must preserve the mixer and routing")
        reverb.stopAutoRefresh()
        print("Reverb sends passed: Analog 1/2 write both channels at centre and follow left/right balance.")

        // A mode change hides every held indication immediately. Even a
        // rejected transaction must release the progress window.
        let modeBus=ASFWDriverConnector();modeBus.device.modelId=8
        let modeModel=SaffireMixerViewModel(connector:modeBus,sampleRateObserver:TestSampleRateObserver())
        modeModel.refresh()
        waitFor {modeModel.snapshot != nil && !modeModel.isLoading}
        modeModel.meterState.update(SaffireMeterLevels(inputs:[0:1],mixes:[0:1]))
        modeModel.effects.setGainReduction([12,8])
        var vrm=modeModel.effects.session;vrm.dspMode="VRM"
        modeModel.change(.effects(.init(previous:modeModel.effects.session,current:vrm)))
        assert(modeModel.effects.switchingMode=="VRM")
        assert(!modeModel.metersAvailable && modeModel.meters.inputs.isEmpty && modeModel.meters.mixes.isEmpty)
        assert(modeModel.effects.gainReduction==[0,0])
        waitFor {!modeModel.isLoading}
        assert(modeModel.errorMessage != nil,"This fixture has no VRM library and must reject the switch")
        assert(modeModel.effects.switchingMode==nil,"Failed mode changes must close the progress window")

        // Select the second of two real-connector discovery fixtures before
        // the first snapshot. A retry after invalidation must keep that GUID.
        let multi = ASFWDriverConnector()
        var other = multi.device
        other.guid += 1
        multi.device.nodeId = 2
        multi.discoveredDevices = [other, multi.device]
        let observer = TestSampleRateObserver()
        let selected = SaffireMixerViewModel(connector: multi, sampleRateObserver: observer, deviceGUID: multi.device.guid)
        selected.startAutoRefresh()
        waitFor { selected.snapshot != nil && !selected.isLoading }
        assert(selected.snapshot?.device.guid == multi.device.guid && observer.guid == multi.device.guid)
        selected.change(.level(0,55))
        waitFor { !selected.isLoading && selected.pendingCount == 0 }
        assert(selected.snapshot?.outputs.level(0) == 55)
        multi.failWrite = true
        selected.change(.level(0,20))
        waitFor { selected.snapshot == nil && !selected.isLoading }
        multi.failWrite = false
        selected.refresh()
        waitFor { selected.snapshot != nil && !selected.isLoading }
        assert(selected.snapshot?.device.guid == multi.device.guid && observer.guid == multi.device.guid)
        selected.stopAutoRefresh()
        print("Live GUID selection passed: second device, CoreAudio binding, writes and retry after invalidation.")

        // Front-panel changes must reach the UI without a full refresh or a
        // software write, in both directions and for the DSP model as well.
        for id:UInt32 in [7,8] {
            let hardware=ASFWDriverConnector();hardware.device.modelId=id
            let monitor=SaffireMixerViewModel(connector:hardware,sampleRateObserver:TestSampleRateObserver())
            monitor.startAutoRefresh()
            waitFor {monitor.snapshot != nil && !monitor.isLoading}
            let presentation=SaffireMixerPresentation(monitor)
            var consoleUpdates=0
            let consoleSubscription=presentation.objectWillChange.sink {consoleUpdates += 1}
            let state=monitor.snapshot!,base=hardware.ext+UInt64(state.sections["application"]!.byteOffset+SaffireHardwareModel.find(id)!.outputBase)
            let writeCount=hardware.writes.count
            hardware.word(base,1);hardware.word(base+4,1)
            // Neither an event for another device nor one from an old bus
            // generation may update this panel. Idle clock polling must not
            // read output status as a fallback.
            hardware.diceNotificationSubject.send(.init(sequence:1,guid:state.device.guid+1,generation:state.device.generation,bits:1<<21))
            hardware.diceNotificationSubject.send(.init(sequence:2,guid:state.device.guid,generation:state.device.generation-1,bits:1<<21))
            RunLoop.main.run(until:Date().addingTimeInterval(0.65))
            assert(monitor.snapshot?.outputs.mute==false && monitor.snapshot?.outputs.dim==false)
            hardware.diceNotificationSubject.send(.init(sequence:3,guid:state.device.guid,generation:state.device.generation,bits:1<<21))
            waitFor {monitor.snapshot?.outputs.mute==true && monitor.snapshot?.outputs.dim==true}
            hardware.word(base,0);hardware.word(base+4,0)
            hardware.diceNotificationSubject.send(.init(sequence:3,guid:state.device.guid,generation:state.device.generation,bits:1<<21))
            RunLoop.main.run(until:Date().addingTimeInterval(0.65))
            assert(monitor.snapshot?.outputs.mute==true && monitor.snapshot?.outputs.dim==true,"Duplicate events must be ignored")
            hardware.diceNotificationSubject.send(.init(sequence:4,guid:state.device.guid,generation:state.device.generation,bits:1<<21))
            waitFor {monitor.snapshot?.outputs.mute==false && monitor.snapshot?.outputs.dim==false}
            assert(hardware.writes.count==writeCount,"Hardware mute/dim notifications must remain read-only")
            assert(consoleUpdates==0,"Hardware monitor changes must update the monitor panel without rebuilding source menus")
            hardware.writeDelay=0.02
            monitor.change(.level(0,33))
            hardware.word(base,1);hardware.word(base+4,1)
            for sequence:UInt64 in 5...8 {
                hardware.diceNotificationSubject.send(.init(sequence:sequence,guid:state.device.guid,generation:state.device.generation,bits:1<<21))
            }
            waitFor {monitor.pendingCount==0 && monitor.snapshot?.outputs.level(0)==33 && monitor.snapshot?.outputs.mute==true && monitor.snapshot?.outputs.dim==true}
            assert(hardware.writes.dropFirst(writeCount).allSatisfy{$0.0 != base && $0.0 != base+4},"A notification during an edit must not write mute/dim")
            var publications=0
            let subscription=monitor.$snapshot.dropFirst().sink {_ in publications += 1}
            // A burst of real notifications can contain changing reserved
            // words without any change to mute, dim or other visible controls.
            for sequence:UInt64 in 9...13 {
                hardware.word(base+0x38,UInt32(sequence))
                hardware.diceNotificationSubject.send(.init(sequence:sequence,guid:state.device.guid,generation:state.device.generation,bits:1<<21))
                RunLoop.main.run(until:Date().addingTimeInterval(0.1))
            }
            assert(publications==0,"Unchanged monitor controls must not republish the mixer or interrupt source menus")
            subscription.cancel()
            consoleSubscription.cancel()
            monitor.stopAutoRefresh()
        }

        let transport = ASFWDriverConnector()
        transport.writeDelay = 0.02
        let model = SaffireMixerViewModel(connector: transport)
        model.refresh()
        waitFor { model.snapshot != nil && !model.isLoading }
        model.change(.level(2, 50))
        model.change(.level(3, 60))
        model.change(.level(3, 70))
        assert(model.snapshot?.outputs.level(2) == 50)
        assert(model.snapshot?.outputs.level(3) == 70)
        assert(model.pendingCount == 2, "Latest unsent value should replace older slider value")
        waitFor { !model.isLoading && model.pendingCount == 0 }
        assert(model.snapshot?.outputs.level(2) == 50)
        assert(model.snapshot?.outputs.level(3) == 70)
        assert(transport.writes.count == 4, "Should send two parameters, each with its notice")

        // Changes entered during an explicit refresh must not be lost.
        model.refresh()
        model.change(.level(2, 40))
        waitFor { !model.isLoading && model.pendingCount == 0 }
        assert(model.snapshot?.outputs.level(2) == 40)

        transport.word(transport.ext + 0x54, 2)
        model.refresh()
        waitFor { !model.isLoading }
        model.change(.level(2, 45))
        let beforeSave = transport.writes.count
        model.saveToDevice()
        assert(!model.isSaving, "Save must not race pending edits")
        waitFor { !model.isLoading }
        model.saveToDevice()
        assert(model.isSaving)
        model.change(.level(2, 55))
        waitFor { !model.isLoading }
        assert(model.saveMessage != nil && model.errorMessage == nil)
        assert(model.snapshot?.outputs.level(2) == 45, "Edits must not race flash storage")
        assert(transport.writes.count == beforeSave + 3)

        transport.failWrite = true
        model.change(.level(2, 30))
        model.change(.mute(3, true))
        waitFor { model.errorMessage != nil }
        assert(model.snapshot == nil && model.pendingCount == 0)
        assert(model.errorMessage!.contains("cancelled"))
        let completedWrites = transport.writes.count
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        assert(transport.writes.count == completedWrites, "Failure must cancel unsent changes")
        let rateBus = ASFWDriverConnector()
        rateBus.word(DiceWire.generalBase + 40 + 0x5c, 48000)
        let rateObserver = TestSampleRateObserver()
        let rateModel = SaffireMixerViewModel(connector: rateBus, sampleRateObserver: rateObserver)
        rateModel.startAutoRefresh()
        waitFor { rateModel.snapshot != nil && !rateModel.isLoading }
        assert(rateObserver.guid == rateBus.device.guid, "Observe only the selected physical GUID")
        assert(rateModel.displayedSampleRate == 48000, "Use the device snapshot before a Core Audio rate is available")
        let readsBeforeEvent = rateBus.bytesRead
        rateObserver.emit(44100)
        assert(rateModel.displayedSampleRate == 44100, "An external rate event must update the displayed rate immediately")
        assert(rateModel.sampleRateText != "44", "44.1 kHz must not truncate to 44 kHz")
        assert(rateModel.snapshot!.global.measuredRate == 48000, "A HAL nominal rate must not fabricate device clock/lock register state")
        assert(rateBus.bytesRead == readsBeforeEvent && rateBus.writes.isEmpty, "Rate events must not refresh or write FireWire registers")
        // ACKs may complete slowly under runner/system load. A stream which
        // still makes verified progress must not expire from its pointer age.
        rateBus.writeDelay = 0.09
        rateModel.setStrip(mix: 0, inputs: [0], db: -6, pan: 0)
        let gainBeforeEvent = rateModel.snapshot!.gain(output: 0, input: 0)
        rateObserver.emit(48000)
        assert(rateModel.displayedSampleRate == 48000 && rateModel.pendingCount == 1)
        assert(rateModel.snapshot!.gain(output: 0, input: 0) == gainBeforeEvent, "Rate display updates must preserve pending mixer edits")
        waitFor { !rateModel.isLoading && rateModel.pendingCount == 0 }
        precondition(rateModel.errorMessage == nil,
                     "Slow gain stream failed: \(rateModel.errorMessage ?? "none")")
        let writesBeforeBankChange = rateBus.writes.count
        rateBus.word(DiceWire.generalBase + 40 + 0x54, 0x401)
        rateBus.word(DiceWire.generalBase + 40 + 0x5c, 96000)
        rateObserver.emit(96000)
        rateModel.routeOutputs([0x40], source: 0x14) // An old-bank click while the new snapshot is pending.
        waitFor { !rateModel.isLoading && rateModel.snapshot?.rateBank == .mid }
        assert(rateModel.snapshot!.source(destination: 0x40) == 0x20,
               "A HAL rate-family change must automatically read the mid-rate route bank")
        assert(rateModel.snapshot?.rateBank?.adatChannels == 4 && rateBus.writes.count == writesBeforeBankChange)
        rateBus.word(DiceWire.generalBase + 40 + 0x54, 0x201)
        rateBus.word(DiceWire.generalBase + 40 + 0x5c, 48000)
        rateObserver.emit(48000)
        waitFor { !rateModel.isLoading && rateModel.snapshot?.rateBank == .low }
        assert(rateModel.snapshot!.source(destination: 0x40) == 0xb0 && rateBus.writes.count == writesBeforeBankChange,
               "Returning to low rates must restore that bank's displayed routing without rewriting either bank")
        rateObserver.emit(nil)
        assert(rateModel.displayedSampleRate == 48000, "An unavailable HAL device falls back to the last register snapshot")
        rateModel.stopAutoRefresh()
        rateObserver.emit(44100)
        assert(rateObserver.guid == nil && rateModel.coreAudioSampleRate == nil, "Hidden mixers must detach and ignore late callbacks")

        // A bank read during clock settling can be unlocked. The later lock
        // status must re-enable routing without a manual Refresh, including
        // switches inside one rate family where no bank-change event occurs.
        let lockBus = ASFWDriverConnector()
        lockBus.word(DiceWire.generalBase + 40 + 0x4c, 0x20c)
        lockBus.word(DiceWire.generalBase + 40 + 0x54, 0x201)
        let lockObserver = TestSampleRateObserver()
        let lockModel = SaffireMixerViewModel(connector: lockBus, sampleRateObserver: lockObserver)
        lockModel.startAutoRefresh()
        waitFor { lockModel.snapshot?.rateBank == .low && !lockModel.isLoading }
        assert(lockModel.snapshot?.canRoute == true)
        for (rate, index): (Double, UInt32) in [(96000, 4), (88200, 3), (48000, 2), (44100, 1)] {
            lockBus.word(DiceWire.generalBase + 40 + 0x4c, index << 8 | 12)
            lockBus.word(DiceWire.generalBase + 40 + 0x54, 0)
            lockObserver.emit(rate)
            waitFor { lockModel.clockLocked == false && !lockModel.isLoading &&
                lockModel.snapshot?.rateBank == SaffireRateBank(rateHz: rate) }
            assert(lockModel.snapshot?.canRoute == false, "Loss of lock must disable both input and output routing")
            lockBus.word(DiceWire.generalBase + 40 + 0x54, index << 8 | 1)
            lockBus.word(DiceWire.generalBase + 40 + 0x5c, UInt32(rate))
            waitFor { lockModel.clockLocked == true && !lockModel.isLoading }
            assert(lockModel.snapshot?.canRoute == true,
                   "A Locked header must not leave the routing menus disabled after sample-rate settling")
        }
        assert(lockBus.writes.isEmpty, "Clock lock transitions must not write routing or mixer defaults")
        lockModel.stopAutoRefresh()

        // Meter samples must not invalidate all faders through the parent model.
        var consoleNotifications = 0
        var meterNotifications = 0
        let consoleSubscription = rateModel.objectWillChange.sink { consoleNotifications += 1 }
        let meterSubscription = rateModel.meterState.objectWillChange.sink { meterNotifications += 1 }
        let meter = rateModel.meterState
        meter.update(SaffireMeterLevels(inputs: [0: 1]), at: 10)
        meter.update(SaffireMeterLevels(inputs: [0: 0]), at: 10.25)
        assert(consoleNotifications == 0 && meterNotifications == 2,
               "Meter refreshes must notify only meter views, preserving live fader gestures")
        assert(abs(SaffireConsole.db(meter.levels.inputs[0]!) + 12) < 0.001)
        meter.clear()
        assert(!meter.available && meter.levels.inputs.isEmpty, "A disconnected device must clear its meters")
        meter.update(SaffireMeterLevels(inputs: [0: 0.1]), at: 20)
        assert(abs(meter.levels.inputs[0]! - 0.1) < 0.000001, "A new connection must not inherit old peaks")
        withExtendedLifetime((consoleSubscription, meterSubscription)) {}

        // Keep meters alive while a stream of fader changes is pending.
        let meterBus = ASFWDriverConnector()
        meterBus.word(meterBus.ext + 0x54, 4) // general peak capability
        meterBus.writeDelay = 0.1
        let meterModel = SaffireMixerViewModel(connector: meterBus, sampleRateObserver: TestSampleRateObserver())
        meterModel.startAutoRefresh()
        waitFor { meterModel.snapshot != nil && !meterModel.isLoading }
        meterModel.meterState.clear()
        meterModel.change(.level(0, 20))
        meterModel.change(.level(1, 30))
        meterModel.change(.level(2, 40))
        waitFor { meterModel.metersAvailable }
        assert(meterModel.pendingCount > 0, "Meters must update before a continuous control sequence finishes")
        waitFor { !meterModel.isLoading && meterModel.pendingCount == 0 }
        meterModel.stopAutoRefresh()
        assert(!meterModel.metersAvailable, "Stopping the visible mixer clears the meter presentation")
        // A dragged fader updates the running gain stream without republishing
        // the console (a full redraw per pointer move stalled hardware drags),
        // and dragging back to the starting value still ends there.
        let dragBus = ASFWDriverConnector()
        let drag = SaffireMixerViewModel(connector: dragBus, sampleRateObserver: TestSampleRateObserver())
        drag.refresh()
        waitFor { drag.snapshot != nil && !drag.isLoading }
        let start = drag.strip(mix: 0, inputs: [0])
        let startGain = drag.snapshot!.gain(output: 0, input: 0)
        var redraws = 0
        let redrawCount = drag.objectWillChange.sink { redraws += 1 }
        drag.setStrip(mix: 0, inputs: [0], db: -20, pan: start.pan, editing: true)
        let afterStart = redraws
        for step in 1...20 {
            drag.setStrip(mix: 0, inputs: [0], db: -20 + Double(step) * 0.6, pan: start.pan, editing: true)
            RunLoop.main.run(until: Date().addingTimeInterval(0.004))
        }
        assert(redraws == afterStart, "Pointer moves while dragging must not republish the console")
        assert(dragBus.writes.count > 1, "A drag writes while the pointer moves")
        drag.setStrip(mix: 0, inputs: [0], db: start.db, pan: start.pan)
        assert(redraws > afterStart, "Releasing the fader republishes once")
        waitFor { !drag.isLoading && drag.pendingCount == 0 }
        precondition(drag.errorMessage == nil, drag.errorMessage ?? "")
        assert(drag.snapshot!.gain(output: 0, input: 0) == startGain, "Dragging back to the start ends at the starting gain")
        // A hand pauses mid-drag for longer than the stream's 50 ms idle close.
        // Reopening the stream after every pause republished the console each
        // time, which froze meters and audible gain until release. The stream
        // is held open instead, also when the balance knob takes over.
        redraws = 0
        let writesBefore = dragBus.writes.count
        for step in 0...12 {
            drag.setStrip(mix: 0, inputs: [0], db: -24 + Double(step), pan: start.pan, editing: true)
            RunLoop.main.run(until: Date().addingTimeInterval(step % 4 == 3 ? 0.12 : 0.004))
        }
        assert(drag.isLoading, "The dragged fader's stream stays open across pauses")
        for step in 1...5 {
            drag.setStrip(mix: 0, inputs: [0], db: -12, pan: Double(step) * 0.1, editing: true)
            RunLoop.main.run(until: Date().addingTimeInterval(step == 3 ? 0.12 : 0.004))
        }
        assert(redraws == 0, "A paused fader or balance drag must not republish the console, got \(redraws)")
        assert(dragBus.writes.count > writesBefore + 1, "The paused drag keeps writing while the pointer moves")
        drag.setStrip(mix: 0, inputs: [0], db: -12, pan: 0.5)
        waitFor { !drag.isLoading && drag.pendingCount == 0 }
        precondition(drag.errorMessage == nil, drag.errorMessage ?? "")
        for cell in SaffireConsole.cells(outputs: drag.layout.mix(0), inputs: [0], level: -12, pan: 0.5) {
            assert(drag.snapshot!.gain(output: cell.output, input: cell.input) == cell.value,
                   "The released balance drag ends at the requested pan and level")
        }
        redrawCount.cancel()
        print("Mixer UI queue tests passed: immediate preview, coalescing, failure cancellation and event-driven sample rate without register polling.")
    }
}
