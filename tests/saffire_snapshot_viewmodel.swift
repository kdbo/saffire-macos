import Foundation
final class SnapshotClockObserver:SaffireSampleRateObserving {
    var onChange:((Double?)->Void)?
    func start(guid:UInt64) {onChange?(48000)}
    func stop() {}
}
@MainActor @main struct SnapshotViewModelTests {
    static func wait(_ predicate:()->Bool) {
        let deadline=Date().addingTimeInterval(8)
        while !predicate() && Date()<deadline {RunLoop.main.run(until:Date().addingTimeInterval(0.005))}
        precondition(predicate(),"Snapshot operation timed out")
    }
    static func main() throws {
        let bus=ASFWDriverConnector();bus.device.guid=UInt64.random(in:1...UInt64.max)
        bus.word(DiceWire.generalBase+40+0x4c,0x20c);bus.word(DiceWire.generalBase+40+0x54,0x201);bus.word(DiceWire.generalBase+40+0x5c,48000)
        let destinations=Array(Set(SaffireSnapshotSignals.table(model:7,bank:.low,source:false).values)).sorted()
        bus.word(bus.ext+0xd24,UInt32(destinations.count))
        for (i,d) in destinations.enumerated() {bus.word(bus.ext+0xd28+UInt64(i*4),0xf000|UInt32(d))}
        let state=try bus.readSaffireMixer()
        var layout=SaffireConsoleLayout();layout.mixCountLimit=8;layout.stereoInputs=[];layout.channelNames[0]="Recorded guitar";layout.mixNames[0]="Phones"
        var matrix=state.mixer
        for cell in SaffireConsole.cells(outputs:[0,1],inputs:[0],level:0,pan:0.3) {SaffireWire.replace(&matrix,at:cell.offset,mask:.max,value:UInt32(cell.value))}
        let console=SaffireSnapshotConsole(layout:layout,matrix:matrix,muted:["0:2"],solo:["0:0"],mutedMixes:[],master:[0:-3])
        let data=try SaffireSnapshotFile.encode(state:state,console:console,effects:nil,name:"Import")
        let directory=FileManager.default.temporaryDirectory.appendingPathComponent("saffire-snapshot-vm-\(UUID())")
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        defer {try? FileManager.default.removeItem(at:directory)}
        let input=directory.appendingPathComponent("import.pro24"),output=directory.appendingPathComponent("export.pro24")
        try data.write(to:input)
        let vm=SaffireMixerViewModel(connector:bus,sampleRateObserver:SnapshotClockObserver())
        vm.refresh();wait {vm.snapshot != nil && !vm.isLoading}
        vm.openSnapshot(from:input);wait {!vm.isLoading && !vm.isSaving}
        precondition(vm.errorMessage==nil,vm.errorMessage ?? "Import failed")
        precondition(vm.layout.channelNames[0]=="Recorded guitar" && vm.layout.mixNames[0]=="Phones")
        precondition(vm.mutedStrips.contains("0:2") && vm.soloStrips.contains("0:0"))
        precondition(vm.snapshotFileURL==input)
        for cell in (try SaffireSnapshotFile(data:data,modelID:7)).console.effectiveCells() {
            precondition(abs(Int(vm.snapshot!.gain(output:cell.output,input:cell.input))-Int(cell.value))<=1)
        }
        precondition(!bus.writes.contains{$0.0==bus.ext+0x5c && SaffireWire.word($0.1,0)==0x80000007},"Import must not store flash")
        let count=bus.writes.count
        vm.saveSnapshot(to:output);wait {!vm.isSaving}
        precondition(vm.errorMessage==nil,vm.errorMessage ?? "Export failed")
        precondition(bus.writes.count==count,"Saving a computer snapshot must not write the device")
        let exported=try SaffireSnapshotFile(data:Data(contentsOf:output),modelID:7)
        precondition(exported.console.layout.channelNames[0]=="Recorded guitar")
        precondition(exported.console.solo==["0:0"] && exported.console.muted==["0:2"])
        try Data(String(data:data,encoding:.utf8)!.replacingOccurrences(of:"Pro24Snapshot",with:"Pro14Snapshot").utf8).write(to:input)
        vm.openSnapshot(from:input);wait {!vm.isSaving && !vm.isLoading}
        precondition(vm.errorMessage != nil && bus.writes.count==count)
        do {_ = try bus.changeSaffireMixer(.routes([.init(destination:0xb0,source:0x42)]),guid:bus.device.guid);fatalError("Ordinary capture route should be rejected")} catch {}
        print("Snapshot editor passed: XML import -> memory transport -> export, names, stereo/pan, mute/solo, no implicit flash, read-only file save and pre-write rejection.")
    }
}
