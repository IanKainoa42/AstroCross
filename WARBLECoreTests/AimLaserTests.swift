import simd
import Testing
@testable import WARBLECore

/// Ian 2026-12-27: a weapon's first tap only lights its targeting laser, for
/// every board to see; the second fires. "At least there's a warning."
@Suite struct AimLaserTests {
    private static var ship: CarState { CarState(position: .zero, heading: 0, sampleIndex: 0) }

    private static func pull(_ car: inout CarState, _ trigger: inout TrackEngine.Trigger, fire: Bool = false, rope: Bool = false,
                             held: Bool = false, auto: Bool = false, _ c: TrackConfiguration) -> TrackEngine.TriggerPull {
        TrackEngine.pullTrigger(&car, trigger: &trigger, control: PlayerInput(tick: 0, torque: 0, thrust: false, fire: fire, rope: rope),
                                roped: false, held: held, weaponsCold: false, auto: auto, configuration: c)
    }

    private static func isBolt(_ pull: TrackEngine.TriggerPull) -> Bool { if case .bolt = pull { true } else { false } }
    private static func isRope(_ pull: TrackEngine.TriggerPull) -> Bool { if case .rope = pull { true } else { false } }

    @Test func theFirstTapLightsTheLaserAndTheSecondFires() {
        let c = TrackTuningSnapshot.defaults.configuration
        #expect(c.aimLaser)
        var car = Self.ship, trigger = TrackEngine.Trigger()
        #expect(Self.pull(&car, &trigger, fire: true, c) == .none)
        #expect(car.aim == 1 && car.boltAmmo == CarState.raceAmmo)
        _ = Self.pull(&car, &trigger, c)
        // Too soon: the laser has not been seen yet.
        #expect(Self.pull(&car, &trigger, fire: true, c) == .none)
        for _ in 0 ..< 40 { _ = Self.pull(&car, &trigger, c) }
        #expect(Self.isBolt(Self.pull(&car, &trigger, fire: true, c)))
        #expect(car.aim == 0 && car.boltAmmo == CarState.raceAmmo - 1)
    }

