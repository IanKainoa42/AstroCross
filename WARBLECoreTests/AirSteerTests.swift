import Foundation
import simd
import Testing
@testable import WARBLECore

/// Ian 2027-01-01: "you should be able to control like your left, right,
/// forward, and back. You just shouldn't be able to affect how long you're in
/// the air for."
@Suite("Steering in the air, and guard rails") struct AirSteerTests {
    static func oval(guards: [TrackBlueprint.BermStretch] = [], mound: Bool = true) -> TrackBlueprint {
        TrackBlueprint(
            id: "air_test", name: "Air", blurb: "",
            pieces: [.straight(8, 0.45), .left(1.6, 90, 0.45), .flex(0.45), .left(1.6, 90, 0.45), .flex(0.45), .left(1.6, 90, 0.45), .straight(8, 0.45), .left(1.6, 90, 0.45)],
            supercrossRhythms: mound ? [.init(at: .init(piece: 0, along: 0.3), mounds: [.init(gap: 0, height: 3.6, length: 0.9, takeoff: 1, landing: 0.6)])] : [],
            guardRails: guards
        )
    }

    static func tuning(_ id: String? = nil) -> TrackTuningSnapshot {
        var tuning = TrackTuningSnapshot.defaults
        tuning.glideMode = .surge
        tuning.rivalCount = 0
        tuning.openEdges = true
        if let id { tuning.trackID = id }
        return tuning
    }

    static func engine(_ blueprint: TrackBlueprint, arc: Double, across: Double = 0, drift: Double = 0) -> TrackEngine {
        var configuration = tuning().configuration
        configuration.rivalCount = 0
        var engine = TrackEngine(track: TrackGeometry(blueprint: blueprint), configuration: configuration, laps: 3)
        engine.state.phase = .racing
        let track = engine.track, i = track.sampleIndex(atArcLength: arc), sample = track.samples[i]
        engine.state.cars[0].position = sample.point + sample.normal * across
        engine.state.cars[0].heading = atan2(sample.tangent.y, sample.tangent.x)
        engine.state.cars[0].velocity = sample.tangent * TrackEngine.raceTop(configuration) * 0.9 + sample.normal * drift
        engine.state.cars[0].sampleIndex = i
        engine.state.cars[0].lastProgress = sample.arcLength / track.totalLength
        engine.state.cars[0].lapProgress = sample.arcLength / track.totalLength
        return engine
    }

    /// Flies to touchdown: `air` is the pad by ticks in the air.
    static func jump(_ engine: inout TrackEngine, torque: (Int) -> Double = { _ in 0 }, gas: Bool = true) -> (heights: [Double], landed: SIMD2<Double>?) {
        var heights: [Double] = []
        for _ in 0 ..< 500 {
            let up = engine.state.cars[0].jumpAir != nil
            engine.step(input: PlayerInput(tick: engine.state.tick, torque: up ? torque(heights.count) : 0, thrust: up ? gas : true))
            if let air = engine.state.cars[0].jumpAir { heights.append(air.height) } else if !heights.isEmpty { return (heights, engine.state.cars[0].position) }
            if engine.state.cars[0].wrecked { return (heights, nil) }
        }
        return (heights, nil)
    }

