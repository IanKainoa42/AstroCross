import Foundation
import Testing
import simd
@testable import WARBLECore

@Suite("Supercross 3D rhythm sections") struct SupercrossRhythmTests {
    /// Clean oval with a customizable Supercross rhythm on the long opening straight.
    private static func testTrack(with section: TrackBlueprint.SupercrossRhythm) -> TrackGeometry {
        let blueprint = TrackBlueprint(
            id: "sx_test",
            name: "SX Test",
            blurb: "Test track",
            pieces: [
                .straight(8.0, 0.45),
                .left(1.6, 90, 0.45),
                .flex(0.45),
                .left(1.6, 90, 0.45),
                .flex(0.45),
                .left(1.6, 90, 0.45),
                .straight(8.0, 0.45),
                .left(1.6, 90, 0.45),
            ],
            supercrossRhythms: [section]
        )
        return TrackGeometry(blueprint: blueprint)
    }

    @Test("Every preset lays valid mounds and round-trips through JSON")
    func presetsLayAndEncodeCleanly() throws {
        for preset in TrackBlueprint.SupercrossRhythm.Preset.allCases {
            let section = TrackBlueprint.SupercrossRhythm(at: .init(piece: 0, along: 0.25), preset: preset)
            let track = Self.testTrack(with: section)
            #expect(track.hasSupercrossMounds)
            #expect(track.moundCrests.count == section.mounds.count)
            #expect((track.moundHeight.max() ?? 0) >= 1.0)

            let data = try JSONEncoder().encode(track.blueprint)
            let decoded = try JSONDecoder().decode(TrackBlueprint.self, from: data)
            #expect(decoded.supercrossRhythms == [section])
        }
    }

    @Test("A fast ship launches off a Supercross takeoff lip and flies farther when holding gas than when scrubbing")
    func gasFloatsAndOffGasScrubs() {
        let track = Self.testTrack(with: .preset(.triple, at: .init(piece: 0, along: 0.25)))
        var tuning = TrackTuningSnapshot.defaults
        tuning.glideMode = .surge
        var config = tuning.configuration
        config.rivalCount = 0

        func fly(holdGasInAir: Bool) -> (launched: Bool, peak: Double, landingArc: Double, callout: JumpCallout.Kind?) {
            var engine = TrackEngine(track: track, configuration: config, laps: 3)
            engine.state.phase = .racing
            let startArc = 0.6
            let idx = track.sampleIndex(atArcLength: startArc)
            let sample = track.samples[idx]
            engine.state.cars[0].position = sample.point
            engine.state.cars[0].heading = atan2(sample.tangent.y, sample.tangent.x)
            engine.state.cars[0].velocity = sample.tangent * config.terminalSpeed
            engine.state.cars[0].sampleIndex = idx
            engine.state.cars[0].lastProgress = sample.arcLength / track.totalLength
            engine.state.cars[0].lapProgress = sample.arcLength / track.totalLength

            var launched = false
            var peak = 0.0
            var landingArc = 0.0
            var callout: JumpCallout.Kind?
            for _ in 0 ..< 420 {
                let airborne = engine.state.cars[0].jumpAir != nil
                let thrust = airborne ? holdGasInAir : true
                engine.step(input: PlayerInput(tick: engine.state.tick, torque: 0, thrust: thrust))
                let car = engine.state.cars[0]
                if let air = car.jumpAir {
                    launched = true
                    peak = max(peak, air.height)
                } else if launched {
                    landingArc = car.lastProgress * track.totalLength
                    callout = car.jumpCallout?.kind
                    break
                }
            }
            return (launched, peak, landingArc, callout)
        }

        let floated = fly(holdGasInAir: true)
        let scrubbed = fly(holdGasInAir: false)
        #expect(floated.launched)
        #expect(scrubbed.launched)
        #expect(floated.peak > config.shipRadius * 3.0, "ship should clear substantial vertical height off a triple lip")
        #expect(floated.landingArc > scrubbed.landingArc + 0.35, "holding gas in air should stretch flight further than scrubbing off-gas")
        #expect(floated.callout == .triple || floated.callout == .double || floated.callout == .quad)
    }

