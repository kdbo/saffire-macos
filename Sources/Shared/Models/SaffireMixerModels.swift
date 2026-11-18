// Modified by saffire-macos: non-DSP Pro 24 mixer.
// Register behavior checked against ALSA snd-firewire-ctl-services 7654d40:
// protocols/dice/src/focusrite.rs:83-195,275-325,387-445 and focusrite/spro24.rs.
// Original implementation; no reference code copied.
import Foundation

enum SaffireMixerError: LocalizedError {
    case unavailable(String)
    var errorDescription: String? {
        switch self { case .unavailable(let message): return message }
    }
}
nonisolated enum SaffireWire {
    static func word(_ data: Data, _ offset: Int) -> UInt32 {
        data.dropFirst(offset).prefix(4).reduce(0) { ($0 << 8) | UInt32($1) }
    }
    static func bytes(_ value: UInt32) -> Data {
        Data([UInt8(truncatingIfNeeded: value >> 24), UInt8(truncatingIfNeeded: value >> 16),
              UInt8(truncatingIfNeeded: value >> 8), UInt8(truncatingIfNeeded: value)])
    }
    static func replace(_ data: inout Data, at offset: Int, mask: UInt32, value: UInt32) {
        let updated = (word(data, offset) & ~mask) | (value & mask)
        data.replaceSubrange(offset..<offset + 4, with: bytes(updated))
    }
}
// Raw device-change notifications forwarded by the DICE owner, not control values.
struct DiceDeviceNotification: Equatable {
    static let discriminator:UInt64=0x44494345
    static let monitorMask:UInt32=(1<<21)|(1<<22)
    let sequence:UInt64
    let guid:UInt64
    let generation:UInt32
    let bits:UInt32
    static func decode(_ words:[UInt64])->Self? {
        guard words.count==5,words[1]==discriminator,words[0] != 0,words[2] != 0,
              words[3]<=UInt64(UInt32.max),words[4]<=UInt64(UInt32.max) else {return nil}
        return .init(sequence:words[0],guid:words[2],generation:UInt32(words[3]),bits:UInt32(words[4]))
    }
}
struct SaffireOutputState {
    let raw: Data
    let channelCount: Int
    init(_ raw: Data, channelCount: Int = 6) throws {
        guard raw.count == 80, (1...10).contains(channelCount),
              (0..<channelCount).allSatisfy({ channel in
                  let packed = SaffireWire.word(raw, 8 + channel / 2 * 4)
                  return ((packed >> (channel % 2 * 8)) & 255) <= 127
              }) else { throw SaffireMixerError.unavailable("Invalid output state; controls are disabled.") }
        self.raw = raw
        self.channelCount = channelCount
    }
    func sameControls(as other:Self)->Bool {
        guard channelCount==other.channelCount,mute==other.mute,dim==other.dim else {return false}
        return (0..<channelCount).allSatisfy {
            level($0)==other.level($0) && muted($0)==other.muted($0) &&
            hardwareControlled($0)==other.hardwareControlled($0) &&
            assigned($0,dim:false)==other.assigned($0,dim:false) && assigned($0,dim:true)==other.assigned($0,dim:true)
        }
    }
    var mute: Bool { SaffireWire.word(raw, 0) != 0 }
    var dim: Bool { SaffireWire.word(raw, 4) != 0 }
    func level(_ channel: Int) -> Int {
        127 - Int((SaffireWire.word(raw, 8 + channel / 2 * 4) >> (channel % 2 * 8)) & 255)
    }
    func muted(_ channel: Int) -> Bool {
        SaffireWire.word(raw, 0x1c + channel / 2 * 4) & (1 << (channel % 2 + 2)) != 0
    }
    func hardwareControlled(_ channel: Int) -> Bool {
        SaffireWire.word(raw, 0x1c + channel / 2 * 4) & (1 << (channel % 2)) != 0
    }
    func assigned(_ channel: Int, dim: Bool) -> Bool {
        SaffireWire.word(raw, 0x30) & (1 << (channel + (dim ? 10 : 0))) != 0
    }
}
enum SaffireEdit {
    case masterMute(Bool), masterDim(Bool)
    case level(Int, Int), mute(Int, Bool), hardwareControl(Int, Bool), assignMute(Int, Bool), assignDim(Int, Bool)
    case instrument(Int, Bool), sensitiveLine(Int, Bool)
    case route(Int, UInt8)
    case gain(Int, Int, UInt16)
    case matrix(String, [SaffireGainChange])
    case routes([SaffireRouteChange])
    case effects(SaffireEffectsChange)
    case pfl([Int]?)

    var key: String {
        switch self {
        case .pfl: return "pfl"
        case .effects: return "effects"
        case .masterMute: return "masterMute"
        case .masterDim: return "masterDim"
        case .level(let c, _): return "level-\(c)"
        case .mute(let c, _): return "mute-\(c)"
        case .hardwareControl(let c, _): return "hardware-\(c)"
        case .assignMute(let c, _): return "assignMute-\(c)"
        case .assignDim(let c, _): return "assignDim-\(c)"
        case .instrument(let c, _): return "instrument-\(c)"
        case .sensitiveLine(let c, _): return "sensitiveLine-\(c)"
        case .route(let c, _): return "route-\(c)"
        case .gain(let o, let i, _): return "gain-\(o)-\(i)"
        case .matrix(let key, _): return "matrix-" + key
        case .routes(let routes): return "routes-" + routes.map { String($0.destination) }.sorted().joined(separator: "-")
        }
    }
    var isRoute: Bool { if case .pfl = self { return true }; return routingChanges != nil }
    var routingChanges: [SaffireRouteChange]? {
        switch self {
        case .route(let output, let source):
            guard (0..<6).contains(output) else { return [] }
            return [.init(destination: UInt8(0x40 + output), source: source)]
        case .routes(let changes): return changes
        default: return nil
        }
    }

    // Compare the defined fields, including the paired channel. Firmware may
    // normalize reserved bits when applying a software notice.
    // ALSA focusrite.rs:83-195,387-445 and mixer_section.rs:44-58.
    func readbackMatches(expected: Data, actual: Data, outputCount: Int = 6) -> Bool {
        guard expected.count == actual.count else { return false }
        if isRoute { return expected == actual }
        guard expected.count == 4 else { return false }
        let mask: UInt32
        switch self {
        case .level, .gain: mask = 0x0000ffff
        case .mute, .hardwareControl: mask = 0x0000000f
        case .assignMute, .assignDim:
            guard (1...10).contains(outputCount) else { return false }
            let channels = UInt32((1 << outputCount) - 1)
            mask = channels | (channels << 10)
        case .instrument: mask = 0x00020002
        case .sensitiveLine: mask = 0x00010001
        case .masterMute, .masterDim: mask = .max
        case .route, .routes, .matrix, .effects, .pfl: return false // handled separately
        }
        return (SaffireWire.word(expected, 0) & mask) == (SaffireWire.word(actual, 0) & mask)
    }

