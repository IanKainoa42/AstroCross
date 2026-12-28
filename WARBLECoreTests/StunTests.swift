import Foundation
import simd
import Testing
@testable import WARBLECore

@Suite struct StunTests {
    private typealias F = CloseRacingFixtures

    /// Car 1 on the straight, shot from behind along the track.
    private func shot(speed: Double = 2, heading: Double? = nil, across: Double = 0) -> (TrackEngine, [TrackEvent]) {
        var race = F.engine()
        F.place(&race, car: 0, arc: F.straight - 1, speed: 2)
        F.place(&race, car: 1, arc: F.straight, speed: speed, heading: heading)
        let target = race.state.cars[1]
        let s = race.track.samples[target.sampleIndex]
        race.state.bolts = [Bolt(owner: 0, position: target.position - s.tangent * 0.05 + s.normal * across,
                                 velocity: s.tangent * (2 + race.configuration.boltSpeed),
                                 sampleIndex: target.sampleIndex, ticksLeft: 40)]
        var events: [TrackEvent] = []
        race.flyBolts(events: &events)
        return (race, events)
    }

    private func tangentHeading(_ race: TrackEngine) -> Double {
        let s = race.track.samples[race.track.sampleIndex(atArcLength: F.straight)]
        return atan2(s.tangent.y, s.tangent.x)
    }

    @Test func aBoltTakesTheSteeringAway() {
        let (hit, _) = shot()
        #expect(hit.state.cars[1].stunSeconds == hit.configuration.boltStunSeconds)
        var steering = hit, coasting = hit
        steering.state.cars[1].spin = 0
        coasting.state.cars[1].spin = 0
        for _ in 0 ..< 12 {
            steering.step(input: .idle(tick: 0), rivalInputs: [PlayerInput(tick: 0, torque: 1, thrust: false)])
            coasting.step(input: .idle(tick: 0), rivalInputs: [.idle(tick: 0)])
        }
        #expect(abs(steering.state.cars[1].heading - coasting.state.cars[1].heading) < 1e-9)
    }

    @Test func whereTheBoltLandsSetsTheWayTheShipSwings() {
        let (left, _) = shot(across: 0.03)
        let (right, _) = shot(across: -0.03)
        #expect(left.state.cars[1].spin * right.state.cars[1].spin < 0)
        #expect(abs(left.state.cars[1].spin) > left.configuration.boltSpin * 0.25)
    }

    @Test func noseToNoseIsAKillShotButATailHitIsNot() {
        let (tail, _) = shot()
        #expect(!tail.state.cars[1].wrecked)
        let heading = tangentHeading(tail) + .pi
        let (headOn, events) = shot(speed: -1.5, heading: heading)
        #expect(headOn.state.cars[1].wrecked)
        #expect(events.contains { if case .boltHit(car: 0, target: 1, position: _) = $0 { return true }; return false })
        let (parked, _) = shot(speed: 0, heading: heading)
        #expect(!parked.state.cars[1].wrecked, "a sitting ship is not flying into it")
    }

    private func held(gap: Double) -> TrackEngine {
        var race = F.engine()
        race.configuration.aimLaser = false  // one press fires: this is not about the targeting laser
        F.place(&race, car: 0, arc: F.straight - gap, speed: 0)
        F.place(&race, car: 1, arc: F.straight, speed: 0)
        race.step(input: PlayerInput(tick: 0, torque: 0, thrust: false, rope: true), rivalInputs: [.idle(tick: 0)])
        #expect(race.state.ropes.first?.target == .car(1))
        return race
    }

    @Test func aZappedHolderIsStunnedUntilTheEngineRelights() {
        var race = held(gap: 0.5)
        var zap = PlayerInput.idle(tick: 0)
        zap.fire = true
        race.step(input: PlayerInput(tick: 0, torque: 0, thrust: false, rope: true), rivalInputs: [zap])
        #expect(race.state.cars[0].stunSeconds > 2)
        for _ in 0 ..< 400 {
            race.step(input: .idle(tick: 0), rivalInputs: [.idle(tick: 0)])
            if race.lastEvents.contains(.relit(car: 0)) { break }
            #expect(race.state.cars[0].stunSeconds > 0)
        }
        #expect(race.state.cars[0].stunSeconds == 0)
    }

    private func slung(gap: Double) -> CarState {
        var race = held(gap: gap)
        var sling = PlayerInput.idle(tick: 0)
        sling.rope = true
        race.step(input: PlayerInput(tick: 0, torque: 0, thrust: false, rope: true), rivalInputs: [sling])
        return race.state.cars[0]
    }

    @Test func aSlingWhipsTheHolderHarderTheTighterTheLine() {
        let slack = slung(gap: 0.4), tight = slung(gap: 1.8)
        #expect(tight.stunSeconds > slack.stunSeconds)
        #expect(abs(tight.spin) > abs(slack.spin) + 5)
        #expect(simd_length(tight.velocity) > simd_length(slack.velocity))
    }

    private func wreckedByARearEnder(stunned: Bool) -> Bool {
        var race = F.engine()
        F.place(&race, car: 0, arc: F.straight - 0.5, speed: race.configuration.crashOutClosingSpeed * 0.8)
        F.place(&race, car: 1, arc: F.straight, speed: 0)
        if stunned { race.state.cars[1].stunSeconds = 2 }
        for _ in 0 ..< 30 { race.step(input: .idle(tick: 0), rivalInputs: [.idle(tick: 0)]) }
        return race.state.cars[1].wrecked
    }

    @Test func aStunnedShipCrashesSooner() {
        #expect(!wreckedByARearEnder(stunned: false))
        #expect(wreckedByARearEnder(stunned: true))
    }
}
