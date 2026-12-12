import Foundation
import Testing
@testable import WARBLECore

/// 2026-12-11 (Ian: "completely make it a fun, surprising course"): Whoop Yard,
/// Gate Pick and Outer Bowl were the three supercross jump tracks; they are now
/// jump-free courses, and Pinwheel, Ribbon and Snapback are new. Each must be a
/// built-in that races online, carry no jump (rhythm) sections, and the
/// autopilot must fly two laps of it with no wreck.
@Suite("Redesigned courses") struct CourseRedesignTests {
    static let redesigned = ["whoopyard", "gatepick", "outerbowl"]
    static let added = ["pinwheel", "ribbon", "snapback"]
    static let ids = redesigned + added

    @Test("Each course is a built-in that solves and races online", arguments: ids)
    func builtIn(id: String) throws {
        let blueprint = try #require(TrackCatalog.builtInBlueprints.first { $0.id == id })
        #expect(TrackGeometry.validate(blueprint: blueprint) == nil)
        #expect(TrackCatalog.racesOnline(id))
        #expect(TrackCatalog.onlineTracks.contains { $0.id == id })
    }

    @Test("No jump lines: no rhythm sections, no ride lines, no throws on the road", arguments: ids)
    func noJumps(id: String) {
        let track = TrackCatalog.track(id: id)
        #expect(track.blueprint.rhythms.isEmpty)
        #expect(track.blueprint.rideLines.isEmpty)
        #expect(track.samples.indices.allSatisfy { track.toss(at: $0) == nil }, "\(id) still throws ships")
    }

    @Test("Each course has a surprise: a rock to pick a side of, a pad, or a counter-flick", arguments: ids)
    func hasASurprise(id: String) {
        let blueprint = TrackCatalog.track(id: id).blueprint
        let flicks = blueprint.pieces.contains { if case let .arc(_, degrees) = $0.shape { degrees < 0 } else { false } }
        #expect(!blueprint.islands.isEmpty || !blueprint.pads.isEmpty || flicks)
    }

    @Test("The autopilot flies two laps unwrecked", arguments: ids)
    func autopilotFinishes(id: String) {
        var tuning = TrackTuningSnapshot.defaults
        tuning.trackID = id
        tuning.rivalCount = 0
        tuning.laps = 2
        var engine = TrackEngine(track: tuning.track, configuration: tuning.configuration, laps: tuning.racedLaps, pilots: 2)
        engine.state.phase = .racing
        engine.state.timeScale = 1
        var ticks = 0, hits = 0, striking = false
        while ticks < 120 * 400, engine.state.cars[0].finishSeconds == nil, !engine.state.cars[0].wrecked {
            engine.step(inputs: [:])
            ticks += 1
            let now = engine.state.cars[0].strikeCooldown > 0
            if now, !striking { hits += 1 }
            striking = now
        }
        let car = engine.state.cars[0]
        let game = Double(ticks) * engine.configuration.stepDuration
        print("COURSE \(id) game \(game) hits \(hits) wrecked \(car.wrecked)")
        #expect(car.finishSeconds != nil && !car.wrecked, "\(id) must finish unwrecked")
        // Two laps at cruise is about 2 x length / cruise; a lap that takes
        // three times that is a ship stuck on a wall, not racing.
        let floor = 2 * engine.track.totalLength / engine.configuration.cruiseSpeed
        #expect(game < floor * 3, "\(id) took \(game)s against \(floor)s at cruise")
    }
}