    func applicationChange(output: Data, input: Data, outputCount: Int = 6) throws -> (offset: Int, value: UInt32, notice: UInt32)? {
        guard output.count == 80, input.count == 8, (1...10).contains(outputCount) else {
            throw SaffireMixerError.unavailable("Incomplete control state.")
        }
        var raw = output
        var position = 0
        var notice: UInt32 = 1
        var sectionOffset = 0x0c
        func check(_ channel: Int, _ count: Int) throws {
            guard (0..<count).contains(channel) else { throw SaffireMixerError.unavailable("Invalid channel.") }
        }
        switch self {
        case .masterMute(let enabled):
            position = 0; notice = 2
            SaffireWire.replace(&raw, at: position, mask: .max, value: enabled ? 1 : 0)
        case .masterDim(let enabled):
            position = 4; notice = 2
            SaffireWire.replace(&raw, at: position, mask: .max, value: enabled ? 1 : 0)
        case .level(let channel, let value):
            try check(channel, outputCount)
            guard (0...127).contains(value) else { throw SaffireMixerError.unavailable("Invalid level.") }
            position = 8 + channel / 2 * 4
            let shift = channel % 2 * 8
            SaffireWire.replace(&raw, at: position, mask: 255 << shift, value: UInt32(127 - value) << shift)
        case .mute(let channel, let enabled):
            try check(channel, outputCount)
            position = 0x1c + channel / 2 * 4
            let mask: UInt32 = 1 << (channel % 2 + 2)
            SaffireWire.replace(&raw, at: position, mask: mask, value: enabled ? mask : 0)
        case .hardwareControl(let channel, let enabled):
            try check(channel, outputCount)
            position = 0x1c + channel / 2 * 4
            let mask: UInt32 = 1 << (channel % 2)
            SaffireWire.replace(&raw, at: position, mask: mask, value: enabled ? mask : 0)
        case .assignMute(let channel, let enabled), .assignDim(let channel, let enabled):
            try check(channel, outputCount)
            position = 0x30; notice = 3
            let shift: Int
            if case .assignDim = self { shift = channel + 10 } else { shift = channel }
            let mask: UInt32 = 1 << shift
            SaffireWire.replace(&raw, at: position, mask: mask, value: enabled ? mask : 0)
        case .instrument(let channel, let enabled), .sensitiveLine(let channel, let enabled):
            try check(channel, 2)
            raw = input; sectionOffset = 0x58; notice = 4
            let mask: UInt32
            if case .instrument = self { position = 0; mask = 2 << (channel * 16) }
            else { position = 4; mask = 1 << (channel * 16) }
            SaffireWire.replace(&raw, at: position, mask: mask, value: enabled ? mask : 0)
        case .route, .routes, .gain, .matrix, .effects, .pfl: return nil
        }
        return (sectionOffset + position, SaffireWire.word(raw, position), notice)
    }
}
// Pending slider values supersede older unsent values for the same control.
// Changes to other controls keep their order; an in-flight write is never replaced.
struct SaffireEditQueue {
    private(set) var waiting: [SaffireEdit] = []
    mutating func enqueue(_ edit: SaffireEdit) {
        if let index = waiting.firstIndex(where: { $0.key == edit.key }) {
            if case .effects(let previous) = waiting[index], case .effects(let incoming) = edit {
                var merged = incoming
                merged.previous = previous.previous
                merged.forceFX = merged.forceFX || previous.forceFX
                merged.forceVRM = merged.forceVRM || previous.forceVRM
                if merged.library == nil { merged.library = previous.library }
                waiting[index] = .effects(merged)
                return
            }
            if case .matrix(let key, let previous) = waiting[index],
               case .matrix(_, let incoming) = edit,
               (try? SaffireGainChange.validate(previous)) != nil,
               (try? SaffireGainChange.validate(incoming)) != nil {
                // Per-cell deltas must merge: replacing a pending bus edit
                // would discard a different fader moved during the same write.
                var cells: [Int: SaffireGainChange] = [:]
                for cell in previous { cells[cell.offset] = cell }
                for cell in incoming { cells[cell.offset] = cell }
                waiting[index] = .matrix(key, cells.values.sorted { $0.offset < $1.offset })
            } else { waiting[index] = edit }
        } else { waiting.append(edit) }
    }
    mutating func pop() -> SaffireEdit? {
        waiting.isEmpty ? nil : waiting.removeFirst()
    }
    mutating func clear() { waiting.removeAll() }
}

nonisolated enum SaffireRateBank: Equatable {
    case low, mid, high
    init?(rateIndex: UInt32) {
        switch rateIndex { case 1, 2: self = .low; case 3, 4: self = .mid; case 5, 6: self = .high; default: return nil }
    }
    init?(rateHz: Double) {
        switch rateHz { case 44100, 48000: self = .low; case 88200, 96000: self = .mid; case 176400, 192000: self = .high; default: return nil }
    }
    var currentConfigOffset: Int { self == .low ? 0 : (self == .mid ? 0x2000 : 0x4000) }
    var routingLoadCommand: UInt32 { self == .low ? 0x80010001 : (self == .mid ? 0x80020001 : 0x80040001) }
    var adatChannels: Int { self == .low ? 8 : 4 }
    var captureChannels: Int { self == .low ? 16 : 12 }
    // The last two ATX0 channels are loopback in each rate family (FFADO
    // saffire_pro24.cpp:112-114,169-171 and the device's stored stream tables).
    var loopbackDestinations: [UInt8] {
        [UInt8(0xb0 + captureChannels - 2), UInt8(0xb0 + captureChannels - 1)]
    }
    func allows(source: UInt8) -> Bool { self == .low || !(0x14...0x17).contains(source) }
}

