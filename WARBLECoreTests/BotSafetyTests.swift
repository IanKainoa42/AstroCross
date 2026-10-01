import Testing
import simd
@testable import WARBLECore

struct BotSafetyTests {
    @Test func unavoidableInvalidatedChargeReleasesByNormalRopePhysics() {
        var engine = CloseRacingFixtures.engine()
        CloseRacingFixtures.place(&engine, car: 1, arc: CloseRacingFixtures.straight, speed: 0)
        engine.configuration.ropeRange = 100
        let car = engine.state.cars[1]
        let route = BotRoute(maneuver: .wallSwing, normalizedOffset: 0,
            anchor: engine.track.railPoint(.left,index: car.sampleIndex), utility: 1)
        var weapons = BotWeaponPlan()
        _ = weapons.apply(to: .idle(tick: 0), route: route, context: CloseRacingFixtures.context(engine))
        engine.state.elapsed = 1
        _ = weapons.apply(to: .idle(tick: 0), route: nil, context: CloseRacingFixtures.context(engine,charge: 50))
        engine.state.elapsed = 1.6
        let input = weapons.apply(to: .idle(tick: 0), route: nil, context: CloseRacingFixtures.context(engine,charge: 50))
        #expect(!input.rope)
        engine.chargeRope(1,ticks: 50)
        engine.step(inputs: [0: .idle(tick: 0), 1: input])
        #expect(engine.lastEvents.contains { if case .ropeCast(car: 1, target: .wall, from: _, to: _) = $0 { return true }; return false })
    }
    @Test func invalidatedWallChargeFindsClearRelease() {
        var engine = CloseRacingFixtures.engine()
        let arc = CloseRacingFixtures.straight
        CloseRacingFixtures.place(&engine, car: 0, arc: arc - 2, speed: 0)
        CloseRacingFixtures.place(&engine, car: 1, arc: arc, offset: 0.18, speed: 0)
        let car = engine.state.cars[1], sample = engine.track.samples[car.sampleIndex]
        engine.state.cars[1].heading = atan2(sample.normal.y,sample.normal.x)
        var weapons = BotWeaponPlan()
        let route = BotRoute(maneuver: .wallSwing, normalizedOffset: 0, anchor: engine.track.railPoint(.left,index: car.sampleIndex), utility: 1)
        var charge = 1
        let held = weapons.apply(to: .idle(tick: 0), route: route, context: CloseRacingFixtures.context(engine))
        engine.step(inputs: [0: .idle(tick: 0), 1: held])
        engine.configuration.ropeRange = 0.2
        var released = false, unintendedCatch = false
        for _ in 0..<65 {
            let input = weapons.apply(to: .idle(tick: engine.state.tick), route: nil, context: CloseRacingFixtures.context(engine,charge: charge))
            if input.rope { charge += 1 } else { released = true }
            engine.step(inputs: [0: .idle(tick: engine.state.tick), 1: input])
            unintendedCatch = unintendedCatch || !engine.state.ropes.isEmpty
            if released { break }
        }
        #expect(released)
        #expect(!unintendedCatch)
    }
    @Test func wallImpulseHonorsExpiryAndRange() {
        var engine = CloseRacingFixtures.engine()
        CloseRacingFixtures.place(&engine, car: 1, arc: CloseRacingFixtures.straight, speed: 0)
        let car = engine.state.cars[1]
        let anchor = engine.track.railPoint(.left,index: car.sampleIndex)
        let valid = TrackEngine.wallRopeImpulse(owner: car, anchor: anchor, remainingTicks: 10, configuration: engine.configuration, track: engine.track, deformation: engine.state.deformation)
        #expect(valid != nil)
        #expect(abs(simd_length(valid!) - engine.configuration.ropePull * engine.configuration.ropeWallPull * engine.configuration.stepDuration) < 1e-10)
        #expect(TrackEngine.wallRopeImpulse(owner: car, anchor: anchor, remainingTicks: 0, configuration: engine.configuration, track: engine.track, deformation: engine.state.deformation) == nil)
        #expect(TrackEngine.wallRopeImpulse(owner: car, anchor: car.position + SIMD2(100,0), remainingTicks: 10, configuration: engine.configuration, track: engine.track, deformation: engine.state.deformation) == nil)
    }
    @Test func invalidAnchorCannotRemainCommitted() {
        var engine = CloseRacingFixtures.engine()
        CloseRacingFixtures.place(&engine, car: 0, arc: CloseRacingFixtures.straight - 2, speed: 0)
        CloseRacingFixtures.place(&engine, car: 1, arc: CloseRacingFixtures.straight)
        let anchor = engine.track.railPoint(.left,index: engine.state.cars[1].sampleIndex)
        let route = BotRoute(maneuver: .wallSwing, normalizedOffset: 0, anchor: anchor, utility: 1)
        #expect(BotRoutePlanner.immediateClear(route,context: CloseRacingFixtures.context(engine)))
        engine.state.deformation.bend(.left,around: engine.state.cars[1].sampleIndex,by: 0.15,
            radius: 0.3,cap: 0.2,track: engine.track)
        #expect(!BotRoutePlanner.immediateClear(route,context: CloseRacingFixtures.context(engine)))
        engine.state.deformation = RailDeformation(sampleCount: engine.track.samples.count)
        engine.configuration.ropeRange = 0.01
        #expect(!BotRoutePlanner.immediateClear(route,context: CloseRacingFixtures.context(engine)))
    }
    @Test func missingHumanInputDoesNotFireOrAssist() {
        var engine = CloseRacingFixtures.engine(pilots: 2)
        CloseRacingFixtures.place(&engine, car: 1, arc: CloseRacingFixtures.straight)
        CloseRacingFixtures.place(&engine, car: 0, arc: CloseRacingFixtures.straight + 0.5)
        engine.state.elapsed = 5
        for _ in 0..<120 { engine.step(inputs: [:]) }
        #expect(engine.state.bolts.isEmpty && engine.state.ropes.isEmpty)
    }
}

