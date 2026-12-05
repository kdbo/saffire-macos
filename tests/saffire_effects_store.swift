import Foundation
@main struct EffectsStoreTests {
    @MainActor static func main() throws {
        let io=ASFWDriverConnector();io.device.modelId=8
        // Keep test persistence isolated from actual device GUIDs.
        io.device.guid=0xfeed000000000001
        let key="Saffire.Effects.\(io.device.guid)";UserDefaults.standard.removeObject(forKey:key)
        defer {UserDefaults.standard.removeObject(forKey:key)}
        let app=io.ext+0x6d64;io.word(app+0x74,1)
        var snapshot=try io.readSaffireMixer()
        let store=SaffireEffectsStore();var changes:[SaffireEffectsChange]=[]
        store.onEdit={changes.append($0);return true}
        store.adopt(snapshot)
        assert(!store.ready && changes.isEmpty && io.writes.isEmpty,"Opening a device must not reset unknown FX")
        store.dsp(0){$0.threshold = -30}
        assert(changes.isEmpty)
        // Initialize only the memory fixture; the application never submits
        // a preset or factory reset to make current settings readable.
        let session=SaffireEffectsSession()
        let plan=try SaffireEffectsCodec.plan(.init(previous:session,current:session,forceFX:true),hardware:snapshot.effectsHardware!)
        for action in plan {
            if case .write(let offset,let data)=action {io.put(app+UInt64(offset),data)}
            if case .patch(let offset,let mask,let value)=action {
                let old=SaffireWire.word(io.readDiceBlock(node:0xffc1,base:app,offset:offset,length:4)!,0)
                io.word(app+UInt64(offset),(old & ~mask)|(value & mask))
            }
        }
        snapshot=try io.readSaffireMixer();snapshot.effectsHardware?.savedParameters=session
        store.adopt(snapshot);assert(store.ready)
        store.dsp(0){$0.threshold = -30};assert(changes.count==1)
        // Editing another channel preserves the original input gain fields.
        var saved=session;saved.dsp[0].eqInput=0;saved.dsp[0].compressorInput=0
        snapshot.effectsHardware?.savedParameters=saved
        store.adopt(snapshot);assert(store.ready)
        // A stale inactive bank must not block the valid current 48 kHz bank.
        snapshot.effectsHardware?.raw.replaceSubrange(0x190..<0x194,with:[0,0,0,0])
        store.adopt(snapshot);assert(store.ready)
        var broken=snapshot
        broken.effectsHardware?.raw.replaceSubrange(0x2a0..<0x2a4,with:[0,0,0,0])
        store.adopt(broken);assert(!store.ready,"Invalid active coefficients must remain unavailable without writes")
        assert(store.message?.contains("Input 1")==true,"A failed read must identify the affected hardware block")
        var retries=0
        store.onReadRequested={retries += 1}
        let editsBeforeRetry=changes.count,writesBeforeRetry=io.writes.count
        store.readFromHardware()
        assert(retries==1 && changes.count==editsBeforeRetry && io.writes.count==writesBeforeRetry,"Retry must read only; it must never initialize FX")
        // A new app session must prefer verified device parameters over old
        // local preferences. Reading settings never submits an edit.
        var actual=session
        actual.dsp[0].threshold = -37
        actual.dsp[0].makeup = 6
        actual.dsp[0].bands[1] = 9
        actual.size=0.72
        let actualPlan=try SaffireEffectsCodec.plan(.init(previous:actual,current:actual,forceFX:true),hardware:snapshot.effectsHardware!)
        for action in actualPlan {
            if case .write(let offset,let data)=action {io.put(app+UInt64(offset),data)}
        }
        var actualSnapshot=try io.readSaffireMixer()
        let reopened=SaffireEffectsStore();var startupEdits=0
        reopened.onEdit={_ in startupEdits += 1;return true}
        // Reconstruct actual live controls even without matching saved XML.
        reopened.adopt(actualSnapshot);assert(reopened.ready)
        assert(abs(reopened.session.dsp[0].threshold+37)<0.001)
        assert(abs(reopened.session.dsp[0].bands[1]-9)<0.01)
        actualSnapshot.effectsHardware?.savedParameters=actual
        reopened.adopt(actualSnapshot)
        assert(reopened.ready && reopened.session.dsp[0].threshold == -37)
        assert(reopened.session.dsp[0].makeup==6 && reopened.session.dsp[0].bands[1]==9 && reopened.session.size==0.72)
        assert(startupEdits==0,"Startup and metadata adoption must remain read-only")
        // Cold-launch recovery must work for each active bank, non-default
        // shelves, peak boosts/cuts, pass filters, compressor and reverb.
        for rate in [44100,48000,88200,96000] {
            for pass in [false,true] {
                var target=actual;target.rate=rate
                for channel in 0..<2 {
                    target.dsp[channel].frequencies=[127,893,6100,14300]
                    target.dsp[channel].q=[1.2,2.3,0.8,1.7]
                    target.dsp[channel].bands=[-7,5,-8,9]
                    target.dsp[channel].pass=[pass,pass]
                    target.dsp[channel].compressorInput = -3
                    target.dsp[channel].makeup=5;target.dsp[channel].ratio=7
                    target.dsp[channel].attack=37;target.dsp[channel].release=1700
                    target.dsp[channel].eqInput=2;target.dsp[channel].eqOutput = -4
                }
                target.prefilter = -0.6;target.air=0.8;target.size=0.67
                var live=actualSnapshot.effectsHardware!
                for action in try SaffireEffectsCodec.plan(.init(previous:target,current:target,forceFX:true),hardware:live) {
                    if case .write(let offset,let data)=action {live.raw.replaceSubrange(offset..<offset+data.count,with:data)}
                }
                live.savedParameters=nil
                guard let decoded=SaffireEffectsSnapshot.liveParameters(live,rate:rate,hint:SaffireEffectsSession()) else {fatalError("Live FX recovery failed: \(rate) pass=\(pass)")}
                for channel in 0..<2 {
                    assert(abs(decoded.dsp[channel].threshold-target.dsp[channel].threshold)<0.001)
                    assert(abs(decoded.dsp[channel].release-target.dsp[channel].release)<10)
                    for band in 0..<4 {
                        assert(abs(decoded.dsp[channel].frequencies[band]-target.dsp[channel].frequencies[band])<5)
                        if !(pass && (band==0 || band==3)) {assert(abs(decoded.dsp[channel].bands[band]-target.dsp[channel].bands[band])<0.05)}
                    }
                }
                assert(abs(decoded.prefilter-target.prefilter)<0.001)
            }
        }
        // Boundary controls from original MixControl are valid even when
        // conversion to float coefficients places the inverse just outside
        // the nominal UI range. No saved XML/local preferences are supplied.
        for rate in [44100,48000,88200,96000] {
            for upper in [false,true] {
                var target=actual;target.rate=rate
                for channel in 0..<2 {
                    target.dsp[channel].frequencies=upper ? [320,3200,12000,18000]:[40,100,2000,6000]
                    target.dsp[channel].q=Array(repeating:upper ? 4:0.667,count:4)
                    target.dsp[channel].bands=Array(repeating:upper ? 18 : -18,count:4)
                    target.dsp[channel].ratio=upper ? 100:1/0.9
                    target.dsp[channel].compressorInput=upper ? 18 : -18
                    target.dsp[channel].makeup=upper ? 36 : -36
                    target.dsp[channel].attack=upper ? 100:2
                    target.dsp[channel].release=upper ? 3000:100
                }
                var live=actualSnapshot.effectsHardware!
                for action in try SaffireEffectsCodec.plan(.init(previous:target,current:target,forceFX:true),hardware:live) {
                    if case .write(let offset,let data)=action {live.raw.replaceSubrange(offset..<offset+data.count,with:data)}
                }
                live.savedParameters=nil
                precondition(SaffireEffectsSnapshot.liveParameters(live,rate:rate,hint:SaffireEffectsSession()) != nil,"Hardware boundary controls rejected: \(rate), upper=\(upper)")
            }
        }
        // Captured from the user's PRO 24 DSP / Diagnostics 1069: the three
        // additional bank reads matched. Reuse that payload across this fixture
        // to verify a 48 kHz release below the UI range without clamping it.
        let capturedWords:[UInt32]=[0x3f800000,0x400ec7a7,0xbf829c58,0x3e1f8ec7,0xbf7f990e,0x3f7ff124]
        let captured=capturedWords.reduce(into:Data()) {$0.append(SaffireWire.bytes($1))}
        var legacy=actualSnapshot.effectsHardware!;legacy.savedParameters=nil
        for bank in 0..<4 {
            let offset=(0x64+bank*0x44)*4
            legacy.raw.replaceSubrange(offset..<offset+24,with:captured)
        }
        let recovered=SaffireEffectsSnapshot.liveParameters(legacy,rate:48000,hint:SaffireEffectsSession())!
        assert(abs(recovered.dsp[0].attack-13.252285822758964)<0.000001)
        assert(abs(recovered.dsp[0].release-91.87321420498444)<0.000001)
        var legacySnapshot=actualSnapshot;legacySnapshot.effectsHardware=legacy
        let legacyStore=SaffireEffectsStore();legacyStore.adopt(legacySnapshot)
        assert(legacyStore.ready && abs(legacyStore.session.dsp[0].attack-recovered.dsp[0].attack)<0.000001)
        var edited=recovered;edited.dsp[0].makeup += 1
        let gainPlan=try SaffireEffectsCodec.plan(.init(previous:recovered,current:edited),hardware:legacy)
        for bank in 0..<4 {
            let offset=(0x64+bank*0x44)*4
            let block=gainPlan.compactMap {action->Data? in
                if case .write(let address,let data)=action,address==offset {return data};return nil
            }.first!
            assert(block[16..<24]==captured[16..<24],"Gain edits must preserve exact per-bank attack/release words")
        }
        var retimed=recovered;retimed.dsp[0].attack=10
        let timingPlan=try SaffireEffectsCodec.plan(.init(previous:recovered,current:retimed),hardware:legacy)
        for action in timingPlan {
            if case .write(_,let block)=action,block.count==24 {
                assert(SaffireWire.word(block,20)==capturedWords[5],"An attack edit must preserve the release pole")
                assert(SaffireWire.word(block,16) != capturedWords[4])
            }
        }
        let fxElement=try SaffireSnapshotFX.element(recovered)
        let xml=Data(("<Pro24DSPCustom>"+fxElement.xmlString+"</Pro24DSPCustom>").utf8)
        let savedTiming=try SaffireEffectsSnapshot.parameters(from:xml)
        assert(abs(savedTiming.dsp[0].attack-recovered.dsp[0].attack)<0.000001 && savedTiming.dsp[0].release==recovered.dsp[0].release,
               "Save/reload must retain hardware timings beyond the legacy normalized range")
        var invalidTiming=recovered;invalidTiming.dsp[0].attack=0.5
        do {_ = try SaffireEffectsCodec.plan(.init(previous:recovered,current:invalidTiming),hardware:legacy);fatalError("Out-of-range knob edit accepted")}
        catch is SaffireDSPError {}
        var stopped=actualSnapshot
        stopped.effectsHardware?.raw.replaceSubrange(0x74..<0x78,with:[0,0,0,0])
        var activation:SaffireEffectsChange?
        reopened.onEdit={activation=$0;return true}
        reopened.adopt(stopped)
        assert(reopened.ready && !reopened.connected && activation==nil)
        let beforeActivation=reopened.session
        reopened.activateFX()
        assert(activation?.forceFX==true && activation?.current==beforeActivation)
        assert(activation?.current.dsp[0].threshold == -37,"Start FX must preserve live effects, not factory settings")
        store.clear();assert(!store.connected && !store.ready)
        print("Effects state passed: read-only live recovery at four rates, active-bank and endpoint validation, read-only retry, preserved-setting FX start and disconnect.")
    }
}