// Presentation metadata is independent of device register offsets. The live
// Pro24 path leaves it absent; alternate backends supply their own model data.
struct SaffirePanelSource: Equatable {
    var id: UInt8
    var name: String
    var kind: String
    var index: Int
    var groupName: String {
        if id == 0xf0 { return "Off" }
        if kind == "ANALOGUE" { return "Analogue" }
        if name.hasPrefix("ADAT 1.") { return "ADAT 1" }
        if name.hasPrefix("ADAT 2.") { return "ADAT 2" }
        if name.hasPrefix("ADAT") { return "ADAT" }
        if name.contains("SPDIF") || name.contains("S/PDIF") { return "S/PDIF" }
        if kind == "DAW" { return "DAW" }
        if kind == "MIX" { return "Mixes" }
        return "DSP / Other"
    }
}
struct SaffirePanelSourceGroup {
    var name: String
    var sources: [SaffirePanelSource]
}
struct SaffirePanelRouteRow: Equatable {
    var name: String
    var destinations: [UInt8]
    var analog: Bool
}
// Individual hardware destinations shown by the original per-channel Mix Output menu.
struct SaffireMixOutputTarget: Identifiable, Equatable {
    let id: UInt8
    let name: String
    var monitorChannel: Int? = nil
    static func catalog(rows: [SaffirePanelRouteRow], present: Set<UInt8>) -> [Self] {
        var result: [Self] = [], analog = 0
        for row in rows {
            for (side, destination) in row.destinations.enumerated() {
                let name: String
                if row.analog {
                    analog += 1
                    name = analog <= 2 ? "Mon. \(analog)" : "Line \(analog)"
                } else if row.name == "S/PDIF" {
                    name = "SPDIF 1.\(side + 1)"
                } else if row.name == "Loopback" {
                    name = "Loop. \(side + 1)"
                } else {
                    let parts = row.name.components(separatedBy: " · ")
                    let channels = parts.last?.split(separator: "/") ?? []
                    name = parts.count == 2 && channels.indices.contains(side)
                        ? "\(parts[0]).\(channels[side])" : "\(row.name) \(side + 1)"
                }
                if present.contains(destination) { result.append(.init(id: destination, name: name, monitorChannel: row.analog && analog <= 2 ? analog - 1 : nil)) }
            }
        }
        return result
    }
}
struct SaffirePanelConfiguration: Equatable {
    var sources: [SaffirePanelSource]
    var routingRows: [SaffirePanelRouteRow]
    var validDestinations: Set<UInt8>
    var captureChannels: Int
    var playbackChannels: Int
    var summary: String
    var mixOutputTargets: [SaffireMixOutputTarget] = []
    var sourceGroups: [SaffirePanelSourceGroup] {
        ["Analogue", "ADAT 1", "ADAT 2", "ADAT", "S/PDIF", "DAW", "DSP / Other", "Mixes"].compactMap { name in
            let entries = sources.filter { $0.groupName == name }
            return entries.isEmpty ? nil : SaffirePanelSourceGroup(name: name, sources: entries)
        }
    }
    var inputSourceSummary: String {
        sourceGroups.filter { $0.name != "Mixes" }.map { "\($0.name): \($0.sources.count)" }.joined(separator: " · ")
    }
}
struct SaffireMixerSnapshot {
    let device: FWDeviceInfo
    let sections: DiceSectionTable
    let caps: DiceEapCaps
    let global: DiceGlobal
    var outputs: SaffireOutputState
    var inputs: Data
    var routes: Data
    var mixer: Data
    var panelConfiguration: SaffirePanelConfiguration? = nil
    var effectsHardware: SaffireEffectsHardware? = nil
    var pflInputs: [Int]? = nil
    var pflOriginalRoutes: [UInt8: UInt8] = [:]
    /// TCD3070: the router slot of each route, for the per-slot peaks.
    var dcpRouterSlots: [Int]? = nil
    var rateBank: SaffireRateBank? {
        SaffireRateBank(rateIndex: global.sourceLocked ? global.nominalRateIndex : global.clockRateIndex)
    }
    func validateReverbSends(_ cells:[SaffireGainChange]) throws {
        guard device.modelId==8 else {return}
        let returns:Set<UInt8> = rateBank == .mid ? [0x46,0x47]:[0x4e,0x4f]
        for cell in cells where cell.output>=8 && cell.value != 0 {
            guard cell.output<10,(0..<16).contains(cell.input),
                  !returns.contains(source(destination:SaffireConsole.inputDestination(cell.input)) ?? 0xf0) else {
                throw SaffireMixerError.unavailable("A reverb return cannot be sent back into the reverb.")
            }
        }
    }
    mutating func preview(_ edit: SaffireEdit, restoringSnapshot: Bool = false) throws {
        if case .pfl(let inputs) = edit { try previewPFL(inputs); return }
        if let change = try edit.applicationChange(output: outputs.raw, input: inputs, outputCount: outputs.channelCount) {
            if change.offset >= 0x58 {
                SaffireWire.replace(&inputs, at: change.offset - 0x58, mask: .max, value: change.value)
            } else {
                var raw = outputs.raw
                SaffireWire.replace(&raw, at: change.offset - 0x0c, mask: .max, value: change.value)
                outputs = try SaffireOutputState(raw, channelCount: outputs.channelCount)
            }
        } else if case .effects(let change) = edit {
            effectsHardware?.savedParameters = change.current
        } else if case .gain(let output, let input, let value) = edit,
                  (0..<16).contains(output), (0..<18).contains(input) {
            SaffireWire.replace(&mixer, at: 4 + (output * 18 + input) * 4, mask: 0xffff, value: UInt32(value))
        } else if case .matrix(_, let cells) = edit {
            try SaffireGainChange.validate(cells)
            try validateReverbSends(cells)
            for cell in cells {
                SaffireWire.replace(&mixer, at: cell.offset, mask: 0xffff, value: UInt32(cell.value))
            }
        } else if let changes = edit.routingChanges {
            if restoringSnapshot {
                guard canRoute,let bank=rateBank else {throw SaffireMixerError.unavailable("Snapshot routing requires a locked clock.")}
                let sources=Set(SaffireSnapshotSignals.table(model:device.modelId,bank:bank,source:true).values)
                let destinations=Set(SaffireSnapshotSignals.table(model:device.modelId,bank:bank,source:false).values)
                guard !changes.isEmpty,Set(changes.map(\.destination)).count==changes.count,
                      changes.allSatisfy({sources.contains($0.source) && destinations.contains($0.destination)}) else {
                    throw SaffireMixerError.unavailable("Snapshot route is unavailable on this model at this rate.")
                }
            } else if let configuration = panelConfiguration {
                let sources = Set(configuration.sources.map(\.id))
                guard !changes.isEmpty, Set(changes.map(\.destination)).count == changes.count,
                      changes.allSatisfy({ change in
                          configuration.validDestinations.contains(change.destination) && sources.contains(change.source) &&
                          !((0x20...0x31).contains(change.destination) && configuration.sources.contains(where: { $0.id == change.source && $0.kind == "MIX" }))
                      }) else {
                    throw SaffireMixerError.unavailable("Route is unavailable on this model at the selected sample rate.")
                }
            } else {
                guard let rateBank else {
                    throw SaffireMixerError.unavailable("Routing is unavailable at the current sample rate.")
                }
                try SaffireRouteChange.validate(changes, bank: rateBank)
            }
            for change in changes {
                if pflInputs != nil, pflOriginalRoutes[change.destination] != nil {
                    pflOriginalRoutes[change.destination] = change.source
                }
                let matches = (0..<routeCount).filter {
                    UInt8(truncatingIfNeeded: SaffireWire.word(routes, 4 + $0 * 4)) == change.destination
                }
                guard matches.count == 1, let index = matches.first else {
                    throw SaffireMixerError.unavailable("The selected destination does not have one unambiguous route.")
                }
                SaffireWire.replace(&routes, at: 4 + index * 4, mask: 0xff00, value: UInt32(change.source) << 8)
            }
        }
        if pflInputs != nil { try updatePFLRouting() }
    }
    var mixOutputTargets: [SaffireMixOutputTarget] {
        let present = Set(stride(from: 4, to: routes.count, by: 4).map { UInt8(truncatingIfNeeded: SaffireWire.word(routes, $0)) })
        if let configuration = panelConfiguration {
            let targets = configuration.mixOutputTargets.isEmpty
                ? SaffireMixOutputTarget.catalog(rows: configuration.routingRows, present: present)
                : configuration.mixOutputTargets
            return targets.filter { present.contains($0.id) }
        }
        let rows: [SaffirePanelRouteRow] = [
            .init(name: "Monitor 1 / 2", destinations: [0x40,0x41], analog: true),
            .init(name: "Line 3 / 4", destinations: [0x42,0x43], analog: true),
            .init(name: "Line 5 / 6", destinations: rateBank == .mid ? [0x48,0x49] : [0x44,0x45], analog: true),
            .init(name: "S/PDIF", destinations: [0x06,0x07], analog: false),
            .init(name: "Loopback", destinations: rateBank?.loopbackDestinations ?? [], analog: false)]
        return SaffireMixOutputTarget.catalog(rows: rows, present: present)
    }
    func mixOutputAssignment(destination: UInt8) -> UInt8? {
        pflOriginalRoutes[destination] ?? source(destination: SaffireDSPRouting.mixDestination(self, for: destination))
    }
    mutating func previewPFL(_ inputs: [Int]?) throws {
        if let inputs {
            guard canRoute, (1...2).contains(inputs.count), Set(inputs).count == inputs.count,
                  inputs.allSatisfy({ (0..<18).contains($0) && source(destination: SaffireConsole.inputDestination($0)) != nil }) else {
                throw SaffireMixerError.unavailable("PFL source is unavailable at the current sample rate.")
            }
            if pflInputs == nil {
                pflOriginalRoutes = Dictionary(uniqueKeysWithValues: mixOutputTargets.filter { $0.monitorChannel != nil }.compactMap { target in
                    source(destination: target.id).map { (target.id, $0) }
                })
            }
        }
        pflInputs = inputs
        try updatePFLRouting()
        if inputs == nil { pflOriginalRoutes = [:] }
    }
    mutating func updatePFLRouting() throws {
        for target in mixOutputTargets where target.monitorChannel != nil {
            guard let original = pflOriginalRoutes[target.id], let side = target.monitorChannel else { continue }
            var desired = original
            if let inputs = pflInputs, outputs.monitorMode(side) == .controlled {
                guard let source = source(destination: SaffireConsole.inputDestination(inputs[min(side, inputs.count - 1)])) else {
                    throw SaffireMixerError.unavailable("PFL input is no longer routed.")
                }
                desired = source
            }
            for index in 0..<routeCount where UInt8(truncatingIfNeeded: SaffireWire.word(routes,4+index*4)) == target.id {
                SaffireWire.replace(&routes,at:4+index*4,mask:0xff00,value:UInt32(desired)<<8)
            }
        }
    }
    func mixSource(output: Int) -> UInt8? {
        guard (0..<Int(caps.mixerOutputCount)).contains(output) else { return nil }
        if let configuration = panelConfiguration {
            return configuration.sources.first { $0.kind == "MIX" && $0.index == output }?.id
        }
        return UInt8(0x20 + output)
    }
    func mixOutputChange(output: Int, destination: UInt8, enabled: Bool) throws -> SaffireRouteChange? {
        guard canRoute, let source = mixSource(output: output),
              mixOutputTargets.contains(where: { $0.id == destination }) else {
            throw SaffireMixerError.unavailable("This mix output destination is unavailable at the current sample rate.")
        }
        let current = mixOutputAssignment(destination: destination)
        // Clearing a checkmark must never remove a route owned by another mix.
        guard enabled ? current != source : current == source else { return nil }
        return .init(destination: SaffireDSPRouting.mixDestination(self, for: destination), source: enabled ? source : 0xf0)
    }
    // Router-only EAP updates do not require disabling GLOBAL_ENABLE.
    // FFADO dice_eap.cpp:1011 and ALSA tcat/tcd22xx_spec.rs:258.
    var canRoute: Bool {
        caps.routerExposed && !caps.routerReadOnly && global.sourceLocked &&
            (panelConfiguration != nil || rateBank != nil)
    }
    var routeCount: Int { Int(SaffireWire.word(routes, 0)) }
    func source(destination: UInt8) -> UInt8? {
        for index in 0..<routeCount {
            let word = SaffireWire.word(routes, 4 + index * 4)
            if UInt8(truncatingIfNeeded: word) == destination { return UInt8(truncatingIfNeeded: word >> 8) }
        }
        return nil
    }
    func gain(output: Int, input: Int) -> UInt16 {
        UInt16(truncatingIfNeeded: SaffireWire.word(mixer, 4 + (output * 18 + input) * 4))
    }
}
enum SaffireLabels {
    // Generated from Devices/Saffire/pro24.json.
    static let outputs = ["Monitor 1", "Monitor 2", "Line 3 / Headphones L", "Line 4 / Headphones R", "Line 5", "Line 6"]
    static let sources: [(UInt8, String)] = [
        (0xf0, "Off"),
        (0xb0, "DAW 1"),
        (0xb1, "DAW 2"),
        (0xb2, "DAW 3"),
        (0xb3, "DAW 4"),
        (0xb4, "DAW 5"),
        (0xb5, "DAW 6"),
        (0xb6, "DAW 7"),
        (0xb7, "DAW 8"),
        (0x42, "Analogue input 1"),
        (0x43, "Analogue input 2"),
        (0x40, "Analogue input 3"),
        (0x41, "Analogue input 4"),
        (0x06, "S/PDIF L"),
        (0x07, "S/PDIF R"),
        (0x10, "ADAT 1"),
        (0x11, "ADAT 2"),
        (0x12, "ADAT 3"),
        (0x13, "ADAT 4"),
        (0x14, "ADAT 5"),
        (0x15, "ADAT 6"),
        (0x16, "ADAT 7"),
        (0x17, "ADAT 8"),
        (0x20, "Mix 1"),
        (0x21, "Mix 2"),
        (0x22, "Mix 3"),
        (0x23, "Mix 4"),
        (0x24, "Mix 5"),
        (0x25, "Mix 6"),
        (0x26, "Mix 7"),
        (0x27, "Mix 8"),
        (0x28, "Mix 9"),
        (0x29, "Mix 10"),
        (0x2a, "Mix 11"),
        (0x2b, "Mix 12"),
        (0x2c, "Mix 13"),
        (0x2d, "Mix 14"),
        (0x2e, "Mix 15"),
        (0x2f, "Mix 16"),
    ]
    static func source(_ id: UInt8?) -> String {
        guard let id else { return "Unassigned" }
        return sources.first(where: { $0.0 == id })?.1 ?? String(format: "Source 0x%02X", id)
    }
}

