// Reader for the bundled VRM library; coefficient files are staged separately. Pro24 SendInSituCoefs uses opaque 32-bit coefficient words;
// this code does not interpret or reconstruct impulse responses.
import Foundation


struct SaffireVRMScene: Identifiable, Equatable {
    let roomUID, speakerUID, positionUID: UInt32
    let room, speaker, position: String
    let offset44, offset48: UInt64
    var listenerX=0.0
    var listenerY=0.0
    var id: String { "\(roomUID)-\(speakerUID)-\(positionUID)" }
}
final class SaffireVRMLibrary: @unchecked Sendable {
    let scenes: [SaffireVRMScene]
    let dataURL: URL
    let blockLength: Int
    static func bundled(resources:URL?) throws -> SaffireVRMLibrary {
        guard let resources else {throw SaffireDSPError.invalid("VRM library is not included in this build.")}
        let directory=resources.appendingPathComponent("VRM",isDirectory:true)
        guard ["vrm.xml","vrm.dat"].allSatisfy({FileManager.default.fileExists(atPath:directory.appendingPathComponent($0).path)}) else {
            throw SaffireDSPError.invalid("VRM library is not included in this build.")
        }
        return try SaffireVRMLibrary(directory:directory)
    }
    init(directory: URL) throws {
        let rootURL = directory.pathExtension == "app" ? directory.appendingPathComponent("Contents/Resources") : directory
        let xmlURL=rootURL.appendingPathComponent("vrm.xml")
        dataURL=rootURL.appendingPathComponent("vrm.dat")
        let xml=try Data(contentsOf:xmlURL)
        guard xml.count <= 2_000_000 else { throw SaffireDSPError.invalid("VRM library XML is too large.") }
        let document=try XMLDocument(data:xml,options:[.nodeLoadExternalEntitiesNever])
        guard let root=document.rootElement(), root.name == "vrmconfig",
              let lengthText=root.elements(forName:"block_length").first?.stringValue,
              let length=Int(lengthText,radix:16), length == 0xb8a0 else {
            throw SaffireDSPError.invalid("Unsupported VRM library format.")
        }
        blockLength=length
        func attr(_ element: XMLElement,_ name:String) throws -> String {
            guard let s=element.attribute(forName:name)?.stringValue else {throw SaffireDSPError.invalid("Incomplete VRM library metadata.")}; return s
        }
        func definitions(_ tag:String) throws -> [Int:XMLElement] {
            var result: [Int:XMLElement]=[:]
            for element in root.elements(forName:tag) {
                guard let id=Int(try attr(element,"id")), result[id]==nil else {throw SaffireDSPError.invalid("Invalid VRM library ID.")}
                result[id]=element
            }
            return result
        }
        let rooms=try definitions("room"),speakers=try definitions("loudspeaker"),positions=try definitions("listener_position")
        var result: [SaffireVRMScene]=[]
        let fileSize=try FileManager.default.attributesOfItem(atPath:dataURL.path)[.size] as? NSNumber
        guard let size=fileSize?.uint64Value, size < 1_000_000_000 else {throw SaffireDSPError.invalid("VRM coefficient file is missing or too large.")}
        for room in root.elements(forName:"items").flatMap({$0.elements(forName:"_room")}) {
            guard let rid=Int(try attr(room,"id")), let r=rooms[rid] else {throw SaffireDSPError.invalid("Unknown VRM room.")}
            for speaker in room.elements(forName:"_loudspeaker") {
                guard let sid=Int(try attr(speaker,"id")), let s=speakers[sid] else {throw SaffireDSPError.invalid("Unknown VRM speaker.")}
                for position in speaker.elements(forName:"_lp") {
                    guard let pid=Int(try attr(position,"id")), let p=positions[pid],
                          let ruid=UInt32(try attr(r,"uid"),radix:16), let suid=UInt32(try attr(s,"uid"),radix:16),
                          let puid=UInt32(try attr(p,"uid"),radix:16),
                          let a=UInt64(try attr(position,"loc_44k1"),radix:16),let b=UInt64(try attr(position,"loc_48k0"),radix:16),
                          a >= 16, b >= 16, a <= size, b <= size,
                          UInt64(length)<=size-a,UInt64(length)<=size-b else {throw SaffireDSPError.invalid("VRM coefficient block exceeds the file.")}
                    let offset=p.elements(forName:"offset").first
                    let x=offset?.attribute(forName:"x")?.stringValue ?? "0"
                    let y=offset?.attribute(forName:"y")?.stringValue ?? "0"
                    result.append(.init(roomUID:ruid,speakerUID:suid,positionUID:puid,room:try attr(r,"name"),speaker:try attr(s,"name"),position:"\(pid+1) · x \(x), y \(y)",offset44:a,offset48:b,
                                        listenerX:Double(x).flatMap {$0.isFinite ? $0:nil} ?? 0,
                                        listenerY:Double(y).flatMap {$0.isFinite ? $0:nil} ?? 0))
                }
            }
        }
        guard !result.isEmpty,Set(result.map(\.id)).count==result.count else {throw SaffireDSPError.invalid("VRM library contains no unique scenes.")}
        scenes=result
    }
    struct Choice: Identifiable, Equatable {
        let id: UInt32
        let name: String
    }
    var rooms:[Choice] {
        var seen=Set<UInt32>()
        return scenes.compactMap {seen.insert($0.roomUID).inserted ? Choice(id:$0.roomUID,name:$0.room):nil}
    }
    func speakers(room:UInt32)->[Choice] {
        var seen=Set<UInt32>()
        return scenes.filter {$0.roomUID==room}.compactMap {seen.insert($0.speakerUID).inserted ? Choice(id:$0.speakerUID,name:$0.speaker):nil}
    }
    func positions(room:UInt32,speaker:UInt32)->[SaffireVRMScene] {
        scenes.filter {$0.roomUID==room && $0.speakerUID==speaker}
    }
    func selecting(room:UInt32,speaker:UInt32?,position:UInt32?)->SaffireVRMScene? {
        let matching=scenes.filter {$0.roomUID==room}
        let speakerMatches=matching.filter {$0.speakerUID==speaker}
        let available=speakerMatches.isEmpty ? matching:speakerMatches
        return available.first {$0.positionUID==position} ?? available.first
    }
    // Same independent-axis projection as VRM Box, using the XML offsets.
    func point(_ scene:SaffireVRMScene)->(x:Double,y:Double) {
        let available=positions(room:scene.roomUID,speaker:scene.speakerUID)
        let x=max(available.map {abs($0.listenerX)}.max() ?? 0,0.000001)
        let back=max(available.map {-$0.listenerY}.max() ?? 0,0.000001)
        return (0.5+0.32*scene.listenerX/x,0.55+0.27*(-scene.listenerY)/back)
    }
    func scene(_ state:SaffireEffectsSession) -> SaffireVRMScene? {
        scenes.first { $0.roomUID==state.vrmRoomUID && $0.speakerUID==state.vrmSpeakerUID && $0.positionUID==state.vrmPositionUID }
    }
    func coefficients(scene:SaffireVRMScene,family44:Bool) throws -> Data {
        guard scenes.contains(scene) else {throw SaffireDSPError.invalid("VRM scene is not part of this library.")}
        let file=try FileHandle(forReadingFrom:dataURL);defer{try? file.close()}
        try file.seek(toOffset:family44 ? scene.offset44 : scene.offset48)
        guard let data=try file.read(upToCount:blockLength),data.count==blockLength else {throw SaffireDSPError.invalid("Incomplete VRM coefficient block.")}
        // Original GetCoefBlock reads native little-endian uint32 words and
        // setAppSpaceBlock sends each through the big-endian DICE register API.
        var wire=Data();wire.reserveCapacity(data.count)
        for i in stride(from:0,to:data.count,by:4) {wire.append(contentsOf:data[i..<i+4].reversed())}
        return wire
    }
}