    @Test("Clean downside landing pumps speed while casing an up-face scrubs speed")
    func downsidePumpsAndCasingScrubs() {
        let track = Self.testTrack(with: .preset(.double, at: .init(piece: 0, along: 0.25)))
        var tuning = TrackTuningSnapshot.defaults
        tuning.glideMode = .surge
        var config = tuning.configuration
        config.rivalCount = 0

        // Find mound #2's downside and up-face samples.
        let mound2 = track.moundCrests[1]
        let upArc = mound2.arcLength - 0.16
        let downArc = mound2.arcLength + 0.16

        func drop(at arc: Double) -> CarState {
            var engine = TrackEngine(track: track, configuration: config, laps: 3)
            engine.state.phase = .racing
            let idx = track.sampleIndex(atArcLength: arc)
            let sample = track.samples[idx]
            let groundH = track.moundSample(atArcLength: arc).height * config.shipRadius
            engine.state.cars[0].position = sample.point
            engine.state.cars[0].heading = atan2(sample.tangent.y, sample.tangent.x)
            engine.state.cars[0].velocity = sample.tangent * (config.terminalSpeed * 0.85)
            engine.state.cars[0].sampleIndex = idx
            engine.state.cars[0].lastProgress = sample.arcLength / track.totalLength
            engine.state.cars[0].lapProgress = sample.arcLength / track.totalLength
            engine.state.cars[0].jumpAir = JumpAirborne(
                height: groundH + 0.002,
                verticalSpeed: -1.1,
                peak: groundH + config.shipRadius * 3.5,
                takeoffSection: 0,
                takeoffMound: 0,
                takeoffArc: track.moundCrests[0].arcLength
            )
            for _ in 0 ..< 15 {
                engine.step(input: PlayerInput(tick: engine.state.tick, torque: 0, thrust: false))
                if engine.state.cars[0].jumpAir == nil { break }
            }
            return engine.state.cars[0]
        }

        let startSpeed = config.terminalSpeed * 0.85
        let clean = drop(at: downArc)
        let cased = drop(at: upArc)
        #expect(clean.jumpAir == nil)
        #expect(cased.jumpAir == nil)
        #expect(clean.speed > startSpeed, "clean downside landing should pump forward speed")
        #expect(clean.jumpCallout?.kind == .double)
        #expect(cased.speed < startSpeed * 0.88, "casing an up-face should scrub forward speed")
        #expect(cased.jumpCallout?.kind == .cased)
    }

    @Test("JumpAirborne survives snapshot keyframes and deltas without colliding with grind or bermAirborne")
    func jumpAirSurvivesWireSnapshots() throws {
        let track = TrackGeometry(blueprint: TrackCatalog.builtInBlueprints.first { $0.id == "soggygram" }!)
        var engine = TrackEngine(track: track, configuration: TrackTuningSnapshot.defaults.configuration, laps: 2)
        engine.state.phase = .racing
        let base = RaceSnapshot(engine.state)
        engine.state.tick += 1
        engine.state.cars[0].jumpAir = JumpAirborne(height: 0.245, verticalSpeed: 0.82)
        engine.state.cars[1].bermAirborne = BermAirborne(side: .right, height: 0.12, verticalSpeed: 0.4, faceIndex: 0)
        engine.state.cars[1].grind.active = true
        engine.state.cars[1].grind.spine = false

        let snap = RaceSnapshot(engine.state)
        let delta = try #require(SnapshotDelta(from: snap, base: base))
        let fromDelta = try #require(delta.applied(to: base))
        for packet in [snap, fromDelta] {
            let restored = packet.state(deformation: engine.state.deformation)
            #expect(restored.cars[0].jumpAir != nil)
            #expect(abs((restored.cars[0].jumpAir?.height ?? 0) - 0.245) < 0.001)
            #expect(abs((restored.cars[0].jumpAir?.verticalSpeed ?? 0) - 0.82) < 0.001)
            #expect(restored.cars[0].bermAirborne == nil)
            #expect(restored.cars[1].jumpAir == nil)
            #expect(restored.cars[1].bermAirborne?.side == .right)
            #expect(restored.cars[1].grind.active)
        }
    }

