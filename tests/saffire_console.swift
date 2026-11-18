import Combine
import Foundation

@MainActor @main struct ConsoleTests {
    static var assertions = 0
    static func check(_ condition: @autoclosure () -> Bool, _ message: String) {
        assertions += 1
        precondition(condition(), message)
    }
    static func wait(_ predicate: () -> Bool) {
        let deadline = Date().addingTimeInterval(6)
        while !predicate() && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.005)) }
        check(predicate(), "Queued edit failed to finish")
    }
    static func rejects(_ work: () throws -> Void) {
        do { try work(); preconditionFailure("Invalid operation was accepted") }
        catch is SaffireMixerError { assertions += 1 }
        catch { preconditionFailure("Unexpected error: \(error)") }
    }
    static func main() throws {
        let centered = SaffireConsole.cells(outputs: [0, 1], inputs: [0], level: 0, pan: 0)
        check(centered.map(\.value) == [16384, 16384], "Centered mono must reach L and R at unity")
        let left = SaffireConsole.cells(outputs: [0, 1], inputs: [0], level: 0, pan: -1)
        check(left.map(\.value) == [16384, 0], "Hard left must silence R")
        let stereo = SaffireConsole.cells(outputs: [0, 1], inputs: [2, 3], level: 0, pan: 0)
        check(stereo.map(\.value) == [16384, 0, 0, 16384], "Stereo must preserve L/R separation")
        check(SaffireConsole.cells(outputs: [0, 1], inputs: [16, 17], level: 0, pan: 1).map(\.value) == [0, 0, 0, 16384], "Stereo balance must attenuate the opposite side")
        check(SaffireConsole.cells(outputs: [3], inputs: [2, 3], level: 0, pan: 0).map(\.value) == [16384, 16384], "A mono bus must accept both stereo channels")
        check(SaffireConsole.coefficient(.infinity) == 0, "Nonfinite levels must not trap")
        check(SaffireConsole.coefficient(10) == 65535, "Device gain must saturate safely")
        check(SaffireConsole.typedLevel("-6", range: -60...12) == -6, "A typed level must be read")
        check(SaffireConsole.typedLevel(" +3.5 dB", range: -60...12) == 3.5, "A typed level may carry a sign and dB")
        check(SaffireConsole.typedLevel("−6,5", range: -60...12) == -6.5, "A typed level may use a typographic minus and a comma")
        check(SaffireConsole.typedLevel("-inf", range: -60...12) == -60, "-inf must mean the fader's bottom")
        check(SaffireConsole.typedLevel("20", range: -60...12) == 12, "A typed level must be held to the fader")
        check(SaffireConsole.typedLevel("3", range: -60...0) == 0, "The master must not pass 0 dB")
        check(SaffireConsole.typedLevel("loud", range: -60...12) == nil, "Text that is no level must be refused")
        try SaffireGainChange.validate(stereo)
        rejects { try SaffireGainChange.validate(stereo + [stereo[0]]) }
        rejects { try SaffireGainChange.validate([.init(output: 16, input: 0, value: 1)]) }
        rejects { try SaffireRouteChange.validate([.init(destination: 0xb0, source: 0x42)]) }
        rejects { try SaffireRouteChange.validate([.init(destination: 0x40, source: 0xff)]) }
        rejects { try SaffireRouteChange.validate([.init(destination: 0x20, source: 0x20)]) }
        rejects { try SaffireRouteChange.validate([.init(destination: 0x40, source: 0xb0), .init(destination: 0x40, source: 0xb1)]) }

        var layout = SaffireConsoleLayout()
        check(layout.inputs.contains([2, 3]) && layout.inputs.contains([16, 17]), "Line 3/4 and DAW must start linked")
        check(layout.mixes.first == [0, 1], "Mix 1 must start stereo")
        layout.toggleInput(3)
        check(layout.inputs.contains([2]) && layout.inputs.contains([3]), "Unlink must expose both mono strips")
        layout.toggleMix(1)
        check(layout.mixes.prefix(2).map { $0 } == [[0], [1]], "Unlink must preserve both output buses")
        let suite = "saffire-console-test-\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        layout.save(guid: 1, defaults: defaults)
        check(SaffireConsoleLayout.load(guid: 1, defaults: defaults) == layout, "Links must survive reopening")
        check(SaffireConsoleLayout.load(guid: 2, defaults: defaults) == SaffireConsoleLayout(), "Device layouts must be isolated by GUID")

        let bus = ASFWDriverConnector()
        // Preserve unrelated cells and reserved bits, including the partner word.
        bus.word(bus.ext + 0x64 + 4 + 2 * 4, 0xabcd2222)
        bus.word(bus.ext + 0x64 + 4 + 18 * 4 + 3 * 4, 0xef012222)
        bus.word(bus.ext + 0x64 + 4 + 9 * 4, 0xbeef1234)
        let snapshot = try bus.readSaffireMixer()
        bus.bytesRead = 0; bus.readWindows = []; bus.readPollIntervals = []
        let result = try bus.changeSaffireMixer(.matrix("stereo", stereo), guid: bus.device.guid, cached: snapshot)
        check(bus.bytesRead == 160, "Cached stereo edits read only the fresh coefficient window and its readback")
        check(bus.readWindows.map { $0.1 } == [80, 80], "A fader must not refetch the EAP section table every sample")
        check(bus.readPollIntervals.allSatisfy { $0 == 0.001 }, "Interactive reads must use the 1 ms polling budget")
        check(result.gain(output: 0, input: 2) == 16384 && result.gain(output: 1, input: 3) == 16384, "Stereo gain readback must reach both rows")
        check(SaffireWire.word(result.mixer, 4 + 2 * 4) == 0xabcd4000, "Upper mixer bits must survive")
        check(SaffireWire.word(result.mixer, 4 + 9 * 4) == 0xbeef1234, "An unrelated channel must be unchanged")
        check(bus.writes.count == 1 && bus.writes[0].1.count == 80, "One stereo edit must use only its 80-byte L/R window")
        check(!bus.writes.contains { $0.0 == bus.ext + 0x5c }, "A fader must not save flash or load the router")
        let writes = bus.writes.count
        rejects { _ = try bus.changeSaffireMixer(.matrix("bad", stereo + [stereo[0]]), guid: bus.device.guid, cached: result) }
        check(bus.writes.count == writes, "Invalid matrices must be rejected before writing")

        let wideBus = ASFWDriverConnector()
        wideBus.device.modelId=5
        let wideCells = [SaffireGainChange(output: 0, input: 0, value: 1234),
                         SaffireGainChange(output: 15, input: 17, value: 4321)]
        let wideResult = try wideBus.changeSaffireMixer(.matrix("wide", wideCells), guid: wideBus.device.guid)
        check(wideResult.gain(output: 15, input: 17) == 4321, "The last advertised mixer cell must remain addressable")
        check(wideBus.writes.count == 2 && wideBus.writes.allSatisfy { $0.1.count <= 512 }, "Distant mixer cells must not rewrite intervening rows")
        let mismatchBus = ASFWDriverConnector()
        mismatchBus.corruptReadback = true
        rejects { _ = try mismatchBus.changeSaffireMixer(.matrix("mismatch", stereo), guid: mismatchBus.device.guid) }
        let resetBus = ASFWDriverConnector()
        resetBus.resetAfterWrite = true
        rejects { _ = try resetBus.changeSaffireMixer(.matrix("reset", stereo), guid: resetBus.device.guid) }

        let routeBus = ASFWDriverConnector()
        let routeBefore = try routeBus.readSaffireMixer()
        let routeAfter = try routeBus.changeSaffireMixer(.routes([
            .init(destination: 0x42, source: 0x20), .init(destination: 0x43, source: 0x21)
        ]), guid: routeBus.device.guid)
        check(routeAfter.source(destination: 0x42) == 0x20 && routeAfter.source(destination: 0x43) == 0x21, "A paired output route must update both sides")
        check(routeAfter.source(destination: 0xb0) == routeBefore.source(destination: 0xb0), "Capture IP1 must be untouched")
        check(routeBus.quadletWrites == 1, "Paired routing must use a single LOAD command")

        let modelBus = ASFWDriverConnector()
        modelBus.device.guid = 0x1234000000000000 | UInt64.random(in: 1...0xffffff)
        // Seed channel one and stereo DAW at unity on the first bus only.
        for cell in centered + SaffireConsole.cells(outputs: [0, 1], inputs: [16, 17], level: 0, pan: 0) {
            modelBus.word(modelBus.ext + 0x64 + UInt64(cell.offset), UInt32(cell.value))
        }
        let model = SaffireMixerViewModel(connector: modelBus)
        model.refresh(); wait { model.snapshot != nil && !model.isLoading }
        check(modelBus.writes.isEmpty, "Opening the mixer must not write defaults")
        model.toggleStereoInput(2, mix: 0)
        check(modelBus.writes.isEmpty, "Grouping alone must not rewrite unrelated mixes")
        model.toggleStereoInput(2, mix: 0)
        model.toggleStereoInput(0, mix: 0)
        wait { !model.isLoading && model.pendingCount == 0 }
        check(model.snapshot!.gain(output: 1, input: 0) == 0, "Linking must immediately clear the L-to-R cross-feed")
        check(model.snapshot!.gain(output: 0, input: 0) == 16384, "Linking must preserve the original L diagonal gain")
        model.toggleStereoInput(0, mix: 0)
        model.setStrip(mix: 0, inputs: [16, 17], db: -6, pan: 0)
        wait { !model.isLoading && model.pendingCount == 0 }
        check(model.snapshot!.gain(output: 0, input: 16) == SaffireConsole.coefficient(pow(10, -6.0 / 20)), "Shared DAW fader must reach L")
        check(model.snapshot!.gain(output: 1, input: 17) == model.snapshot!.gain(output: 0, input: 16), "Shared DAW fader must reach R")
        model.toggleMute(mix: 0, input: 16); wait { !model.isLoading }
        check(model.snapshot!.gain(output: 0, input: 16) == 0 && model.snapshot!.gain(output: 1, input: 17) == 0, "Stereo mute must affect both sides")
        model.toggleMute(mix: 0, input: 16); wait { !model.isLoading }
        check(model.snapshot!.gain(output: 0, input: 16) > 0, "Unmute must restore the previous fader")
        model.toggleSolo(mix: 0, input: 0); wait { !model.isLoading }
        check(model.snapshot!.gain(output: 0, input: 16) == 0, "Solo must silence other inputs")
        check(model.snapshot!.gain(output: 0, input: 0) == 16384, "Solo must preserve the selected input")
        model.toggleSolo(mix: 0, input: 0); wait { !model.isLoading }
        check(model.snapshot!.gain(output: 0, input: 16) > 0, "Leaving solo must restore the other channels")
        modelBus.failWrite = true
        model.setStrip(mix: 0, inputs: [16, 17], db: -12, pan: 0)
        model.setStrip(mix: 0, inputs: [16, 17], db: -18, pan: 0)
        wait { model.errorMessage != nil }
        check(model.snapshot == nil && model.pendingCount == 0, "A failed grouped write must cancel queued edits")

        let fastBus = ASFWDriverConnector()
        fastBus.device.guid = 0x2468000000000000 | UInt64.random(in: 1...0xffffff)
        fastBus.writeDelay = 0.05
        for output in 0..<2 {
            for input in 0..<2 { fastBus.word(fastBus.ext + 0x64 + UInt64(4 + (output * 18 + input) * 4), 16384) }
        }
        let fast = SaffireMixerViewModel(connector: fastBus)
        fast.refresh(); wait { fast.snapshot != nil && !fast.isLoading }
        fast.setStrip(mix: 0, inputs: [0], db: -3, pan: 0)
        fast.setStrip(mix: 0, inputs: [1], db: -4, pan: 0)
        fast.setStrip(mix: 0, inputs: [0], db: -6, pan: 0)
        fast.setStrip(mix: 0, inputs: [1], db: -9, pan: 0)
        // Return to the in-flight value while another unsent value exists.
        fast.setStrip(mix: 0, inputs: [0], db: -3, pan: 0)
        check(fast.pendingCount == 1, "A live gesture must retarget its one active stream, without a queued pointer backlog")
        wait { !fast.isLoading && fast.pendingCount == 0 }
        check(fastBus.writes.count > 1 && fastBus.writes.count <= 20,
              "A bounded smooth transition must replace the old coarse endpoint jumps")
        for output in 0..<2 {
            check(fast.snapshot!.gain(output: output, input: 0) == SaffireConsole.coefficient(pow(10, -3.0 / 20)), "The newest first-fader value must win")
            check(fast.snapshot!.gain(output: output, input: 1) == SaffireConsole.coefficient(pow(10, -9.0 / 20)), "Merging must preserve edits to a different fader")
        }
        let previousWrites = fastBus.writes.count
        fast.setStrip(mix: 0, inputs: [0], db: -3, pan: 0)
        check(fast.pendingCount == 0 && fastBus.writes.count == previousWrites, "An unchanged coefficient must not cause another bus transaction")
        fast.setStrip(mix: 0, inputs: [0], db: -59.8, pan: 0)
        wait { !fast.isLoading && fast.pendingCount == 0 }
        let quietCoefficient = fast.snapshot!.gain(output: 0, input: 0)
        let quietWrites = fastBus.writes.count
        fast.setStrip(mix: 0, inputs: [0], db: -59.7, pan: 0)
        check(fast.snapshot!.gain(output: 0, input: 0) == quietCoefficient && fastBus.writes.count == quietWrites,
              "Two low-level pointer positions can correctly share one hardware coefficient")
        check(fast.strip(mix: 0, inputs: [0]).db == -59.7,
              "The fader must still follow the exact pointer position below hardware coefficient resolution")
        fast.setStrip(mix: 0, inputs: [0], db: -6, pan: 0)
        fast.toggleMute(mix: 0, input: 0)
        check(fast.pendingCount == 1, "Mute on the active bus replaces the old gain destination")
        wait { !fast.isLoading && fast.pendingCount == 0 }
        check(fast.snapshot!.gain(output: 0, input: 0) == 0 && fast.snapshot!.gain(output: 1, input: 0) == 0,
              "No tail of an earlier ramp may restore a muted input")

        let monitorBus=ASFWDriverConnector()
        let monitor=SaffireMixerViewModel(connector:monitorBus)
        monitor.refresh()
        wait {monitor.snapshot != nil && !monitor.isLoading}
        monitor.setMonitorOutput(0,mode:.controlled)
        monitor.monitorLevel(83)
        wait {!monitor.isLoading && monitor.pendingCount==0}
        let untouched=monitor.snapshot!.outputs.level(1)
        monitor.cycleMonitorOutput(0)
        wait {!monitor.isLoading && monitor.pendingCount==0}
        var output=try monitorBus.readSaffireMixer().outputs
        check(output.monitorMode(0) == .muted && output.muted(0),"Blue must cycle to muted red")
        check(!output.assigned(0,dim:false) && !output.assigned(0,dim:true),"Red must leave both monitor groups")
        monitor.cycleMonitorOutput(0)
        wait {!monitor.isLoading && monitor.pendingCount==0}
        output=try monitorBus.readSaffireMixer().outputs
        check(output.monitorMode(0) == .independent && !output.muted(0),"Red must cycle to unmuted gray")
        check(!output.assigned(0,dim:false) && !output.assigned(0,dim:true) && output.level(0)==127,"Gray must be unmanaged at full level")
        monitor.cycleMonitorOutput(0)
        wait {!monitor.isLoading && monitor.pendingCount==0}
        output=try monitorBus.readSaffireMixer().outputs
        check(output.monitorMode(0) == .controlled && output.assigned(0,dim:true) && !output.muted(0),"Gray must cycle back to controlled blue")
        check(output.level(0)==83 && output.level(1)==untouched,"Returning to blue must restore the group level and preserve the neighbour")
        monitor.cycleMonitorOutput(0);monitor.cycleMonitorOutput(0);monitor.cycleMonitorOutput(0)
        wait {!monitor.isLoading && monitor.pendingCount==0}
        check(monitor.snapshot!.outputs.monitorMode(0) == .controlled,"Rapid clicks must cycle from the latest preview")
        monitor.cycleMonitorOutput(0,independent:true)
        wait {!monitor.isLoading && monitor.pendingCount==0}
        check(monitor.snapshot!.outputs.monitorMode(0) == .independent,"Shift-click remains a direct shortcut to gray")

        for id:UInt32 in [7,8,9,18,5,222,6] {
            for preset in SaffireMonitorPreset.presets(model:id) {
                check(preset.connections.map(\.channel)==preset.channels,"Connection guide must use the actual model preset outputs")
                check(preset.connections.allSatisfy {$0.channel < SaffireHardwareModel.find(id)!.analogOutputs},"Guide must not show nonexistent analogue outputs")
                if preset.name=="5.1 Surround" {
                    check(preset.connections.first{$0.position == .centre}?.channel==2 && preset.connections.first{$0.position == .sub}?.channel==3,"5.1 centre and subwoofer use outputs 3 and 4")
                    check(preset.connections.first{$0.position == .rearLeft}?.channel==([5,6,222].contains(id) ? 6:4),"5.1 rear outputs are model-specific")
                }
            }
        }
        // Sync-source names follow each model's firmware wire table, as the driver's do.
        let clockNames:[UInt32:[UInt32:String]]=[
            9:[12:"Internal",3:"S/PDIF",8:"FireWire Sync"],
            7:[12:"Internal",3:"S/PDIF",5:"ADAT",2:"Optical S/PDIF",8:"FireWire Sync"],
            8:[12:"Internal",3:"S/PDIF",5:"ADAT",2:"Optical S/PDIF",8:"FireWire Sync"],
            18:[12:"Internal",2:"S/PDIF",5:"ADAT",3:"Optical S/PDIF",8:"FireWire Sync"],
            5:[12:"Internal",0:"S/PDIF",5:"ADAT",2:"Optical S/PDIF",8:"FireWire Sync"],
            222:[12:"Internal",0:"S/PDIF",5:"ADAT",8:"FireWire Sync"],
            6:[12:"Internal",0:"S/PDIF",5:"ADAT",7:"Word Clock",3:"Optical S/PDIF",6:"ADAT 2",8:"FireWire Sync"]]
        for (id,names) in clockNames {
            let model=SaffireHardwareModel.find(id)!
            for wire:UInt32 in 0...12 {
                check(model.clockSourceName(wire:wire)==names[wire],"Model \(id) wire \(wire) must be named \(names[wire] ?? "nothing")")
            }
        }
        let quad14=SaffireMonitorPreset.presets(model:9).first{$0.name=="Quad"}!
        check(quad14.connections.first{$0.position == .rearLeft}?.channel==2,"Pro14 Quad uses output 3 for rear left")
        let surround71=SaffireMonitorPreset.presets(model:6).first{$0.name=="7.1 Surround"}!
        check(surround71.connections.first{$0.position == .sideLeft}?.channel==4 && surround71.connections.first{$0.position == .rearRight}?.channel==7,"7.1 sides use 5/6; rears use 7/8")
        check(!SaffireMonitorPreset.presets(model:7).contains{$0.name=="7.1 Surround"},"Guide choices must exclude unsupported layouts")
        check(SaffireMonitorPreset.presets(model:7).first{$0.name=="Mini"}!.headphoneNumber==nil,"Pro24 Mini must not invent a second headphone output")
        for model:UInt32 in [5,6,222] {
            check(SaffireMonitorPreset.headphone(model:model,channel:6)==1 && SaffireMonitorPreset.headphone(model:model,channel:7)==1,"Pro 40 headphone 1 plays outputs 7/8")
            check(SaffireMonitorPreset.headphone(model:model,channel:8)==2 && SaffireMonitorPreset.headphone(model:model,channel:0)==nil,"Pro 40 headphone 2 plays outputs 9/10, monitor 1/2 none")
        }
        check(SaffireMonitorPreset.headphone(model:8,channel:2)==1 && SaffireMonitorPreset.headphone(model:8,channel:4)==2,"Pro 24 DSP headphones follow 3/4 and 5/6")
        check(SaffireMonitorPreset.headphone(model:7,channel:4)==nil,"Pro24 has no second headphone badge")
        check(SaffireMonitorPreset.headphone(model:9,channel:2)==1,"Pro 14 headphones follow 3/4")
        check(SaffireMonitorPreset.presets(model:8).first{$0.name=="Mini+Phones 2"}!.headphoneNumber==2,"Pro24 DSP Mini shares headphone output 2")

        var routes = SaffireWire.bytes(2)
        routes.append(SaffireWire.bytes(0x4220)) // physical IP1 -> mixer input 0
        routes.append(SaffireWire.bytes(0x2040)) // mixer output 0 -> monitor 1
        var peaks = SaffireWire.bytes(0x08004220); peaks.append(SaffireWire.bytes(0x0fff2040))
        let meters = SaffireMeterLevels.decode(peaks: peaks, routes: routes)
        check(abs(meters.inputs[0]! - 2048.0 / 4095) < 0.000001, "Input meter must follow its router destination")
        check(meters.mixes[0] == 1, "Full scale must be 4095, not 65535")
        let stale = SaffireMeterLevels.decode(peaks: SaffireWire.bytes(0x0fff4320), routes: routes)
        check(stale.inputs.isEmpty, "A stale peak endpoint must not be attributed to the newly routed input")
        let fullScale = SaffireMeterLevels(inputs: [0: 1], mixes: [0: 1])
        let silence = SaffireMeterLevels(inputs: [0: 0], mixes: [0: 0])
        let released = fullScale.following(silence, elapsed: 0.25)
        check(abs(SaffireConsole.db(released.inputs[0]!) + 12) < 0.001, "Meter release is 12 dB per quarter second")
        let halfRelease = fullScale.following(silence, elapsed: 0.125).following(silence, elapsed: 0.125)
        check(abs(halfRelease.inputs[0]! - released.inputs[0]!) < 0.000001, "Meter decay must depend on elapsed time, not the number of reads")
        let attack = released.following(fullScale, elapsed: 0.001)
        check(attack.inputs[0] == 1 && attack.mixes[0] == 1, "An arriving peak must attack immediately")
        check(fullScale.following(silence, elapsed: 2).inputs[0] == 0, "Silence must eventually settle exactly to zero")
        check(fullScale.following(SaffireMeterLevels(), elapsed: 0.01).inputs.isEmpty, "Removed routes must not leave a decaying phantom meter")
        // Firmware router tables may contain repeated unused destination slots.
        // PFL must compare each row with itself, not another row sharing its ID.
        for rateIndex in [1, 2, 3] {
            let pflBus = ASFWDriverConnector()
            pflBus.word(DiceWire.generalBase + 40 + 0x54, UInt32(rateIndex << 8 | 1))
            pflBus.word(pflBus.ext + 0x6d64 + 0x0c + 0x30, 3)
            let words: [UInt32] = [0x42b0, 0x43b1, 0x2040, 0x2141, 0xb242, 0xb343,
                                   0xb444, 0xb545, 0x4220, 0x4321, 0x00f0, 0xf0f0]
            for bankOffset: UInt64 in [0, 0x2000] {
                pflBus.word(pflBus.ext + 0xd24 + bankOffset, UInt32(words.count))
                for (index, word) in words.enumerated() {
                    pflBus.word(pflBus.ext + 0xd28 + bankOffset + UInt64(index * 4), word)
                }
            }
            let initial = try pflBus.readSaffireMixer()
            let session = SaffirePFLSession(defaults: defaults)
            var pflReads: [(UInt64, Int)] = []
            pflBus.onRead = { pflReads.append(($0, $1)) }
            let audition = try session.apply(.pfl([0]), connector: pflBus, snapshot: initial)
            check(audition.source(destination: 0x40) == 0x42 && audition.source(destination: 0x41) == 0x42,
                  "Analog 1 PFL must reach both monitored outputs")
            let restored = try session.apply(.pfl(nil), connector: pflBus, snapshot: audition)
            check(restored.routes == initial.routes, "PFL restore must preserve every original route and unused slot")
            let mixerSection = initial.sections["mixer"]!
            check(!pflReads.contains { $0.0 >= pflBus.ext + UInt64(mixerSection.byteOffset) && $0.0 < pflBus.ext + UInt64(mixerSection.byteOffset + mixerSection.byteSize) }, "PFL must not reread mixer coefficients")
            pflBus.onRead = nil
            let writesBeforeRateChange = pflBus.writes.count
            pflBus.word(DiceWire.generalBase + 40 + 0x54, UInt32((rateIndex == 3 ? 1 : 3) << 8 | 1))
            do {
                _ = try session.apply(.pfl([0]), connector: pflBus, snapshot: restored)
                check(false, "PFL must reject a changed sample-rate bank")
            } catch {
                check(pflBus.writes.count == writesBeforeRateChange, "Changed clock must reject PFL before any write")
            }
        }

        // A write shorter than 0.4 s does not show as busy (the link and
        // header buttons stopped blinking while a knob turns); a longer one does,
        // and idle shows at once.
        do {
            let busyModel = SaffireMixerViewModel(connector: ASFWDriverConnector())
            var shown: [Bool] = []
            let watch = busyModel.shownBusyPublisher.sink { shown.append($0) }
            busyModel.pendingCount = 1
            RunLoop.main.run(until: Date().addingTimeInterval(0.15))
            busyModel.pendingCount = 0
            RunLoop.main.run(until: Date().addingTimeInterval(0.6))
            check(shown == [false], "A short write must not show as busy: \(shown)")
            busyModel.isSaving = true
            RunLoop.main.run(until: Date().addingTimeInterval(0.25))
            check(shown == [false], "Busy must wait 0.4 s before it shows")
            wait { shown == [false, true] }
            busyModel.isSaving = false
            check(shown == [false, true, false], "Idle must show at once: \(shown)")
            watch.cancel()
        }

        print("Console: \(assertions) assertions passed (stereo separation, pan, persistence, grouped writes, route preservation, mute/solo and meters).")
    }
}