    @Test func theBeamTakesATapThenAHold() {
        let c = TrackTuningSnapshot.defaults.configuration
        var car = Self.ship, trigger = TrackEngine.Trigger()
        // Holding the first press only keeps the laser on.
        for _ in 0 ..< 60 { #expect(Self.pull(&car, &trigger, rope: true, c) == .none) }
        #expect(car.aim == 2 && car.lassoAmmo == CarState.raceAmmo)
        // A finger rocking off the pad for a frame has not tapped again.
        _ = Self.pull(&car, &trigger, c)
        for _ in 0 ..< 30 { #expect(Self.pull(&car, &trigger, rope: true, c) == .none) }
        for _ in 0 ..< TrackEngine.tapGap + 1 { _ = Self.pull(&car, &trigger, c) }
        #expect(Self.isRope(Self.pull(&car, &trigger, rope: true, c)))
        #expect(car.aim == 0 && car.lassoAmmo == CarState.raceAmmo - 1)
    }

    @Test func theLaserGoesDarkByItself() {
        let c = TrackTuningSnapshot.defaults.configuration
        var car = Self.ship, trigger = TrackEngine.Trigger()
        _ = Self.pull(&car, &trigger, fire: true, c)
        for _ in 0 ..< Int(c.aimHoldSeconds / c.stepDuration) + 2 { _ = Self.pull(&car, &trigger, c) }
        #expect(car.aim == 0)
    }

    @Test func aBotsLaserShowsBeforeItFires() {
        let c = TrackTuningSnapshot.defaults.configuration
        var car = Self.ship, trigger = TrackEngine.Trigger()
        #expect(Self.pull(&car, &trigger, fire: true, auto: true, c) == .none)
        var shown = 0
        while car.aim == 1, shown < 200 {
            shown += 1
            if Self.isBolt(Self.pull(&car, &trigger, auto: true, c)) { break }
        }
        #expect(abs(Double(shown) * c.stepDuration - c.aimWarnSeconds) < 0.02, "\(shown) ticks")
    }

    @Test func nothingLeftToThrowIsNothingToFightBackWith() {
        let c = TrackTuningSnapshot.defaults.configuration
        var car = Self.ship, trigger = TrackEngine.Trigger()
        car.boltAmmo = 0
        car.lassoAmmo = 0
        #expect(Self.pull(&car, &trigger, fire: true, held: true, c) == .none)
        _ = Self.pull(&car, &trigger, held: true, c)
        #expect(Self.pull(&car, &trigger, rope: true, held: true, c) == .none)
        car.lassoAmmo = 1
        _ = Self.pull(&car, &trigger, held: true, c)
        #expect(Self.pull(&car, &trigger, rope: true, held: true, c) == .counter(zap: false))
        #expect(car.lassoAmmo == 0)
    }

    @Test func theLaserRidesTheSnapshotBesideTheTilt() {
        var state = TrackState(cars: [Self.ship, Self.ship, Self.ship], lapsToWin: 2, deformation: RailDeformation(sampleCount: 8), rutMap: TrackRutMap(sampleCount: 8))
        state.cars[0].aim = 1; state.cars[0].grind.tilt = -0.6
        state.cars[1].aim = 2; state.cars[1].grind.tilt = 0.6
        let back = RaceSnapshot(state).state(deformation: state.deformation).cars
        #expect(back.map(\.aim) == [1, 2, 0])
        #expect(abs(back[0].grind.tilt + 0.6) < 1e-5 && abs(back[1].grind.tilt - 0.6) < 1e-5 && back[2].grind.tilt == 0)
    }

    @Test func theHandicapRidesTheSnapshotBesideTheLaser() {
        var state = TrackState(cars: [Self.ship, Self.ship, Self.ship], lapsToWin: 2, deformation: RailDeformation(sampleCount: 8), rutMap: TrackRutMap(sampleCount: 8))
        state.cars[0].aim = 2; state.cars[0].grind.tilt = -1; state.cars[0].trail = 1
        state.cars[1].aim = 1; state.cars[1].grind.tilt = 1; state.cars[1].trail = 7.0 / 15
        let back = RaceSnapshot(state).state(deformation: state.deformation).cars
        #expect(back.map(\.aim) == [2, 1, 0])
        #expect(abs(back[0].trail - 1) < 1e-9 && abs(back[1].trail - 7.0 / 15) < 1e-9 && back[2].trail == 0)
        #expect(abs(back[0].grind.tilt + 1) < 1e-4 && abs(back[1].grind.tilt - 1) < 1e-4)
    }
}

extension AimLaserTests {
    /// Through the whole engine, as a pilot presses: one press of either pad,
    /// however long it is held, fires nothing.
    @Test(arguments: [true, false]) func onePressNeverFiresInARace(bolt: Bool) {
        var tuning = TrackTuningSnapshot.defaults
        tuning.rivalCount = 3
        var race = TrackEngine(track: tuning.track, configuration: tuning.configuration, laps: 3, pilots: 1)
        race.state.phase = .racing
        var fired = 0
        for tick in 0 ..< 200 {
            race.step(input: PlayerInput(tick: UInt64(tick), torque: 0, thrust: true, fire: bolt && tick < 90, rope: !bolt && tick < 90))
            for event in race.lastEvents {
                if case .boltFired(car: 0, _) = event { fired += 1 }
                if case .ropeCast(car: 0, _, _, _) = event { fired += 1 }
            }
            if tick == 30 { #expect(race.state.cars[0].aim == (bolt ? 1 : 2)) }
        }
        #expect(fired == 0)
        #expect(race.state.cars[0].boltAmmo == CarState.raceAmmo && race.state.cars[0].lassoAmmo == CarState.raceAmmo)
    }
}
