// Original PflManager::setPflState 0x10003aa42 temporarily replaces only the
// enabled monitor outputs 1/2, remembering their previous sources. No mixer
// coefficients or DSP notices change. Worker state belongs to the mixer queue.
import Foundation

final class SaffirePFLSession: @unchecked Sendable {
    private struct Journal: Codable {
        var guid: UInt64
        var rate: UInt32
        var baseline: [UInt8: UInt8]
        var owned: [UInt8: [UInt8]]
    }
    private let lock=NSLock()
    private var closed=false
    private var inputs: [Int]?
    private var original: [UInt8: UInt8]=[:]
    private var guid: UInt64?
    private var rate: UInt32?
    private var generation: UInt32?
    private let defaults: UserDefaults
    init(defaults: UserDefaults = .standard) { self.defaults=defaults }
    func close() { lock.lock();closed=true;lock.unlock() }
    private var isClosed: Bool { lock.lock();defer{lock.unlock()};return closed }
    private static func rate(_ state:SaffireMixerSnapshot)->UInt32 {
        state.global.sourceLocked ? state.global.nominalRateIndex:state.global.clockRateIndex
    }
    private static func key(_ guid:UInt64,_ rate:UInt32)->String { "Saffire.PFL.Restore.\(guid).\(rate)" }
    static func recover(_ connector:ASFWDriverConnector,_ state:SaffireMixerSnapshot,defaults:UserDefaults = .standard) throws -> SaffireMixerSnapshot {
        let key=key(state.device.guid,rate(state))
        guard let data=defaults.data(forKey:key) else { return state }
        let journal=try JSONDecoder().decode(Journal.self,from:data)
        let targets=Set(state.mixOutputTargets.filter{$0.monitorChannel != nil}.map(\.id))
        let sources=Set(state.panelConfiguration?.sources.map(\.id) ?? SaffireLabels.sources.map(\.0))
        guard journal.guid==state.device.guid,journal.rate==rate(state),
              Set(journal.baseline.keys).isSubset(of:targets),
              journal.baseline.values.allSatisfy({sources.contains($0)}) else {
            throw SaffireMixerError.unavailable("Saved PFL restoration does not match this device configuration.")
        }
        guard state.canRoute else { return state } // Retry when clock lock returns.
        let changes=journal.baseline.compactMap { destination,source -> SaffireRouteChange? in
            guard let current=state.source(destination:destination),
                  journal.owned[destination]?.contains(current)==true,current != source else { return nil }
            return .init(destination:destination,source:source)
        }.sorted{$0.destination<$1.destination}
        let result=changes.isEmpty ? state:try connector.changeSaffireMixer(.routes(changes),guid:state.device.guid,cached:state)
        defaults.removeObject(forKey:key)
        return result
    }
    func restore(_ connector:ASFWDriverConnector,guid:UInt64) throws -> SaffireMixerSnapshot {
        let state=try Self.recover(connector,connector.readSaffireMixer(guid:guid),defaults:defaults)
        inputs=nil;original=[:];self.guid=nil;rate=nil;generation=nil
        return state
    }
    func decorate(_ state:SaffireMixerSnapshot)->SaffireMixerSnapshot {
        var result=state
        if !isClosed,guid==state.device.guid,rate==Self.rate(state),generation==state.device.generation {
            result.pflInputs=inputs;result.pflOriginalRoutes=original
        }
        return result
    }
    func refresh(_ connector:ASFWDriverConnector,_ state:SaffireMixerSnapshot) throws -> SaffireMixerSnapshot {
        if isClosed { return try restore(connector,guid:state.device.guid) }
        if inputs != nil,rate==Self.rate(state),guid==state.device.guid,generation==state.device.generation {
            return decorate(state)
        }
        inputs=nil;original=[:];guid=nil;rate=nil;generation=nil
        return try Self.recover(connector,state,defaults:defaults)
    }
    func apply(_ edit:SaffireEdit,connector:ASFWDriverConnector,snapshot:SaffireMixerSnapshot) throws -> SaffireMixerSnapshot {
        if isClosed {
            let restored=try restore(connector,guid:snapshot.device.guid)
            if case .pfl = edit { return restored }
            return try connector.changeSaffireMixer(edit,guid:restored.device.guid,cached:restored)
        }
        let isPFL:Bool
        if case .pfl = edit { isPFL=true } else { isPFL=false }
        if inputs == nil && !isPFL {
            return try connector.changeSaffireMixer(edit,guid:snapshot.device.guid,cached:snapshot)
        }
        // DSP edits do not alter PFL routes. Keep the audition decoration and
        // let the DSP transaction perform its own targeted status/readback checks.
        if case .effects = edit {
            return decorate(try connector.changeSaffireMixer(edit,guid:snapshot.device.guid,cached:snapshot))
        }
        var before=try connector.readSaffireMixer(guid:snapshot.device.guid,routingContext:snapshot)
        guard before.device.generation==snapshot.device.generation,before.rateBank==snapshot.rateBank else {throw SaffireMixerError.unavailable("Device or sample rate changed before PFL routing.")}
        before=try refresh(connector,before)
        var working=decorate(before)
        if isPFL || edit.isRoute {
            try working.preview(edit)
        } else {
            before=try connector.changeSaffireMixer(edit,guid:before.device.guid,cached:before)
            working=decorate(before)
            if working.pflInputs != nil { try working.updatePFLRouting() }
        }
        let rate=Self.rate(before),key=Self.key(before.device.guid,rate)
        var journal=(defaults.data(forKey:key)).flatMap {try? JSONDecoder().decode(Journal.self,from:$0)}
            ?? Journal(guid:before.device.guid,rate:rate,baseline:[:],owned:[:])
        if working.pflInputs != nil {
            journal.baseline=working.pflOriginalRoutes
            for (destination,original) in journal.baseline {
                if let desired=working.source(destination:destination),desired != original {
                    var values=journal.owned[destination] ?? []
                    if !values.contains(desired) {values.append(desired)}
                    journal.owned[destination]=values
                }
            }
            // Persist before committing, so interruption can restore either
            // the previous or newly staged temporary source.
            defaults.set(try JSONEncoder().encode(journal),forKey:key)
        }
        var changes=[SaffireRouteChange]()
        for index in 0..<working.routeCount {
            let word=SaffireWire.word(working.routes,4+index*4)
            let destination=UInt8(truncatingIfNeeded:word),source=UInt8(truncatingIfNeeded:word>>8)
            // Compare the same table row. Repeated unused destinations must
            // not turn unrelated padding into an apparent routing edit.
            let previous=SaffireWire.word(before.routes,4+index*4)
            if UInt8(truncatingIfNeeded:previous>>8) != source {changes.append(.init(destination:destination,source:source))}
        }
        // Existing router validation, generation checks and commit/readback
        // remain the only path that writes device routing.
        var result=changes.isEmpty ? before:try connector.changeSaffireMixer(.routes(changes),guid:before.device.guid,cached:before,pflRouting:true)
        inputs=working.pflInputs;original=working.pflOriginalRoutes
        guid=before.device.guid;self.rate=rate;generation=before.device.generation
        if inputs == nil {defaults.removeObject(forKey:key)}
        if isClosed {return try restore(connector,guid:before.device.guid)}
        result=decorate(result)
        return result
    }
    // Flash must store the ordinary routing, then resume the same audition.
    func saving(_ connector:ASFWDriverConnector,snapshot:SaffireMixerSnapshot,work:() throws->Void) throws {
        let active=inputs
        if active != nil {_ = try apply(.pfl(nil),connector:connector,snapshot:snapshot)}
        do {try work()}
        catch {
            if let active,!isClosed {_ = try? apply(.pfl(active),connector:connector,snapshot:snapshot)}
            throw error
        }
        if let active,!isClosed {_ = try apply(.pfl(active),connector:connector,snapshot:snapshot)}
    }
}