// Console presentation is host-side state. The original profile has separate
// chanms/busms link masks; there is no invented "stereo" device register.
struct SaffireConsoleLayout: Codable, Equatable {
    // Optional for backwards-compatible saved layouts; live EAP caps may expose fewer mixes.
    var mixCountLimit: Int?
    var stereoInputs: Set<Int> = [2, 12, 16] // Line 3/4, S/PDIF, DAW 1/2
    var stereoMixes: Set<Int> = [0]
    var channelNames: [Int: String] = [:]
    var mixNames: [Int: String] = [:]
    static func groups(count: Int, linked: Set<Int>) -> [[Int]] {
        var result: [[Int]] = []
        var index = 0
        while index < count {
            if index.isMultiple(of: 2), linked.contains(index), index + 1 < count {
                result.append([index, index + 1]); index += 2
            } else { result.append([index]); index += 1 }
        }
        return result
    }
    var inputs: [[Int]] { Self.groups(count: 18, linked: stereoInputs) }
    var mixes: [[Int]] { Self.groups(count: min(16, max(1, mixCountLimit ?? 16)), linked: stereoMixes) }
    func mix(_ output: Int) -> [Int] { mixes.first(where: { $0.contains(output) }) ?? [output] }
    func mixName(_ output: Int) -> String { mixNames[output] ?? "Mix \(output + 1)" }
    mutating func toggleInput(_ input: Int) { Self.toggle(input, in: &stereoInputs) }
    mutating func toggleMix(_ mix: Int) { Self.toggle(mix, in: &stereoMixes) }
    private static func toggle(_ index: Int, in set: inout Set<Int>) {
        let pair = index / 2 * 2
        if set.contains(pair) { set.remove(pair) } else { set.insert(pair) }
    }
    static func load(guid: UInt64, defaults: UserDefaults = .standard) -> Self {
        guard let data = defaults.data(forKey: key(guid)),
              let layout = try? JSONDecoder().decode(Self.self, from: data),
              layout.stereoInputs.allSatisfy({ (0..<18).contains($0) && $0.isMultiple(of: 2) }),
              layout.stereoMixes.allSatisfy({ (0..<16).contains($0) && $0.isMultiple(of: 2) }) else { return Self() }
        return layout
    }
    func save(guid: UInt64, defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(self) { defaults.set(data, forKey: Self.key(guid)) }
    }
    private static func key(_ guid: UInt64) -> String { "saffire.console.layout.v1.\(guid)" }
}