struct CloseRacingContactOrderTests {
    @Test func ordinaryShipBumpThenFatalWallHitKeepsCausesDistinctForGuest() {
        var engine = CloseRacingFixtures.engine()
        var tuning = engine.configuration
        tuning.crashOutEnabled = true
        tuning.crashOutWallSpeed = 2.0
        tuning.crashOutClosingSpeed = 2.5
        engine.updateConfiguration(tuning)
        CloseRacingFixtures.place(&engine, car: 0, arc: CloseRacingFixtures.straight, speed: 0)
        CloseRacingFixtures.place(&engine, car: 1, arc: CloseRacingFixtures.straight, speed: 0)
        let i = engine.state.cars[0].sampleIndex
        let n = engine.track.samples[i].normal
        let wall = engine.track.railPoint(.left,index: i)
        engine.state.cars[0].position = wall - n * (tuning.shipRadius + 0.015)
        engine.state.cars[1].position = wall - n * (tuning.shipRadius + 0.100)
        engine.state.cars[0].velocity = n * 3
        engine.state.cars[1].velocity = n * 4
        engine.state.cars[0].heading = atan2(n.y,n.x)
        engine.state.cars[1].heading = atan2(n.y,n.x)
        engine.step(inputs: [0: .idle(tick: 0), 1: .idle(tick: 0)])
        let events = engine.lastEvents
        let shipShare = events.compactMap { if case let .impact(car,share) = $0, car == 0, share < 1 { return share }; return nil }
        let fatalShare = events.compactMap { if case let .impact(car,share) = $0, car == 0, share > 1 { return share }; return nil }
        #expect(shipShare.count == 1 && fatalShare.count == 1)
        #expect(events.contains { if case .railStrike(car: 0, position: _, severity: _, angle: _, impactSpeed: _) = $0 { return true }; return false })
        #expect(engine.state.cars[0].wrecked)
        let guest = events.localized(for: 1)
        #expect(guest.contains { if case let .impact(car,share) = $0 { return car == 1 && share < 1 }; return false })
        #expect(guest.contains { if case let .impact(car,share) = $0 { return car == 1 && share > 1 }; return false })
    }
    @Test func bridgeCrossingAndLapMismatchCannotTriggerCatchUp() {
        var config = TrackTuningSnapshot.defaults.configuration
        config.rivalCount = 1
        var engine = TrackEngine(track: TrackCatalog.track(id: "crossover"),configuration: config,laps: 2)
        let track = engine.track
        let high = track.samples.indices.first { track.isRaised($0) }!
        let low = track.samples.indices.first { !track.isRaised($0) }!
        engine.state.phase = .racing
        engine.state.cars[1].sampleIndex = high
        engine.state.cars[0].sampleIndex = low
        engine.state.cars[1].lapProgress = 0.5
        engine.state.cars[0].lapProgress = 0.51
        #expect(BotCatchUp.gap(context: CloseRacingFixtures.context(engine),referenceSpeed: 1) == nil)
        engine.state.cars[0].sampleIndex = high
        engine.state.cars[0].lapsCompleted = 1
        #expect(BotCatchUp.gap(context: CloseRacingFixtures.context(engine),referenceSpeed: 1) == nil)
        engine.state.cars[0].lapsCompleted = 0
        engine.state.cars[0].lapProgress = 0.49
        #expect(BotCatchUp.gap(context: CloseRacingFixtures.context(engine),referenceSpeed: 1) == nil)
    }
}
