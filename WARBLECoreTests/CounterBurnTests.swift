import Foundation
import simd
import Testing
@testable import WARBLECore

/// The counter-burn (Ian, 2026-10-28): swing the nose round against the
/// travel and burn, and the first tick pays a small kick, once per flip.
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

    @Test func aFlippedBurnKicksOnce() {
        let plain = burn(ship(heading: .pi, armed: false))
        let kicked = burn(ship(heading: .pi))
        let kick = plain.velocity.x - kicked.velocity.x
        #expect(abs(kick - configuration.counterBurnKick) < 0.02)
        #expect(!kicked.counterBurnArmed)
        // Held on, the next tick is a plain burn.
        let next = burn(kicked)
        let plainNext = burn(plain)
        #expect(abs((kicked.velocity.x - next.velocity.x) - (plain.velocity.x - plainNext.velocity.x)) < 0.02)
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
