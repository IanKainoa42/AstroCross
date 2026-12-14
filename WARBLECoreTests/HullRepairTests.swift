import Foundation
import Testing
@testable import WARBLECore

/// Hull repair (Ian 2026-12-14: "ways to regenerate health", "every race
/// should regenerate some health", "so you don't blow up right after the
/// countdown"): a pit stop between races with a floor, a repair each lap, and
/// a hull that knits back when left alone.
@Suite("Hull repair") struct HullRepairTests {
    private var configuration: TrackConfiguration { TrackTuningSnapshot.defaults.configuration }

    @Test func theDefaultsRepairAndEveryOtherSettingStaysOff() {
        let tuning = TrackTuningSnapshot.defaults
        #expect(tuning.repairPerRace == 0.25)
        #expect(tuning.startHealthFloor == 0.5)
        #expect(tuning.lapRepair == 0.1)
        #expect(tuning.selfRepairRate == 0.01)
        let on = tuning.configuration
        #expect(on.repairPerRace == 0.25 && on.startHealthFloor == 0.5 && on.lapRepair == 0.1 && on.selfRepairRate == 0.01)
        // A bare configuration repairs nothing: only Race Tuning turns it on.
        let bare = TrackConfiguration()
        #expect(bare.repairedForRace(damage: 0.7) == 0.7)
        // No hull damage, nothing to repair.
        var off = tuning
        off.hullDamage = false
        #expect(off.configuration.repairPerRace == 0 && off.configuration.lapRepair == 0 && off.configuration.selfRepairRate == 0)
    }

    @Test func aRaceRestoresAQuarterAndNeverStartsBelowHalf() {
        let c = configuration
        #expect(c.repairedForRace(damage: 0) == 0)
        // 80% health (20% worn) -> full.
        #expect(abs(c.repairedForRace(damage: 0.2) - 0) < 1e-9)
        // 50% health -> 75%.
        #expect(abs(c.repairedForRace(damage: 0.5) - 0.25) < 1e-9)
        // 30% health (70% worn): +25% is 55%, over the floor.
        #expect(abs(c.repairedForRace(damage: 0.7) - 0.45) < 1e-9)
        // The ship that blew up on the first touch: 2% health -> the floor.
        #expect(abs(c.repairedForRace(damage: 0.98) - 0.5) < 1e-9)
        #expect(abs(c.repairedForRace(damage: 1) - 0.5) < 1e-9)
        // Never makes a hull worse, and shrugs off nonsense.
        #expect(c.repairedForRace(damage: .nan) == 0)
        #expect(c.repairedForRace(damage: -3) == 0)
        var strict = c
        strict.repairPerRace = 0
        strict.startHealthFloor = 0
        #expect(strict.repairedForRace(damage: 0.9) == 0.9)
    }

    @Test func everyShipOnTheGridGoesThroughThePitStop() {
        var tuning = TrackTuningSnapshot.defaults
        tuning.rivalCount = 3
        let carried = [0.98, 0.9, 0.4, 0.0]
        let race = TrackEngine(track: tuning.track, configuration: tuning.configuration, laps: 2, pilots: 1, damage: carried)
        for (index, car) in race.state.cars.enumerated() {
            #expect(car.damage <= 0.5 + 1e-9, "car \(index) starts with \(car.damage) wear")
            #expect(car.damage <= carried[index] + 1e-9)
            #expect(car.damageSeen == car.damage)
        }
        #expect(abs(race.state.cars[2].damage - 0.15) < 1e-9)
        // No carried wear (a first race): untouched.
        let fresh = TrackEngine(track: tuning.track, configuration: tuning.configuration, laps: 2, pilots: 1)
        #expect(fresh.state.cars.allSatisfy { $0.damage == 0 })
    }

