import Foundation
@main struct VRMTransactions {
    static func fails(_ work:() throws->Void) {do {try work();fatalError("Expected failure")} catch {}}
    @MainActor static func main() throws {
        let dir=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
        defer {try? FileManager.default.removeItem(at:dir)}
        let length=0xb8a0
        let xml="""
        <vrmconfig><block_length>B8A0</block_length>
        <room id="0" uid="1024" name="Test Room"/><loudspeaker id="0" uid="2345" name="Test Speaker"/>
        <listener_position id="0" uid="4567"><offset x="0" y="0"/></listener_position>
        <items><_room id="0"><_loudspeaker id="0"><_lp id="0" lsp_id="0" loc_44k1="10" loc_48k0="B8B0"/></_loudspeaker></_room></items></vrmconfig>
        """
        try Data(xml.utf8).write(to:dir.appendingPathComponent("vrm.xml"))
        var bytes=Data(repeating:0,count:16)
        for family in 0..<2 {for _ in 0..<length/4 {bytes.append(contentsOf:family==0 ? [1,2,3,4]:[5,6,7,8])}}
        try bytes.write(to:dir.appendingPathComponent("vrm.dat"))
        let bundleResources=dir.appendingPathComponent("BundleResources",isDirectory:true)
        let bundled=bundleResources.appendingPathComponent("VRM",isDirectory:true)
        try FileManager.default.createDirectory(at:bundled,withIntermediateDirectories:true)
        fails {_ = try SaffireVRMLibrary.bundled(resources:bundleResources)}
        try FileManager.default.copyItem(at:dir.appendingPathComponent("vrm.xml"),to:bundled.appendingPathComponent("vrm.xml"))
        fails {_ = try SaffireVRMLibrary.bundled(resources:bundleResources)}
        try FileManager.default.copyItem(at:dir.appendingPathComponent("vrm.dat"),to:bundled.appendingPathComponent("vrm.dat"))
        let library=try SaffireVRMLibrary.bundled(resources:bundleResources),scene=library.scenes[0]
        let bundledStore=SaffireEffectsStore();bundledStore.loadBundledLibrary(resources:bundleResources)
        assert(bundledStore.library?.scenes==library.scenes)
        let missingStore=SaffireEffectsStore();var missingWrites=0
        missingStore.onEdit={_ in missingWrites += 1;return true}
        missingStore.loadBundledLibrary(resources:nil)
        assert(missingStore.library==nil && missingStore.message != nil && missingWrites==0)

        let coefficient=try library.coefficients(scene:scene,family44:true);assert(coefficient.prefix(4)==Data([4,3,2,1]))
        for rate in [44100,48000,88200,96000] {
            let io=ASFWDriverConnector();io.device.modelId=8;io.device.guid=0xfeed000000010000+UInt64(rate)
            io.word(io.ext+8*8+4,0x20000/4)
            let app=io.ext+0x6d64
            io.word(app+0x74,1)
            let rateIndex=UInt32([44100,48000,88200,96000].firstIndex(of:rate)!+1)
            io.word(DiceWire.generalBase+40+0x54,rateIndex<<8|1)
            io.onWrite={address,data in if address==app+0x5ec {io.word(address,0)}}
            let snapshot=try io.readSaffireMixer()
            var old=SaffireEffectsSession();old.rate=rate
            var next=old;next.dspMode="VRM";next.vrmRoomUID=scene.roomUID;next.vrmSpeakerUID=scene.speakerUID;next.vrmPositionUID=scene.positionUID
            let changed=try io.changeSaffireEffects(.init(previous:old,current:next,library:library),snapshot:snapshot)
            assert(changed.effectsHardware!.mode=="VRM")
            let controls=SaffireEffectsStore();var imported:[SaffireEffectsChange]=[]
            controls.onEdit={imported.append($0);return true}
            controls.adopt(changed);controls.loadLibrary(dir)
            assert(imported.count==1 && imported[0].previous.rate==0 && imported[0].current.rate==rate,
                   "Import must reapply the active VRM scene at the actual rate")
            assert(changed.effectsHardware!.word(0x5d0)==0x1024 && changed.effectsHardware!.word(0x5d4)==0x4567 && changed.effectsHardware!.word(0x5d8)==0x2345)
            let notices=io.writes.filter{$0.0==app+0x5ec}.map {SaffireWire.word($0.1,0)}
            assert(notices==[0x1c,0x1b,5,0x20])
            assert(!notices.contains(0x1e))
            assert(io.writes.contains{$0.0==app+0x45f0 && $0.1.prefix(4)==Data([4,3,2,1])})
            assert(io.writes.contains{$0.0==app+0x145f0 && $0.1.prefix(4)==Data([8,7,6,5])})
            assert(io.writes.allSatisfy{$0.1.count<=512})
            try io.saveSaffireEffectsToDevice(changed,library:library)
            assert(io.writes.last!.1==SaffireWire.bytes(0x1e))
            let count=io.writes.count
            io.word(app+0x45f0,0)
            fails {try io.saveSaffireEffectsToDevice(changed,library:library)}
            assert(io.writes.count==count)
            fails {_ = try io.changeSaffireEffects(.init(previous:old,current:next),snapshot:snapshot)}
            assert(io.writes.count==count)
        }
        try bytes.prefix(20).write(to:dir.appendingPathComponent("vrm.dat"))
        fails {_ = try SaffireVRMLibrary(directory:dir)}
        print("VRM transactions passed: original library schema, opaque coefficient byte order, four rates, bounded transfers, mode/reboot notices, explicit flash-only save and invalid-library preflight.")
    }
}
