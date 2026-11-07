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
        for word:[UInt8] in [[1,2,3,4],[5,6,7,8],[9,10,11,12],[13,14,15,16]] {for _ in 0..<length/4 {bytes.append(contentsOf:word)}}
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

        let secondDir=dir.appendingPathComponent("Second")
        try FileManager.default.createDirectory(at:secondDir,withIntermediateDirectories:true)
        let secondXML=xml.replacingOccurrences(of:"4567",with:"4568")
            .replacingOccurrences(of:"loc_44k1=\"10\"",with:"loc_44k1=\"\(String(16+2*length,radix:16))\"")
            .replacingOccurrences(of:"loc_48k0=\"B8B0\"",with:"loc_48k0=\"\(String(16+3*length,radix:16))\"")
        try Data(secondXML.utf8).write(to:secondDir.appendingPathComponent("vrm.xml"))
        try bytes.write(to:secondDir.appendingPathComponent("vrm.dat"))
        let secondLibrary=try SaffireVRMLibrary(directory:secondDir),secondScene=secondLibrary.scenes[0]

        let coefficient=try library.coefficients(scene:scene,family44:true);assert(coefficient.prefix(4)==Data([4,3,2,1]))
        for rate in [44100,48000,88200,96000] {
            let io=ASFWDriverConnector();io.device.modelId=8;io.device.guid=0xfeed000000010000+UInt64(rate)
            io.word(io.ext+8*8+4,0x20000/4)
            let app=io.ext+0x6d64
            io.word(app+0x74,1)
            let rateIndex=UInt32([44100,48000,88200,96000].firstIndex(of:rate)!+1)
            io.word(DiceWire.generalBase+40+0x54,rateIndex<<8|1)
            let routeBase=io.ext+UInt64([44100,48000].contains(rate) ? 0xd24:0x2d24)
            let dspLeft:UInt8=[44100,48000].contains(rate) ? 0x4e:0x46,dspRight=dspLeft+1
            // Original FX defaults: Mix 1/2 on Line 3/4, Anlg 1/2 through the
            // channel strips, FX returns to capture and mixer inputs 1/2.
            let fxIn:UInt8=[44100,48000].contains(rate) ? 0x48:0x44,fxReturn=fxIn
            let audio:[(UInt8,UInt8)]=[(0x42,0x20),(0x43,0x21),(fxIn,0x42),(fxIn+1,0x43),(0xb0,fxReturn),(0xb1,fxReturn+1),(0x20,fxReturn),(0x21,fxReturn+1)]
            io.word(routeBase,12)
            for (index,route) in audio.enumerated() {io.word(routeBase+4+UInt64(index*4),UInt32(route.1)<<8|UInt32(route.0))}
            io.word(routeBase+36,0x2800|UInt32(dspLeft));io.word(routeBase+40,0x2900|UInt32(dspRight))
            // Anlg In 1 already owns mixer input 3; Monitor 1/2 is untouched.
            io.word(routeBase+44,0x4222);io.word(routeBase+48,0x2040)
            // Headphone 2 / Line 5/6 also carries Mix 1/2 by default.
            let line5:UInt8=[44100,48000].contains(rate) ? 0x44:0x48
            io.word(routeBase,14);io.word(routeBase+52,0x2000|UInt32(line5));io.word(routeBase+56,0x2100|UInt32(line5+1))
            var runningMode:UInt32=0
            var activated=Data(),staged=Data()
            io.onWrite={address,data in
                if address==app+0x5ec {
                    let command=SaffireWire.word(data,0)
                    if command==0x20 {
                        runningMode=SaffireWire.word(io.readDiceBlock(node:0xffc1,base:app,offset:0x70,length:4)!,0)&1
                        // A reboot restores old scene data; RAM writes before
                        // it cannot prove the selected scene became active.
                        io.word(app+0x45f0,0);io.word(app+0x145f0,0)
                    }
                    if command==0x1b {
                        // MixControl stages the scene before DSP_REBOOT as well;
                        // only the load after boot proves which scene is active.
                        let current=try! io.readSaffireMixer(guid:io.device.guid)
                        assert(current.source(destination:dspLeft)==0xa0 && current.source(destination:dspRight)==0xa1,
                               "VRM activation requires the ARM coefficient stream connected to DSP inputs 2/3")
                        let slot=io.readDiceBlock(node:0xffc1,base:app,offset:[44100,88200].contains(rate) ? 0x45f0:0x145f0,length:4)!
                        if runningMode==1 {activated=slot} else {staged=slot}
                    }
                    io.word(address,0)
                }
            }
            let snapshot=try io.readSaffireMixer()
            var old=SaffireEffectsSession();old.rate=rate
            var next=old;next.dspMode="VRM";next.vrmRoomUID=scene.roomUID;next.vrmSpeakerUID=scene.speakerUID;next.vrmPositionUID=scene.positionUID
            let missingRoute=ASFWDriverConnector();missingRoute.device=io.device;missingRoute.memory=io.memory
            missingRoute.word(routeBase,8)
            fails {_ = try missingRoute.changeSaffireEffects(.init(previous:old,current:next,library:library),snapshot:snapshot)}
            assert(missingRoute.writes.isEmpty,"Missing coefficient routes must fail preflight before changing mode or RAM")
            let changed=try io.changeSaffireEffects(.init(previous:old,current:next,library:library),snapshot:snapshot)
            assert(changed.effectsHardware!.mode=="VRM")
            assert(changed.source(destination:dspLeft)==0xa0 && changed.source(destination:dspRight)==0xa1)
            // setInSituRouting: the headphone mix, not Anlg 1/2, is processed.
            let vrmRoutes:[UInt8:UInt8]=[0x42:fxReturn,0x43:fxReturn+1,fxIn:0x20,fxIn+1:0x21,0xb0:0x42,0xb1:0x43,0x20:0xf0,0x21:0x43]
            for index in 0..<snapshot.routeCount {
                let destination=UInt8(truncatingIfNeeded:SaffireWire.word(snapshot.routes,4+index*4))
                if [dspLeft,dspRight].contains(destination) {continue}
                assert(changed.source(destination:destination)==(vrmRoutes[destination] ?? snapshot.source(destination:destination)),
                       "VRM routing mismatch at 0x\(String(destination,radix:16)) for \(rate) Hz")
            }
            assert(changed.mixOutputAssignment(destination:0x42)==0x20 && changed.mixOutputAssignment(destination:0x43)==0x21,
                   "The headphone mix stays assigned to Line 3/4 while VRM processes it")
            assert(SaffireDSPRouting.mixDestination(changed,for:0x42)==fxIn && SaffireDSPRouting.mixDestination(snapshot,for:0x42)==0x42)
            assert(SaffireDSPRouting.headphoneLink(changed)==false && SaffireDSPRouting.headphoneLink(snapshot)==nil,
                   "Headphone 2 starts unlinked and is only offered while VRM processes headphone 1")
            fails {_ = try SaffireDSPRouting.linkChanges(snapshot,linked:true)}
            let unlinked=try SaffireDSPRouting.linkChanges(changed,linked:false);assert(unlinked.isEmpty)
            let again=try SaffireDSPRouting.changes(changed,bank:changed.rateBank!,from:"FX",to:"VRM")
            assert(again.isEmpty,"An already processed headphone path must not be routed into the DSP again")
            let controls=SaffireEffectsStore();var imported:[SaffireEffectsChange]=[]
            controls.onEdit={imported.append($0);return true}
            controls.adopt(changed);controls.loadLibrary(dir)
            assert(imported.isEmpty,"Reading the device and loading scene names must not upload or alter its active VRM scene")
            assert(controls.session.vrmRoomUID==scene.roomUID && controls.session.vrmSpeakerUID==scene.speakerUID && controls.session.vrmPositionUID==scene.positionUID)
            assert(controls.session.room==scene.room && controls.session.speaker==scene.speaker)
            assert(controls.session.dspMode=="VRM" && controls.message==nil)
            assert(changed.effectsHardware!.word(0x5d0)==0x1024 && changed.effectsHardware!.word(0x5d4)==0x4567 && changed.effectsHardware!.word(0x5d8)==0x2345)
            let allNotices=io.writes.filter{$0.0==app+0x5ec}.map {SaffireWire.word($0.1,0)}
            let notices=allNotices.filter {$0>2}
            // The outputs stay muted from before the DSP routing until the
            // scene is active again after the reboot.
            // Output controls are quadlets; the route table is the first block write.
            let firstRoute=io.writes.firstIndex {$0.1.count>4}!
            assert(io.writes.prefix(firstRoute).filter{$0.0==app+0x5ec}.map{SaffireWire.word($0.1,0)}==[2,1,1,1,1,1,1],"\(allNotices)")
            assert(allNotices.suffix(7)==[1,1,1,1,1,1,2] && changed.outputs.raw==snapshot.outputs.raw,"\(allNotices)")
            assert(notices==[0x1c,0x1b,5,0x20,0x1b,5],"Scene and bypass are staged before DSP_REBOOT and activated again after boot: \(notices)")
            // The router feeds the outputs from Off across the reboot and
            // reconnects them before they are unmuted.
            func source(_ table:Data,_ destination:UInt8)->UInt8? {
                (0..<Int(SaffireWire.word(table,0))).map {SaffireWire.word(table,4+$0*4)}
                    .first {UInt8(truncatingIfNeeded:$0)==destination}.map {UInt8(truncatingIfNeeded:$0>>8)}
            }
            let reboot=io.writes.firstIndex {$0.0==app+0x5ec && SaffireWire.word($0.1,0)==0x20}!
            let unmute=io.writes.lastIndex {$0.0==app+0x5ec && SaffireWire.word($0.1,0)==1}!
            let tables=io.writes.indices.filter {io.writes[$0].0<app && io.writes[$0].1.count>4}
            let outputs:[UInt8]=[0x40,0x41,0x42,0x43,0x06,0x07]+([44100,48000].contains(rate) ? [line5,line5+1]:[])
            let rebootTable=io.writes[tables.last {$0<reboot}!].1
            for destination in outputs where snapshot.source(destination:destination) != nil {
                assert(source(rebootTable,destination)==0xf0,"Output 0x\(String(destination,radix:16)) must be fed from Off while the DSP reboots at \(rate) Hz")
            }
            assert(tables.contains {$0>reboot && $0<unmute},"The outputs are reconnected before they are unmuted")
            assert(staged==([44100,88200].contains(rate) ? Data([4,3,2,1]):Data([8,7,6,5])),"The VRM program must boot with the selected scene staged")
            assert(activated==([44100,88200].contains(rate) ? Data([4,3,2,1]):Data([8,7,6,5])))
            assert(!notices.contains(0x1e))
            assert(io.writes.contains{$0.0==app+0x45f0 && $0.1.prefix(4)==Data([4,3,2,1])})
            assert(io.writes.contains{$0.0==app+0x145f0 && $0.1.prefix(4)==Data([8,7,6,5])})
            assert(io.writes.allSatisfy{$0.1.count<=512})
            let beforeReload=io.writes.count
            let reloaded=try io.changeSaffireEffects(.init(previous:next,current:next,forceVRM:true,library:library),snapshot:changed)
            let reloadNotices=io.writes.dropFirst(beforeReload).filter{$0.0==app+0x5ec}.map {SaffireWire.word($0.1,0)}
            assert(reloadNotices==[0x1b],"Reloading an unchanged scene must upload and activate the DAT block without rebooting or saving flash")
            assert(reloaded.effectsHardware!.mode=="VRM")
            try io.saveSaffireEffectsToDevice(changed,library:library)
            assert(io.writes.last!.1==SaffireWire.bytes(0x1e))
            let count=io.writes.count
            io.word(app+0x45f0,0)
            fails {try io.saveSaffireEffectsToDevice(changed,library:library)}
            assert(io.writes.count==count)
            fails {_ = try io.changeSaffireEffects(.init(previous:old,current:next),snapshot:snapshot)}
            assert(io.writes.count==count)
            var second=next;second.vrmPositionUID=secondScene.positionUID
            let beforeSecond=io.writes.count
            let another=try io.changeSaffireEffects(.init(previous:next,current:second,library:secondLibrary),snapshot:reloaded)
            assert(activated==([44100,88200].contains(rate) ? Data([12,11,10,9]):Data([16,15,14,13])),"Another scene must activate different coefficient bytes")
            assert(another.effectsHardware!.word(0x5d4)==secondScene.positionUID)
            assert(!io.writes.dropFirst(beforeSecond).contains{$0.0==io.ext+0x5c},"An intact VRM data route must not be rewritten for each scene")
            // LinkHeadphoneOps(true): Line 5/6 also receives the processed returns.
            let link=try SaffireDSPRouting.linkChanges(another,linked:true)
            assert(link==[.init(destination:line5,source:fxReturn),.init(destination:line5+1,source:fxReturn+1)])
            let linked=try io.changeSaffireMixer(.routes(link),guid:io.device.guid,cached:another,restoringSnapshot:true)
            assert(SaffireDSPRouting.headphoneLink(linked)==true)
            assert(linked.mixOutputAssignment(destination:line5)==0x20 && SaffireDSPRouting.mixDestination(linked,for:line5)==fxIn)
            let unlink=try SaffireDSPRouting.linkChanges(linked,linked:false)
            assert(unlink==[.init(destination:line5,source:0x20),.init(destination:line5+1,source:0x21)],
                   "Unlinking returns the unprocessed headphone mix to Line 5/6")
            // Returning to FX unlinks headphone 2 before restoring the FX path.
            let restored=try io.changeSaffireEffects(.init(previous:second,current:old),snapshot:linked)
            assert(restored.effectsHardware!.mode=="FX")
            assert(restored.source(destination:dspLeft)==0x28 && restored.source(destination:dspRight)==0x29,"Returning to FX must reconnect both reverb sends")
            for index in 0..<snapshot.routeCount {
                let destination=UInt8(truncatingIfNeeded:SaffireWire.word(snapshot.routes,4+index*4))
                // setFxRouting does not restore mixer inputs moved off the returns.
                let expected:UInt8?=[0x20:0xf0,0x21:0x43][destination] ?? snapshot.source(destination:destination)
                assert(restored.source(destination:destination)==expected,"FX routing mismatch at 0x\(String(destination,radix:16)) for \(rate) Hz")
            }
            // A VRM state without the headphone path must not put Anlg 1/2 on Line 3/4.
            var partial=snapshot;partial.effectsHardware=changed.effectsHardware
            let repair=try SaffireDSPRouting.changes(partial,bank:partial.rateBank!,from:"VRM",to:"FX")
            assert(!repair.contains{$0.destination==0x42 || $0.destination==0x43})
        }
        // Room/speaker choices expose only measured combinations. Changing room
        // keeps a compatible speaker/position, or falls back to a valid scene.
        let hierarchyXML=xml.replacingOccurrences(of:"<items>",with:"""
        <room id="1" uid="1025" name="Other Room"/>
        <loudspeaker id="1" uid="2346" name="Other Speaker"/>
        <listener_position id="1" uid="4568"><offset x="-1" y="-1"/></listener_position>
        <items><_room id="1"><_loudspeaker id="1"><_lp id="1" loc_44k1="10" loc_48k0="B8B0"/></_loudspeaker></_room>
        """).replacingOccurrences(of:"</_loudspeaker></_room></items>",with:"<_lp id=\"1\" loc_44k1=\"10\" loc_48k0=\"B8B0\"/></_loudspeaker></_room></items>")
        try Data(hierarchyXML.utf8).write(to:dir.appendingPathComponent("vrm.xml"))
        let hierarchy=try SaffireVRMLibrary(directory:dir)
        assert(hierarchy.rooms.map(\.id)==[0x1025,0x1024])
        assert(hierarchy.speakers(room:0x1025).map(\.id)==[0x2346])
        assert(hierarchy.positions(room:0x1024,speaker:0x2345).count==2)
        assert(hierarchy.positions(room:0x1024,speaker:0x2346).isEmpty)
        let retained=hierarchy.selecting(room:0x1024,speaker:0x2345,position:0x4568)!
        assert(retained.positionUID==0x4568)
        let fallback=hierarchy.selecting(room:0x1025,speaker:0x2345,position:0x4567)!
        assert(fallback.speakerUID==0x2346 && fallback.positionUID==0x4568)
        assert(hierarchy.selecting(room:999,speaker:nil,position:nil)==nil)
        let point=hierarchy.point(retained)
        assert(abs(point.x-0.18)<0.0001 && abs(point.y-0.82)<0.0001)
        assert(library.point(scene).x==0.5 && library.point(scene).y==0.55)
        try bytes.prefix(20).write(to:dir.appendingPathComponent("vrm.dat"))
        fails {_ = try SaffireVRMLibrary(directory:dir)}
        print("VRM transactions passed: original library schema, opaque coefficient byte order, four rates, bounded transfers, mode/reboot notices, explicit flash-only save, ARM coefficient routing, distinct scenes, FX routing restoration and invalid-library preflight.")
    }
}