    @Test func aHullLeftAloneKnitsBackAndAHitRestartsTheWait() {
        let c = configuration
        var car = CarState(position: .zero, heading: 0, sampleIndex: 0)
        car.damage = 0.5
        car.damageSeen = 0.5
        let dt = c.stepDuration
        // Inside the delay nothing mends.
        for _ in 0 ..< Int((c.selfRepairDelay - 0.5) / dt) { TrackEngine.selfRepair(&car, configuration: c) }
        #expect(car.damage == 0.5)
        // Past it, a point a second.
        for _ in 0 ..< Int(((0.5 + 2) / dt).rounded()) { TrackEngine.selfRepair(&car, configuration: c) }
        #expect(abs(car.damage - (0.5 - 0.02)) < 0.002, "after two seconds of repair: \(car.damage)")
        // A hit restarts the wait.
        car.damage += 0.1
        TrackEngine.selfRepair(&car, configuration: c)
        #expect(car.calmSeconds == 0)
        let hurt = car.damage
        for _ in 0 ..< Int((c.selfRepairDelay - 0.5) / dt) { TrackEngine.selfRepair(&car, configuration: c) }
        #expect(car.damage == hurt)
        // A flagged ship is not mended, and a rate of zero never mends.
        var done = car
        done.finishSeconds = 30
        done.calmSeconds = 99
        TrackEngine.selfRepair(&done, configuration: c)
        #expect(done.damage == hurt)
        var off = c
        off.selfRepairRate = 0
        car.calmSeconds = 99
        TrackEngine.selfRepair(&car, configuration: off)
        #expect(car.damage == hurt)
    }

    @Test func aLapMendsTheHullAndTheGuestFliesItTheSameWay() {
        var tuning = OnlineSeating.raceTuning(TrackTuningSnapshot.defaults, pilots: 1)
        tuning.trackID = "oval"
        tuning.rivalCount = 0
        tuning.laps = 99
        tuning.crashOutMode = false
        var engine = TrackEngine(track: tuning.track, configuration: tuning.configuration, laps: 99, pilots: 1)
        engine.state.phase = .racing
        engine.state.elapsed = 10
        engine.state.cars[0].damage = 0.6
        engine.state.cars[0].damageSeen = 0.6
        var ship = engine.state.cars[0]
        var arms = TrackEngine.ShipArms()
        let configuration = tuning.configuration
        var mended = false
        for tick in 0 ..< 120 * 70 {
            let input = TrackEngine.paceCommand(track: tuning.track, car: ship, configuration: configuration,
                                                pace: configuration.rivalPace, tick: UInt64(tick))
            let stepped = TrackEngine.stepShip(
                ship, control: input, track: tuning.track, configuration: configuration,
                deformation: engine.state.deformation, rutMap: engine.state.rutMap, phase: engine.state.phase,
                arms: &arms, weaponsCold: false, field: engine.state.cars)
            engine.step(input: input)
            ship = stepped.car
            #expect(ship == engine.state.cars[0], "the guest's hull left the host's at tick \(tick)")
            if ship != engine.state.cars[0] { return }
            if ship.lapsCompleted >= 1 { mended = true }
        }
        #expect(mended, "the pilot never got round")
        #expect(engine.state.cars[0].damage < 0.6)
    }

    @MainActor @Test func theSettingsPersistAndResetLikeTheOthers() throws {
        let suite = "HullRepairTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = TrackTuningStore(defaults: defaults)
        #expect(store.repairPerRace == 0.25 && store.startHealthFloor == 0.5)
        store.repairPerRace = 0.4
        store.startHealthFloor = 0.6
        store.lapRepair = 0.2
        store.selfRepairRate = 0.02
        let reopened = TrackTuningStore(defaults: defaults)
        #expect(reopened.snapshot.repairPerRace == 0.4)
        #expect(reopened.snapshot.startHealthFloor == 0.6)
        #expect(reopened.snapshot.lapRepair == 0.2)
        #expect(reopened.snapshot.selfRepairRate == 0.02)
        reopened.reset()
        #expect(reopened.snapshot.repairPerRace == TrackTuningSnapshot.defaultRepairPerRace)
        // Wild values are held in range.
        let wild = TrackTuningSnapshot(repairPerRace: 9, startHealthFloor: -1, lapRepair: .nan, selfRepairRate: .infinity)
        #expect(wild.repairPerRace == 1 && wild.startHealthFloor == 0)
        #expect(wild.lapRepair == TrackTuningSnapshot.defaultLapRepair)
        #expect(wild.selfRepairRate == TrackTuningSnapshot.defaultSelfRepairRate)
    }
}
