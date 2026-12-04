import Foundation
import simd
import Testing
@testable import WARBLECore

/// The counter-turn (a23cf10): steer the nose half way round against the
/// travel and the ship earns a sustained burst along the nose, once per flip.
@Suite struct CounterBurnTests {
    let configuration = TrackConfiguration()

    private func ship(heading: Double, speed: Double = 2.0, armed: Bool = true) -> CarState {
        var car = CarState(position: .zero, heading: heading, velocity: SIMD2(speed, 0), sampleIndex: 0)
        car.counterBurnArmed = armed
        return car
    }

    private func burn(_ car: CarState) -> CarState {
        TrackEngine.fly(car, control: PlayerInput(tick: 0, torque: 0, thrust: true), configuration: configuration)
    }

    @Test func aHalfTurnAgainstTheTravelEarnsABurst() {
        var car = ship(heading: 0)
        var ticks = 0
        while !car.counterBurnHeld, ticks < 600 {
            car = TrackEngine.fly(car, control: PlayerInput(tick: 0, torque: 1, thrust: false), configuration: configuration)
            ticks += 1
        }
        // The flip only charges it: nothing fires until a fresh gas press.
        #expect(car.counterBurnHeld)
        #expect(car.counterTurnBoostSeconds == 0)
        for _ in 0 ..< 200 { car = TrackEngine.fly(car, control: PlayerInput(tick: 0, torque: 0, thrust: false), configuration: configuration) }
        #expect(car.counterBurnHeld && car.counterTurnBoostSeconds == 0)
        car = TrackEngine.fly(car, control: PlayerInput(tick: 0, torque: 0, thrust: true), configuration: configuration)
        #expect(!car.counterBurnHeld)
        #expect(car.counterTurnBoostSeconds > 0)
        #expect(!car.counterBurnArmed)
        // Only once the nose has come 270 degrees round.
        #expect(Double(ticks) * configuration.torqueRate * configuration.stepDuration >= .pi * 1.5 - 1e-6)
        // While it lasts the burst pushes along the nose, gas or not.
        var plain = car
        plain.counterTurnBoostSeconds = 0
        let coast = PlayerInput(tick: 0, torque: 0, thrust: false)
        let boosted = TrackEngine.fly(car, control: coast, configuration: configuration)
        let unboosted = TrackEngine.fly(plain, control: coast, configuration: configuration)
        let nose = SIMD2(cos(boosted.heading), sin(boosted.heading))
        let push = simd_dot(boosted.velocity - unboosted.velocity, nose) / configuration.stepDuration
        // Starts light, then builds to the full kick.
        #expect(abs(push - configuration.counterBurnKick * 0.4) < 0.05, "push \(push)")
        var built = car
        built.counterTurnBoostSeconds = configuration.counterTurnBoostDuration - configuration.counterBurnRamp
        var builtPlain = built
        builtPlain.counterTurnBoostSeconds = 0
        let b1 = TrackEngine.fly(built, control: coast, configuration: configuration)
        let b0 = TrackEngine.fly(builtPlain, control: coast, configuration: configuration)
        let full = simd_dot(b1.velocity - b0.velocity, SIMD2(cos(b1.heading), sin(b1.heading))) / configuration.stepDuration
        #expect(abs(full - configuration.counterBurnKick) < 0.05, "full \(full)")
        // And it runs out.
        var spent = car
        spent.counterTurnBoostSeconds = configuration.stepDuration / 2
        #expect(TrackEngine.fly(spent, control: coast, configuration: configuration).counterTurnBoostSeconds == 0)
    }

    @Test func anUnfinishedFlipFadesOffTheStick() {
        // Wind the nose most of the way round, then let go of the stick: the
        // wind-up leaks away rather than waiting to be topped up later.
        var car = ship(heading: 0)
        let steer = PlayerInput(tick: 0, torque: 1, thrust: false)
        let still = PlayerInput(tick: 0, torque: 0, thrust: false)
        while abs(car.counterTurnRadians) < configuration.counterTurnRadians * 0.6 {
            car = TrackEngine.fly(car, control: steer, configuration: configuration)
        }
        let wound = abs(car.counterTurnRadians)
        for _ in 0 ..< Int(1 / configuration.stepDuration) {
            car = TrackEngine.fly(car, control: still, configuration: configuration)
        }
        #expect(car.counterBurnArmed)
        #expect(abs(car.counterTurnRadians) < wound * 0.2, "kept \(car.counterTurnRadians) of \(wound)")
        #expect(!car.counterBurnHeld)
    }