    @Test("No built-in track lays a jump where the grid forms up")
    func noMoundUnderTheGrid() {
        for track in TrackCatalog.all where track.hasSupercrossMounds {
            let back = track.totalLength - track.gridDistance(9) - 0.3
            var along = 0.0
            for i in track.samples.indices {
                if along > back { #expect(track.moundHeight[i] < 0.001, "\(track.id): a mound \(track.totalLength - along) before the line") }
                along += track.segmentLength[i]
            }
        }
    }

    @Test("Piece remapping shifts Supercross rhythm spots when pieces are inserted or removed")
    func pieceRemappingPreservesSections() {
        var bp = TrackCatalog.builtInBlueprints.first { $0.id == "whoopyard" }!
        #expect(bp.supercrossRhythms.count == 2)
        let firstBefore = bp.supercrossRhythms[0].at.piece
        let secondBefore = bp.supercrossRhythms[1].at.piece
        bp.insertPiece(.straight(1.0, 0.45), at: 0)
        #expect(bp.supercrossRhythms[0].at.piece == firstBefore + 1)
        #expect(bp.supercrossRhythms[1].at.piece == secondBefore + 1)
        bp.removePiece(at: 0)
        #expect(bp.supercrossRhythms[0].at.piece == firstBefore)
        #expect(bp.supercrossRhythms[1].at.piece == secondBefore)
    }

    @Test("Guest stepShip matches host engine bit-for-bit across Supercross jumps", arguments: ["soggygram", "whoopyard", "gatepick"])
    func guestParityOnSupercrossTracks(trackID: String) {
        var tuning = TrackTuningSnapshot.defaults
        tuning.trackID = trackID
        tuning = OnlineSeating.raceTuning(tuning, pilots: 1)
        tuning.rivalCount = 0
        tuning.hullDamage = false
        tuning.crashOutMode = false

        var engine = TrackEngine(track: tuning.track, configuration: tuning.configuration, laps: tuning.racedLaps, pilots: 1)
        engine.state.phase = .racing
        engine.state.elapsed = 10
        var ship = engine.state.cars[0]
        var arms = TrackEngine.ShipArms()
        var sawJumpAir = false

        for tick: UInt64 in 0 ..< 120 * 28 {
            let input = TrackEngine.paceCommand(
                track: tuning.track, car: ship, configuration: tuning.configuration,
                pace: 1.0, tick: tick
            )
            let stepped = TrackEngine.stepShip(
                ship, control: input, track: tuning.track, configuration: tuning.configuration,
                deformation: engine.state.deformation, rutMap: engine.state.rutMap, phase: engine.state.phase,
                arms: &arms, weaponsCold: false, field: engine.state.cars
            )
            engine.step(input: input)
            ship = stepped.car
            if ship.jumpAir != nil { sawJumpAir = true }
            #expect(ship == engine.state.cars[0], "\(trackID): stepShip diverged from host at tick \(tick)")
            if ship != engine.state.cars[0] { break }
        }
        #expect(sawJumpAir, "\(trackID): ship should actually launch off the Supercross jumps")
    }

    @Test("3D Surge gears enforce distinct speed caps and low gear punches harder off the line")
    func glideGearsHaveDistinctCapsAndPunch() {
        var tuning = TrackTuningSnapshot.defaults
        tuning.glideMode = .surge
        let config = tuning.configuration

        func accelerate(gear: Int, ticks: Int) -> CarState {
            var car = CarState(position: .zero, heading: 0, velocity: .zero, sampleIndex: 0)
            for t in 0 ..< ticks {
                car = TrackEngine.fly(car, control: PlayerInput(tick: UInt64(t), torque: 0, thrust: true, gear: gear), configuration: config)
            }
            return car
        }

        let earlyFirst = accelerate(gear: 1, ticks: 60)
        let earlyFourth = accelerate(gear: 4, ticks: 60)
        #expect(earlyFirst.speed > earlyFourth.speed * 1.4, "1st gear should punch much harder off the line than 4th")

        let topFirst = accelerate(gear: 1, ticks: 480)
        let topSecond = accelerate(gear: 2, ticks: 480)
        let topThird = accelerate(gear: 3, ticks: 480)
        let topFourth = accelerate(gear: 4, ticks: 720)
        #expect(topFirst.speed < topSecond.speed)
        #expect(topSecond.speed < topThird.speed)
        #expect(topThird.speed < topFourth.speed)
        #expect(topFourth.speed > config.terminalSpeed * 1.05, "4th gear should pull past stock terminal speed")
    }

    @Test("Downshifting into low gear applies engine-braking drag off the gas")
    func downshiftingBrakesTheShip() {
        var tuning = TrackTuningSnapshot.defaults
        tuning.glideMode = .surge
        let config = tuning.configuration

        var inFirst = CarState(position: .zero, heading: 0, velocity: SIMD2(config.terminalSpeed, 0), sampleIndex: 0)
        var inFourth = inFirst
        for t in 0 ..< 120 {
            inFirst = TrackEngine.fly(inFirst, control: PlayerInput(tick: UInt64(t), torque: 0, thrust: false, gear: 1), configuration: config)
            inFourth = TrackEngine.fly(inFourth, control: PlayerInput(tick: UInt64(t), torque: 0, thrust: false, gear: 4), configuration: config)
        }
        #expect(inFirst.speed < config.terminalSpeed * 0.72, "1st gear off gas should engine-brake strongly")
        #expect(inFourth.speed > config.terminalSpeed * 0.98, "4th gear off gas should coast freely")
    }

    @Test("Over-revving stalls the engine, deals escalating hull damage while stalled, and requires shifting down to 1st to recover")
    func overrevStallsEscalatesDamageAndRecoversInFirst() {
        var tuning = TrackTuningSnapshot.defaults
        tuning.glideMode = .surge
        tuning.hullDamage = true
        let config = tuning.configuration

        // Pin 2nd gear at its speed cap until it overheats and stalls.
        var car = CarState(position: .zero, heading: 0, velocity: SIMD2(config.terminalSpeed * 0.80, 0), sampleIndex: 0)
        var tick: UInt64 = 0
        while !car.engineStalled && tick < 480 {
            car = TrackEngine.fly(car, control: PlayerInput(tick: tick, torque: 0, thrust: true, gear: 2), configuration: config)
            tick += 1
        }
        #expect(car.engineStalled, "staying pinned at redline in 2nd should stall the engine")
        let damageAtStall = car.damage
        #expect(damageAtStall > 0, "blowing the engine should deal hull damage")

        // Staying in 2nd gear keeps the engine stalled and accelerates hull damage.
        for _ in 0 ..< 120 {
            car = TrackEngine.fly(car, control: PlayerInput(tick: tick, torque: 0, thrust: true, gear: 2), configuration: config)
            tick += 1
        }
        #expect(car.engineStalled, "engine must stay stalled until shifted all the way down to 1st")
        #expect(!car.thrusting, "stalled engine cannot burn")
        let damageAfter1s = car.damage - damageAtStall
        #expect(damageAfter1s > 0.04, "staying stalled should continue damaging hull")

        let beforeSecond2 = car.damage
        for _ in 0 ..< 120 {
            car = TrackEngine.fly(car, control: PlayerInput(tick: tick, torque: 0, thrust: true, gear: 2), configuration: config)
            tick += 1
        }
        let damageDuring2ndSec = car.damage - beforeSecond2
        #expect(damageDuring2ndSec > damageAfter1s, "stall damage should escalate the longer you stay stalled")

        // Shifting all the way down to 1st gear clears the stall and restores thrust.
        car = TrackEngine.fly(car, control: PlayerInput(tick: tick, torque: 0, thrust: true, gear: 1), configuration: config)
        #expect(!car.engineStalled, "shifting down to 1st after the stall beat should relight the engine")
        #expect(car.thrusting, "thrust should return immediately once relit in 1st")
    }
}