nonisolated struct SaffireGainChange: Equatable, Sendable {
    var output: Int
    var input: Int
    var value: UInt16
    var offset: Int { 4 + (output * 18 + input) * 4 }
    // Nearby L/R cells share one transaction; distant unrelated rows stay
    // untouched. Every window is aligned and below the existing 512-byte cap.
    static func windows(_ cells: [Self]) throws -> [Range<Int>] {
        try validate(cells)
        var result: [Range<Int>] = []
        for offset in cells.map(\.offset).sorted() {
            if let last = result.last, offset - last.upperBound <= 68,
               offset + 4 - last.lowerBound <= 512 {
                result[result.count - 1] = last.lowerBound..<(offset + 4)
            } else { result.append(offset..<(offset + 4)) }
        }
        return result
    }
    static func validate(_ cells: [Self]) throws {
        guard !cells.isEmpty, cells.count <= 288,
              cells.allSatisfy({ (0..<16).contains($0.output) && (0..<18).contains($0.input) }),
              Set(cells.map(\.offset)).count == cells.count else {
            throw SaffireMixerError.unavailable("Invalid or duplicate mixer cells.")
        }
    }
}
struct SaffireRouteChange: Equatable {
    var destination: UInt8
    var source: UInt8
    private static let fixedDestinations: Set<UInt8> = {
        var values: Set<UInt8> = [0x06, 0x07, 0x30, 0x31]
        for channel in 0..<6 { values.insert(UInt8(0x40 + channel)) }
        for input in 0..<16 { values.insert(UInt8(0x20 + input)) }
        return values
    }()
    private static func isMixerInput(_ destination: UInt8) -> Bool {
        (0x20...0x31).contains(destination)
    }
    static func validate(_ changes: [Self], bank: SaffireRateBank = .low) throws {
        let allowedDestinations = fixedDestinations.union(bank.loopbackDestinations)
        guard !changes.isEmpty, Set(changes.map(\.destination)).count == changes.count,
              changes.allSatisfy({ change in allowedDestinations.contains(change.destination) &&
                  bank.allows(source: change.source) &&
                  SaffireLabels.sources.contains(where: { $0.0 == change.source }) &&
                  !(Self.isMixerInput(change.destination) && (0x20...0x2f).contains(change.source)) }) else {
            throw SaffireMixerError.unavailable("Invalid or duplicate routing destinations.")
        }
    }
}