    @Test func aShortTurnEarnsNothing() {
        // Flipped by a quarter-turn of steering is not a counter-turn.
        var car = ship(heading: .pi)
        for _ in 0 ..< 10 {
            car = TrackEngine.fly(car, control: PlayerInput(tick: 0, torque: 1, thrust: true), configuration: configuration)
        }
        #expect(car.counterTurnBoostSeconds == 0)
    }

    @Test func flyingNoseFirstRearms() {
        let flown = burn(ship(heading: 0, armed: false))
        #expect(flown.counterBurnArmed)
    }

    @Test func aSideBurnOrASlowShipEarnsNothing() {
        #expect(burn(ship(heading: .pi / 2)).counterBurnArmed)
        #expect(burn(ship(heading: .pi, speed: 0.3)).counterBurnArmed)
    }

    @Test func coastingFlippedKeepsTheArm() {
        let coasted = TrackEngine.fly(ship(heading: .pi), control: PlayerInput(tick: 0, torque: 0, thrust: false), configuration: configuration)
        #expect(coasted.counterBurnArmed)
    }

    @Test func theArmRidesTheWire() {
        var race = TrackEngine(track: TrackCatalog.track(id: "oval"), configuration: configuration, laps: 2, pilots: 1)
        race.state.cars[0].counterBurnArmed = true
        let snapshot = RaceSnapshot(race.state)
        #expect(snapshot.state(deformation: race.state.deformation).cars[0].counterBurnArmed)
    }

    @Test func aHeadOnRailBounceEarnsNothing() {
        var engine = CloseRacingFixtures.engine(rivals: 1)
        engine.configuration.crashOutEnabled = false
        let arc = CloseRacingFixtures.straight
        CloseRacingFixtures.place(&engine, car: 0, arc: arc)
        CloseRacingFixtures.place(&engine, car: 1, arc: arc + 3)
        // Nose square into the left rail at speed, armed from flying nose-first.
        let s = engine.track.samples[engine.state.cars[0].sampleIndex]
        engine.state.cars[0].velocity = s.normal * 2
        engine.state.cars[0].heading = atan2(s.normal.y, s.normal.x)
        engine.state.cars[0].counterBurnArmed = true
        var bounced = false
        for _ in 0 ..< 120 {
            engine.step(inputs: [0: PlayerInput(tick: engine.state.tick, torque: 0, thrust: true)])
            let car = engine.state.cars[0]
            if simd_dot(car.velocity, s.normal) < 0 { bounced = true; break }
        }
        #expect(bounced)
        #expect(!engine.state.cars[0].counterBurnArmed)
    }

    @Test func aBoltHitCostsHull() {
        var engine = CloseRacingFixtures.engine(rivals: 1)
        let arc = CloseRacingFixtures.straight
        CloseRacingFixtures.place(&engine, car: 0, arc: arc - 1, speed: 2)
        CloseRacingFixtures.place(&engine, car: 1, arc: arc, speed: 2)
        let target = engine.state.cars[1]
        let s = engine.track.samples[target.sampleIndex]
        engine.state.bolts = [Bolt(owner: 0, position: target.position - s.tangent * 0.05,
            velocity: target.velocity + s.tangent * engine.configuration.boltSpeed, sampleIndex: target.sampleIndex, ticksLeft: 40)]
        var events: [TrackEvent] = []
        engine.flyBolts(events: &events)
        #expect(engine.state.bolts.isEmpty)
        #expect(engine.state.cars[1].damage > 0.02, "damage \(engine.state.cars[1].damage)")
        #expect(engine.state.cars[0].damage == 0)
    }
}