    @Test("Left, right, gas and no gas each move the landing; the height at every tick is the same")
    func steeringMovesTheLanding() throws {
        func run(_ torque: Double, _ gas: Bool) throws -> (heights: [Double], along: Double, across: Double) {
            var engine = Self.engine(Self.oval(), arc: 1.0)
            let flight = Self.jump(&engine, torque: { _ in torque }, gas: gas)
            let at = engine.track.placement(of: try #require(flight.landed))
            return (flight.heights, at.progress * engine.track.totalLength, at.offset)
        }
        let gas = try run(0, true), coast = try run(0, false), left = try run(1, true), right = try run(-1, true)
        for other in [coast, left, right] {
            #expect(zip(gas.heights, other.heights).allSatisfy { $0 == $1 })
        }
        #expect(gas.along > coast.along + 0.05)
        #expect(left.across > 0.2)
        #expect(right.across < -0.2)
        #expect(left.across < 1.5, "steered, not flown across the infield")
    }

    @Test("A ship swinging out over a bare edge is only out if it comes down there")
    func steerBackOntoTheRoad() {
        func fly(back: Bool) -> (out: Bool, wrecked: Bool) {
            var engine = Self.engine(Self.oval(), arc: 1.2)
            var out = false
            var ticks = 0
            for _ in 0 ..< 300 where !engine.state.cars[0].wrecked {
                let car = engine.state.cars[0], up = car.jumpAir != nil
                let track = engine.track, at = track.placement(of: car.position, near: car.sampleIndex)
                if up { ticks += 1; if at.offset > track.leftWidth[at.sampleIndex] { out = true } }
                engine.step(input: PlayerInput(tick: engine.state.tick, torque: !up ? 0 : ticks < 24 ? 1 : back && ticks > 70 && ticks < 126 ? -1 : 0, thrust: true))
                if !up, ticks > 0 { break }
            }
            for _ in 0 ..< 6 { engine.step(input: PlayerInput(tick: engine.state.tick, torque: 0, thrust: false)) }
            return (out, engine.state.cars[0].wrecked)
        }
        let away = fly(back: false), home = fly(back: true)
        #expect(away.out && away.wrecked)
        #expect(home.out && !home.wrecked)
    }

    @Test("Out past a bare edge, a guard rail further on pulls nobody back: no jump in place, and out where it lands")
    func aGuardBesideAShipThatIsOut() throws {
        let rail = TrackBlueprint.BermStretch(side: .left, from: .init(piece: 0, along: 0.6), to: .init(piece: 0, along: 0.98))
        var engine = Self.engine(Self.oval(guards: [rail]), arc: 1.2)
        var ticks = 0, worst = 0.0, beside = false
        for _ in 0 ..< 420 {
            let was = engine.state.cars[0], up = was.jumpAir != nil
            if up { ticks += 1 } else if ticks > 0 { break }
            if up, ticks > 60 {
                let at = engine.track.placement(of: was.position, near: was.sampleIndex)
                if engine.track.guardLeft[at.sampleIndex], at.offset > engine.track.leftWidth[at.sampleIndex] + 0.15 {
                    beside = true
                    if let mark = TrackEngine.jumpLanding(was, track: engine.track, configuration: engine.configuration) { #expect(mark.out) }
                }
            }
            engine.step(input: PlayerInput(tick: engine.state.tick, torque: up && ticks < 24 ? 1 : 0, thrust: true))
            worst = max(worst, simd_distance(engine.state.cars[0].position, was.position) - was.speed / 120)
        }
        #expect(beside)
        #expect(worst < 0.03)
        #expect(engine.state.cars[0].wrecked)
    }

    @Test("The landing mark is where the ship comes down, from before the lip and all the way")
    func theMarkIsTrue() throws {
        var engine = Self.engine(Self.oval(), arc: 1.0)
        var guesses: [(tick: Int, at: SIMD2<Double>)] = [], tick = 0
        var landed: SIMD2<Double>?, flew = false
        while landed == nil, tick < 500 {
            engine.step(input: PlayerInput(tick: engine.state.tick, torque: 0, thrust: true))
            tick += 1
            if engine.state.cars[0].jumpAir != nil { flew = true } else if flew { landed = engine.state.cars[0].position; break }
            if let mark = TrackEngine.jumpLanding(engine.state.cars[0], track: engine.track, configuration: engine.configuration) { guesses.append((tick, mark.position)) }
        }
        let at = try #require(landed)
        #expect(guesses.count > 60)
        let worst = guesses.dropFirst().map { simd_distance($0.at, at) }.max() ?? 1
        #expect(worst < 0.15)
    }

    @Test("A guard rail holds a ship in with the bumpers off, and only where it was laid")
    func guardRailHolds() {
        func shove(_ guards: [TrackBlueprint.BermStretch]) -> Bool {
            var engine = Self.engine(Self.oval(guards: guards, mound: false), arc: 3)
            engine.state.cars[0].velocity = engine.track.samples[engine.state.cars[0].sampleIndex].normal * 0.9
            for _ in 0 ..< 240 { engine.step(input: PlayerInput(tick: engine.state.tick, torque: 0, thrust: false)) }
            return engine.state.cars[0].wrecked
        }
        #expect(shove([]))
        #expect(!shove([.init(side: .left, from: .init(piece: 0, along: 0.1), to: .init(piece: 0, along: 0.9))]))
        #expect(shove([.init(side: .right, from: .init(piece: 0, along: 0.1), to: .init(piece: 0, along: 0.9))]))
        #expect(shove([.init(side: .left, from: .init(piece: 0, along: 0.6), to: .init(piece: 0, along: 0.9))]))
    }

    @Test("Guard rails survive saving, mirroring, piece edits and road 2")
    func guardRailsAreKept() throws {
        let rail = TrackBlueprint.BermStretch(side: .left, from: .init(piece: 6, along: 0.2), to: .init(piece: 6, along: 0.8))
        let track = Self.oval(guards: [rail])
        #expect(try JSONDecoder().decode(TrackBlueprint.self, from: JSONEncoder().encode(track)) == track)
        #expect(!String(decoding: try JSONEncoder().encode(Self.oval()), as: UTF8.self).contains("guardRails"))
        #expect(track.mirrored().guardRails.map(\.side) == [.right])
        #expect(track.mirrored().mirrored().guardRails == track.guardRails)
        var edited = track
        edited.insertPiece(.straight(1, 0.45), at: 2)
        #expect(edited.guardRails.first?.from.piece == 7)
        edited.removePiece(at: 2)
        #expect(edited.guardRails == [rail])
        #expect(OnlineCourse(track)?.blueprint.guardRails == [rail])
        // Road 2 of a Y keeps its own.
        let forked = Self.oval(guards: [rail]).addingY()
        if var second = forked.secondRoad {
            let inside = second.forkRange!.lowerBound + 1
            second.guardRails.append(.init(side: .right, from: .init(piece: inside, along: 0.1), to: .init(piece: inside, along: 0.9)))
            let back = forked.settingSecondRoad(second)
            #expect(back.guardRails == forked.guardRails)
            #expect(back.second?.guardRails.count == 1)
            #expect(back.secondRoad?.guardRails.count == forked.guardRails.count + 1)
        } else { Issue.record("no second road") }
    }

    @Test("A guest who steers in the air is where the host puts it", arguments: ["soggygram", "whoopyard", "gatepick"])
    func guestSteersToo(trackID: String) {
        var tuning = OnlineSeating.raceTuning(Self.tuning(trackID), pilots: 1)
        tuning.rivalCount = 0
        tuning.hullDamage = false
        tuning.crashOutMode = false
        var engine = TrackEngine(track: tuning.track, configuration: tuning.configuration, laps: 3, pilots: 1)
        engine.state.phase = .racing
        engine.state.elapsed = 10
        var ship = engine.state.cars[0], arms = TrackEngine.ShipArms(), air = 0
        for tick: UInt64 in 0 ..< 120 * 20 {
            var input = TrackEngine.paceCommand(track: tuning.track, car: ship, configuration: tuning.configuration, pace: 1, tick: tick)
            if ship.jumpAir != nil { air += 1; input = PlayerInput(tick: tick, torque: air % 50 < 25 ? 1 : -1, thrust: air % 30 < 18) }
            ship = TrackEngine.stepShip(ship, control: input, track: tuning.track, configuration: tuning.configuration, deformation: engine.state.deformation,
                                        rutMap: engine.state.rutMap, phase: engine.state.phase, arms: &arms, weaponsCold: false, field: engine.state.cars).car
            engine.step(input: input)
            if engine.state.cars[0].wrecked { break }
            guard ship == engine.state.cars[0] else { Issue.record("\(trackID) diverged at \(tick)"); return }
        }
        #expect(air > 20)
    }

    @Test("The pace bot still gets round the jump tracks with the bumpers off", arguments: ["soggygram", "whoopyard", "gatepick"])
    func botsGetRound(trackID: String) {
        var tuning = Self.tuning(trackID)
        tuning.rivalCount = 5
        var engine = TrackEngine(track: tuning.track, configuration: tuning.configuration, laps: 2, pilots: 1)
        engine.state.phase = .racing
        var flights = 0
        for _ in 0 ..< 120 * 60 {
            let was = engine.state.cars[1].jumpAir != nil
            engine.step(input: TrackEngine.paceCommand(track: tuning.track, car: engine.state.cars[0], configuration: tuning.configuration, pace: 1, tick: engine.state.tick))
            if engine.state.cars[1].jumpAir != nil, !was { flights += 1 }
        }
        #expect(flights > 1)
        #expect(engine.state.cars.dropFirst().filter(\.wrecked).count <= 2)
    }
}

private extension TrackBlueprint {
    func addingY() -> TrackBlueprint {
        var copy = self
        _ = copy.placeFork(at: 0, left: true)
        return copy
    }
}