// Pro 24 DSP mode routing from Pro24DSPRouter::setInSituRouting (0x100040328)
// and setFxRouting (0x10004087e). VRM processes the source of Line 3/4, the
// headphone 1 mix: that source moves to DSP inputs 0/1 and the DSP returns
// feed Line 3/4. Other users of the returns, including mixer inputs, are
// moved to the dry analogue inputs so the processed mix cannot feed back.
// ARM 0/1 carry the coefficient upload to DSP inputs 2/3 while VRM runs.
// Returning to FX reverses the headphone path; mixer inputs are not restored.
// LinkHeadphoneOps (0x100040698) optionally feeds Line 5/6 (headphone 2) from
// the returns too; unlinking, also done before FX, gives it the unprocessed mix.
enum SaffireDSPRouting {
    struct Signals {
        let returns: [UInt8], dspInputs: [UInt8], dataInputs: [UInt8], headphone: [UInt8], headphone2: [UInt8]
        let capture: [UInt8], analogue: [UInt8], arm: [UInt8], reverbSends: [UInt8], off: UInt8
        init(bank: SaffireRateBank) throws {
            let sources = SaffireSnapshotSignals.table(model: 8, bank: bank, source: true)
            let destinations = SaffireSnapshotSignals.table(model: 8, bank: bank, source: false)
            func ids(_ table: [Int: UInt8], _ type: Int, _ indices: [Int]) throws -> [UInt8] {
                try indices.map { index in
                    guard let id = table[type * 256 + index] else {
                        throw SaffireDSPError.invalid("The DSP routing is unavailable at this sample rate.")
                    }
                    return id
                }
            }
            returns = try ids(sources, 7, [0, 1]); dspInputs = try ids(destinations, 7, [0, 1])
            dataInputs = try ids(destinations, 7, [2, 3]); headphone = try ids(destinations, 0, [2, 3])
            headphone2 = try ids(destinations, 0, [4, 5])
            capture = try ids(destinations, 3, [0, 1]); analogue = try ids(sources, 0, [0, 1])
            arm = try ids(sources, 8, [0, 1]); reverbSends = try ids(sources, 5, [8, 9])
            off = try ids(sources, 6, [0])[0]
        }
    }
    // The output mute is applied by the DSP program, so it cannot hold the
    // outputs while that program reboots: a VRM switch still put noise on
    // every output with all of them muted (M4, 2026-11-07). The router keeps
    // running through the reboot, so `plan` is applied with the analogue and
    // S/PDIF outputs fed from Off; `reconnect` gives them the sources `plan`
    // leaves them on.
    static func disconnectingOutputs(_ state: SaffireMixerSnapshot, bank: SaffireRateBank,
                                     plan: [SaffireRouteChange]) -> (silenced: [SaffireRouteChange], reconnect: [SaffireRouteChange]) {
        let off: UInt8 = 0xf0
        let physical = Set(SaffireSnapshotSignals.table(model: state.device.modelId, bank: bank, source: false)
            .filter { $0.key / 256 == 0 || $0.key / 256 == 2 }.values)
        let outputs: [UInt8] = Array(0x40...0x45) + [0x06, 0x07]
        var silenced = plan, reconnect: [SaffireRouteChange] = []
        for destination in outputs where physical.contains(destination) {
            let planned = plan.first { $0.destination == destination }?.source
            guard let source = planned ?? state.source(destination: destination), source != off else { continue }
            reconnect.append(.init(destination: destination, source: source))
            if let index = silenced.firstIndex(where: { $0.destination == destination }) { silenced[index].source = off }
            else { silenced.append(.init(destination: destination, source: off)) }
        }
        return (silenced, reconnect)
    }
    static func changes(_ state: SaffireMixerSnapshot, bank: SaffireRateBank, from: String, to: String) throws -> [SaffireRouteChange] {
        guard state.device.modelId == 8, from == "VRM" || to == "VRM" else { return [] }
        let s = try Signals(bank: bank), vrm = to == "VRM"
        var plan: [SaffireRouteChange] = []
        func set(_ destination: UInt8, _ source: UInt8) {
            if let index = plan.firstIndex(where: { $0.destination == destination }) { plan[index].source = source }
            else { plan.append(.init(destination: destination, source: source)) }
        }
        func current(_ destination: UInt8) -> UInt8? {
            plan.first(where: { $0.destination == destination })?.source ?? state.source(destination: destination)
        }
        func route(_ destination: UInt8) throws -> UInt8 {
            guard let source = state.source(destination: destination) else {
                throw SaffireDSPError.invalid("The VRM headphone routing is unavailable on this device.")
            }
            return source
        }
        if from != to {
            if vrm {
                let mixerInputs = (0..<18).map(SaffireConsole.inputDestination)
                for channel in 0..<2 {
                    let mix = try route(s.headphone[channel]), fx = try route(s.dspInputs[channel])
                    // An already processed headphone path must not feed itself.
                    guard !s.returns.contains(mix) else { continue }
                    set(s.dspInputs[channel], mix); set(s.headphone[channel], s.returns[channel])
                    let dry = fx == s.off || s.returns.contains(fx) ? s.analogue[channel] : fx
                    for index in 0..<state.routeCount {
                        let word = SaffireWire.word(state.routes, 4 + index * 4)
                        let destination = UInt8(truncatingIfNeeded: word), source = UInt8(truncatingIfNeeded: word >> 8)
                        guard source == s.returns[channel], destination != s.off, destination != s.headphone[channel],
                              !(s.dspInputs + s.dataInputs).contains(destination) else { continue }
                        if mixerInputs.contains(destination) {
                            // FFMixerGlobals keeps one mixer channel per input signal.
                            let used = mixerInputs.contains { $0 != destination && current($0) == s.analogue[channel] }
                            set(destination, used ? s.off : s.analogue[channel])
                        } else {
                            set(destination, destination == s.capture[channel] ? dry : s.analogue[channel])
                        }
                    }
                }
            } else {
                for channel in 0..<2 {
                    let processed = try route(s.dspInputs[channel]), dry = try route(s.capture[channel])
                    if processed != s.off, !s.returns.contains(processed), !s.analogue.contains(processed) {
                        for output in [s.headphone[channel], s.headphone2[channel]]
                        where state.source(destination: output) == s.returns[channel] { set(output, processed) }
                    }
                    set(s.dspInputs[channel], dry == s.off || s.returns.contains(dry) ? s.analogue[channel] : dry)
                    set(s.capture[channel], s.returns[channel])
                }
            }
        }
        for channel in 0..<2 { set(s.dataInputs[channel], vrm ? s.arm[channel] : s.reverbSends[channel]) }
        return plan.filter { state.source(destination: $0.destination) != $0.source }
    }
    private static func vrmSignals(_ state: SaffireMixerSnapshot) -> Signals? {
        guard state.device.modelId == 8, state.effectsHardware?.mode == "VRM", let bank = state.rateBank,
              let s = try? Signals(bank: bank),
              (0..<2).allSatisfy({ state.source(destination: s.headphone[$0]) == s.returns[$0] }) else { return nil }
        return s
    }
    // nil unless VRM processes headphone 1; otherwise whether headphone 2 is linked.
    static func headphoneLink(_ state: SaffireMixerSnapshot) -> Bool? {
        guard let s = vrmSignals(state) else { return nil }
        return (0..<2).allSatisfy { state.source(destination: s.headphone2[$0]) == s.returns[$0] }
    }
    static func linkChanges(_ state: SaffireMixerSnapshot, linked: Bool) throws -> [SaffireRouteChange] {
        guard let s = vrmSignals(state) else {
            throw SaffireDSPError.invalid("Headphone 2 can only be linked while VRM processes headphone 1.")
        }
        return try (0..<2).compactMap { channel in
            guard let mix = state.source(destination: s.dspInputs[channel]), !s.returns.contains(mix) else {
                throw SaffireDSPError.invalid("The VRM headphone mix is unavailable.")
            }
            let source = linked ? s.returns[channel] : mix
            return state.source(destination: s.headphone2[channel]) == source ? nil
                : .init(destination: s.headphone2[channel], source: source)
        }
    }
    // While VRM runs, the processed headphone mix assignment lives on the DSP input.
    static func mixDestination(_ state: SaffireMixerSnapshot, for destination: UInt8) -> UInt8 {
        guard let s = vrmSignals(state),
              let channel = s.headphone.firstIndex(of: destination) ?? s.headphone2.firstIndex(of: destination),
              state.source(destination: destination) == s.returns[channel] else { return destination }
        return s.dspInputs[channel]
    }
}

