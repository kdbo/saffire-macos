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
        store.defaults();assert(changes.count==1 && changes[0].forceFX)
        let session=changes[0].current
        let plan=try SaffireEffectsCodec.plan(changes[0],hardware:snapshot.effectsHardware!)
        for action in plan {
            if case .write(let offset,let data)=action {io.put(app+UInt64(offset),data)}
            if case .patch(let offset,let mask,let value)=action {
                let old=SaffireWire.word(io.readDiceBlock(node:0xffc1,base:app,offset:offset,length:4)!,0)
                io.word(app+UInt64(offset),(old & ~mask)|(value & mask))
            }
        }
        snapshot=try io.readSaffireMixer();snapshot.effectsHardware?.savedParameters=session
        store.adopt(snapshot);assert(store.ready)
        store.dsp(0){$0.threshold = -30};assert(changes.count==2)
        // Editing another channel preserves the original input gain fields.
        var saved=session;saved.dsp[0].eqInput=0;saved.dsp[0].compressorInput=0
        snapshot.effectsHardware?.savedParameters=saved
        store.adopt(snapshot);assert(store.ready)
        // Stale saved parameters must never be treated as live knob values.
        snapshot.effectsHardware?.raw.replaceSubrange(0x190..<0x194,with:[0,0,0,0])
        store.adopt(snapshot);assert(!store.ready)
        store.clear();assert(!store.connected && !store.ready)
        print("Effects state passed: read-only startup, explicit defaults, coefficient-validated knob adoption, stale-state rejection and disconnect.")
    }
}