enum SaffireConsole {
    static let unity: Double = 16384
    static func inputDestination(_ input: Int) -> UInt8 { UInt8(input < 16 ? 0x20 + input : 0x30 + input - 16) }
    static func coefficient(_ linear: Double) -> UInt16 {
        guard linear.isFinite else { return 0 }
        return UInt16(min(65535, max(0, (linear * unity).rounded())))
    }
    static func db(_ linear: Double) -> Double { linear > 0 ? max(-60, 20 * log10(linear)) : -60 }
    static func linear(_ db: Double) -> Double { db <= -60 ? 0 : pow(10, min(12, db) / 20) }
    /// A level typed into a fader's readout ("-6", "+3.5 dB", "-6,5", "-inf"),
    /// held to `range`; nil when it is not a level.
    static func typedLevel(_ text: String, range: ClosedRange<Double>) -> Double? {
        var typed = text.lowercased().replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "−", with: "-").replacingOccurrences(of: ",", with: ".")
        if typed.hasSuffix("db") { typed.removeLast(2) }
        if ["-∞", "∞", "-inf", "inf", "off"].contains(typed) { return range.lowerBound }
        guard let db = Double(typed), db.isFinite else { return nil }
        return min(range.upperBound, max(range.lowerBound, db))
    }
    static func shortSource(_ id: UInt8?) -> String {
        guard let id else { return "Unassigned" }
        switch id {
        case 0xf0: return "Off"
        case 0x42: return "Input 1"
        case 0x43: return "Input 2"
        case 0x40: return "Line 3"
        case 0x41: return "Line 4"
        case 0xb0...0xb7: return "DAW \(Int(id) - 0xb0 + 1)"
        default: return SaffireLabels.source(id)
        }
    }
    static func inputName(_ inputs: [Int], state: SaffireMixerSnapshot) -> String {
        if let configuration = state.panelConfiguration {
            return inputs.map { input in
                let source = state.source(destination: inputDestination(input))
                return configuration.sources.first(where: { $0.id == source })?.name ?? "Unassigned"
            }.joined(separator: " / ")
        }
        let first = state.source(destination: inputDestination(inputs[0]))
        guard inputs.count == 2 else { return shortSource(first) }
        let second = state.source(destination: inputDestination(inputs[1]))
        switch (first, second) {
        case (0x40?, 0x41?): return "Line 3 / 4"
        case (0x42?, 0x43?): return "Analogue 1 / 2"
        case (0x06?, 0x07?): return "S/PDIF"
        case (0xb0?, 0xb1?): return "DAW 1 / 2"
        default: return shortSource(first) + " / " + shortSource(second)
        }
    }
    // Center pan keeps the existing 0 dB coefficient in both output rows,
    // matching the original captured centered mono channels. Stereo uses a
    // diagonal L->L/R->R matrix; balance attenuates the opposite side.
    static func cells(outputs: [Int], inputs: [Int], level: Double, pan: Double) -> [SaffireGainChange] {
        let p = max(-1, min(1, pan))
        let amplitude = linear(level)
        let left = amplitude * (p > 0 ? 1 - p : 1)
        let right = amplitude * (p < 0 ? 1 + p : 1)
        if outputs.count == 1 {
            return inputs.map { .init(output: outputs[0], input: $0, value: coefficient(amplitude)) }
        }
        if inputs.count == 1 {
            return [.init(output: outputs[0], input: inputs[0], value: coefficient(left)),
                    .init(output: outputs[1], input: inputs[0], value: coefficient(right))]
        }
        return [.init(output: outputs[0], input: inputs[0], value: coefficient(left)),
                .init(output: outputs[0], input: inputs[1], value: 0),
                .init(output: outputs[1], input: inputs[0], value: 0),
                .init(output: outputs[1], input: inputs[1], value: coefficient(right))]
    }
    static func strip(outputs: [Int], inputs: [Int], mixer: Data) -> (db: Double, pan: Double) {
        func gain(_ o: Int, _ i: Int) -> Double {
            Double(SaffireWire.word(mixer, 4 + (o * 18 + i) * 4) & 0xffff) / unity
        }
        let left = gain(outputs[0], inputs[0])
        let right = outputs.count == 2 ? gain(outputs[1], inputs.last!) :
                    (inputs.count == 2 ? gain(outputs[0], inputs[1]) : left)
        let maximum = max(left, right)
        return (db(maximum), maximum > 0 ? (right - left) / maximum : 0)
    }
}

struct SaffireMeterLevels: Equatable {
    var inputs: [Int: Double] = [:]
    var mixes: [Int: Double] = [:]
    // Immediate attack; time-based 48 dB/s release, independent of read jitter.
    // Only endpoints present in the fresh sample survive a routing change.
    func following(_ sample: Self, elapsed: TimeInterval) -> Self {
        let duration = elapsed.isFinite ? max(0, elapsed) : 0
        let decay = pow(10, -48 * duration / 20)
        func follow(_ targets: [Int: Double], previous: [Int: Double]) -> [Int: Double] {
            targets.mapValues { $0.isFinite ? max(0, min(1, $0)) : 0 }
                .reduce(into: [:]) { result, entry in
                    let prior = previous[entry.key] ?? 0
                    let released = prior.isFinite ? max(0, min(1, prior)) * decay : 0
                    let level = max(entry.value, released)
                    result[entry.key] = level < 0.001 ? 0 : level
                }
        }
        return Self(inputs: follow(sample.inputs, previous: inputs),
                    mixes: follow(sample.mixes, previous: mixes))
    }
    static func decode(peaks: Data, routes: Data) -> Self {
        var result = Self()
        let count = min(Int(SaffireWire.word(routes, 0)), max(0, (routes.count - 4) / 4), peaks.count / 4)
        for index in 0..<count {
            let route = SaffireWire.word(routes, 4 + index * 4)
            let destination = UInt8(truncatingIfNeeded: route)
            let source = UInt8(truncatingIfNeeded: route >> 8)
            let raw = SaffireWire.word(peaks, index * 4)
            // Same packed EAP entry as DiceRouterEntry.decode: endpoints in
            // bits 0...15, 12-bit peak in bits 16...27. Reject stale routes.
            guard raw & 0xffff == route & 0xffff else { continue }
            let level = Double((raw >> 16) & 0x0fff) / 4095
            for input in 0..<18 where SaffireConsole.inputDestination(input) == destination {
                result.inputs[input] = level
            }
            if (0x20...0x2f).contains(source) {
                let output = Int(source - 0x20)
                result.mixes[output] = max(result.mixes[output] ?? 0, level)
            }
        }
        return result
    }
}

// Original MixControl RoutingHeader::SetRoutingPreset and the seven
// Descriptor::getMonitorPresets tables. Channels below are zero based.
enum SaffireRoutingPreset: String, CaseIterable, Identifiable {
    case clear = "Clear", dawTracking = "DAW Tracking"
    case zeroLatencyTracking = "Zero Latency Tracking", mixing = "Mixing", loopback = "Loopback"
    var id: String { rawValue }
    func changes(for state: SaffireMixerSnapshot) -> [SaffireRouteChange] {
        let rows = state.panelConfiguration?.routingRows ?? [
            .init(name: "Analogue", destinations: Array(0x40...0x45), analog: true),
            .init(name: "S/PDIF", destinations: [0x06, 0x07], analog: false),
            .init(name: "Loopback", destinations: state.rateBank?.loopbackDestinations ?? [], analog: false)
        ]
        // Every original preset clears physical outputs and loopback first;
        // capture and mixer-input routes must remain untouched.
        var routes = Dictionary(rows.flatMap(\.destinations).map { ($0, UInt8(0xf0)) }, uniquingKeysWith: { a, _ in a })
        func source(_ kind: String, _ index: Int) -> UInt8? {
            if let configuration = state.panelConfiguration {
                return configuration.sources.first { $0.kind == kind && $0.index == index }?.id
            }
            if kind == "DAW", (0..<8).contains(index) { return UInt8(0xb0 + index) }
            if kind == "MIX", (0..<Int(state.caps.mixerOutputCount)).contains(index) { return UInt8(0x20 + index) }
            return nil
        }
        if self == .loopback {
            for row in rows where row.name == "Loopback" {
                for (side, destination) in row.destinations.enumerated() { routes[destination] = source("DAW", side) ?? 0xf0 }
            }
        } else if self != .clear {
            for (channel, destination) in rows.filter(\.analog).flatMap(\.destinations).enumerated() {
                let kind = self == .zeroLatencyTracking ? "MIX" : "DAW"
                routes[destination] = source(kind, self == .mixing ? channel : channel % 2) ?? 0xf0
            }
        }
        return routes.keys.sorted().map { .init(destination: $0, source: routes[$0]!) }
    }
}
struct SaffireMonitorPreset: Identifiable, Equatable {
    let name: String
    let channels: [Int]
    var id: String { name }
    static func presets(model: UInt32) -> [Self] {
        var result: [Self] = [.init(name: "Off", channels: []), .init(name: "Mono", channels: [2]),
                              .init(name: "Stereo", channels: [0, 1])]
        switch model {
        case 9:
            result += [.init(name: "Quad", channels: [0, 1, 2, 3]),
                       .init(name: "2.1 Surround", channels: [0, 1, 3]),
                       .init(name: "Mid+Phones 1", channels: [2, 3])]
        case 7, 8, 18:
            result += [.init(name: "Quad", channels: [0, 1, 4, 5]),
                       .init(name: "2.1 Surround", channels: [0, 1, 3]),
                       .init(name: "5.1 Surround", channels: Array(0..<6)),
                       .init(name: "Mid+Phones 1", channels: [2, 3]),
                       .init(name: model == 8 ? "Mini+Phones 2" : "Mini", channels: [4, 5])]
        case 5, 6, 222:
            result += [.init(name: "Quad", channels: [0, 1, 6, 7]),
                       .init(name: "2.1 Surround", channels: [0, 1, 3]),
                       .init(name: "5.1 Surround", channels: [0, 1, 2, 3, 6, 7]),
                       .init(name: "7.1 Surround", channels: Array(0..<8)),
                       .init(name: "Mid+Phones 1", channels: [6, 7]),
                       .init(name: "Mini+Phones 2", channels: [8, 9])]
        default: return []
        }
        return result
    }
}
// Original Monitor::valueChanged and CMonitorButton::onMouseDown distinguish
// blue (monitor control), red (muted), and Shift-click silver (full level).
enum SaffireMonitorOutputMode: String { case controlled, muted, independent }
extension SaffireOutputState {
    func monitorMode(_ channel: Int) -> SaffireMonitorOutputMode {
        if assigned(channel, dim: false) { return .controlled }
        return muted(channel) ? .muted : .independent
    }
    var monitorChannels: [Int] { (0..<channelCount).filter { assigned($0, dim: false) } }
    func monitorMuted(side: Int) -> Bool {
        let channels = monitorChannels.filter { $0 % 2 == side }
        return !channels.isEmpty && channels.allSatisfy { muted($0) }
    }
}

// Speaker roles follow the original Focusrite monitoring diagrams; channel
// numbers come from the model-specific MixControl preset table above.
struct SaffireMonitorConnection: Identifiable {
    enum Position: String {
        case left, right, centre, sub, rearLeft, rearRight, sideLeft, sideRight
        var short: String {
            switch self {
            case .left: return "L"
            case .right: return "R"
            case .centre: return "C"
            case .sub: return "LFE"
            case .rearLeft: return "RL"
            case .rearRight: return "RR"
            case .sideLeft: return "SL"
            case .sideRight: return "SR"
            }
        }
        var title: String {
            switch self {
            case .left: return "Left"
            case .right: return "Right"
            case .centre: return "Centre / mono"
            case .sub: return "Subwoofer / LFE"
            case .rearLeft: return "Rear left"
            case .rearRight: return "Rear right"
            case .sideLeft: return "Side left"
            case .sideRight: return "Side right"
            }
        }
    }
    let channel: Int
    let position: Position
    let speaker: String
    var id: Int { channel }
}
extension SaffireMonitorPreset {
    var connections: [SaffireMonitorConnection] {
        let roles: [SaffireMonitorConnection.Position]
        switch name {
        case "Mono": roles = [.centre]
        case "Stereo": roles = [.left, .right]
        case "Quad": roles = [.left, .right, .rearLeft, .rearRight]
        case "2.1 Surround": roles = [.left, .right, .sub]
        case "5.1 Surround": roles = [.left, .right, .centre, .sub, .rearLeft, .rearRight]
        case "7.1 Surround": roles = [.left, .right, .centre, .sub, .sideLeft, .sideRight, .rearLeft, .rearRight]
        case "Mid+Phones 1", "Mini", "Mini+Phones 2": roles = [.left, .right]
        default: roles = []
        }
        let prefix = name.hasPrefix("Mid") ? "Mid " : (name.hasPrefix("Mini") ? "Mini " : "")
        return zip(channels, roles).map { channel, role in
            .init(channel: channel, position: role, speaker: prefix.isEmpty ? role.title : prefix + role.title.lowercased())
        }
    }
    var headphoneNumber: Int? {
        name.contains("Phones 1") ? 1 : (name.contains("Phones 2") ? 2 : nil)
    }
    /// The headphone output that plays analogue output `channel` (0-based), as
    /// the model's "+Phones" monitor presets pair them.
    static func headphone(model: UInt32, channel: Int) -> Int? {
        presets(model: model).first { $0.headphoneNumber != nil && $0.channels.contains(channel) }?.headphoneNumber
    }
    var connectionNote: String {
        switch name {
        case "Off": return "Off mutes all analogue outputs. No speakers are selected for monitor control."
        case "Mono": return "Route a mono signal to Output 3. This preset does not sum the left and right channels."
        case "2.1 Surround": return "Send a subwoofer feed to Output 4. This preset does not add a crossover or bass management."
        default: return "Send the matching left, right or surround signals to these outputs in Routing or your DAW."
        }
    }
}
