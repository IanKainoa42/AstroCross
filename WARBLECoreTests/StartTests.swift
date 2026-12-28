import Foundation
import Testing
import simd
@testable import WARBLECore

@Suite("The start") struct StartTests {
    private func engine(rivals: Int = 3, pilots: Int = 1, grid: [Int]? = nil, hold: Double = 0) -> TrackEngine {
        var tuning = TrackTuningSnapshot.defaults
        tuning.rivalCount = rivals
        return TrackEngine(
            track: tuning.track, configuration: tuning.configuration, laps: 2,
            pilots: pilots, grid: grid, startHold: hold
        )
    }

    /// Steps until the green, holding `thrust` on the pilot's pads.
    private func toTheGreen(_ race: inout TrackEngine, thrust: Bool = false) -> [TrackEvent] {
        var tick: UInt64 = 0
        while race.state.phase == .countdown {
            race.step(input: PlayerInput(tick: tick, torque: 0, thrust: thrust))
            tick += 1
        }
        return race.lastEvents
    }

    private func launches(_ events: [TrackEvent]) -> [(car: Int, grade: LaunchGrade)] {
        events.compactMap { if case let .launch(car, grade, _) = $0 { (car, grade) } else { nil } }
    }

    /// The pilot's ship after `seconds` of racing, on the gas from
    /// `reaction` after the green.
    private func launched(at reaction: Double, seconds: Double) -> CarState {
        var race = engine(rivals: 0)
        _ = toTheGreen(&race)
        let dt = race.configuration.stepDuration
        for tick in 0 ..< Int((seconds / dt).rounded()) {
            race.step(input: PlayerInput(tick: UInt64(tick), torque: 0, thrust: Double(tick + 1) * dt >= reaction))
        }
        return race.state.cars[0]
    }

    // MARK: Grid

    @Test func theDefaultGridIsTheOldOne() {
        // Rivals in pace order ahead, pilots behind them, the host last.
        #expect(StartingGrid.order(field: 4, pilots: 1) == [1, 2, 3, 0])
        #expect(StartingGrid.order(field: 4, pilots: 3) == [3, 2, 1, 0])
        #expect(StartingGrid.order(field: 1, pilots: 1) == [0])
    }

    @Test func theLastRacesWinnerStartsLast() {
        var series = GrandPrix(rounds: 4, cars: 4)
        series.record([2, 0, 3, 1])
        #expect(StartingGrid.order(field: 4, pilots: 1, series: series) == [1, 3, 0, 2])
        // The latest round, not the table.
        series.record([0, 1, 2, 3])
        #expect(StartingGrid.order(field: 4, pilots: 1, series: series) == [3, 2, 1, 0])
        // No race flown yet: the old grid.
        #expect(StartingGrid.order(field: 4, pilots: 1, series: GrandPrix(rounds: 4, cars: 4)) == [1, 2, 3, 0])
        // A finished series, or a plain race, grids the next one too, and
        // the reverse survives the restart.
        let done = GrandPrix(rounds: 1, cars: 4, results: [[2, 0, 3, 1]])
        #expect(StartingGrid.order(field: 4, pilots: 1, series: done) == [1, 3, 0, 2])
        #expect(StartingGrid.order(field: 4, pilots: 1, series: done.restarted()) == [1, 3, 0, 2])
        // A race on another field size never seats this one.
        #expect(StartingGrid.order(field: 5, pilots: 1, series: series) == [1, 2, 3, 4, 0])
    }

    @Test func theGridIsFourAbreastAndClear() {
        for id in ["oval", "bristler", "warble", "wigglywoo"] {
            let track = TrackCatalog.track(id: id)
            let radius = TrackConfiguration().shipRadius
            let slots = (0 ..< 12).map { track.gridSlot($0, shipRadius: radius).position }
            for a in slots.indices {
                for b in slots.indices where b > a {
                    #expect(simd_distance(slots[a], slots[b]) > radius * 2.5, "\(id): slots \(a) and \(b) touch")
                }
            }
            // The front row spans the road, not a lane down the middle.
            #expect(simd_distance(slots[0], slots[3]) > 0.35, "\(id): front row is bunched")
        }
    }

    /// Ian, 2026-12-20: "We should start way further back. There should be
    /// 2 to 3 times more distance between each racer", with the bigger gaps
    /// at the back, where the last race's winner starts.
    @Test func theGridStartsWellBackWithGapsThatOpenTowardTheBack() {
        let track = TrackCatalog.track(id: "warble")
        let radius = TrackConfiguration().shipRadius
        let backs = (0 ... TrackEngine.maximumRivals).map { slot in
            track.totalLength - track.samples[track.gridSlot(slot, shipRadius: radius).sampleIndex].arcLength
        }
        // Pole sits well back of the line (was 0.16).
        #expect(backs[0] > 0.5)
        // The old grid put a ship every 0.25 along the lap; b207 brought the
        // strung-out one in a tenth.
        let gaps = zip(backs.dropFirst(), backs).map { $0 - $1 }
        for gap in gaps {
            #expect(gap > 1.8 * 0.25 && gap < 2.7 * 0.25 + 0.03, "gap \(gap)")
        }
        // Each gap at least as long as the one in front, to a sample.
        for (front, behind) in zip(gaps, gaps.dropFirst()) {
            #expect(behind > front - 0.02)
        }
        #expect(gaps.last! > gaps.first! * 1.25)
    }

    @Test(arguments: ["snapback", "soggygram", "oval"])
    func aShortLapPacksTheGridIn(trackID: String) {
        let track = TrackCatalog.track(id: trackID)
        let radius = TrackConfiguration().shipRadius
        let last = track.gridSlot(TrackEngine.maximumRivals, shipRadius: radius)
        let back = track.totalLength - track.samples[last.sampleIndex].arcLength
        #expect(back <= TrackGeometry.gridLapShare * track.totalLength + 0.05)
    }

    @Test func aPilotQualifiesOnTheirForm() {
        #expect(StartingGrid.order(field: 5, pilots: 1, form: 0) == [0, 1, 2, 3, 4])
        #expect(StartingGrid.order(field: 5, pilots: 1, form: 0.5) == [1, 2, 0, 3, 4])
        #expect(StartingGrid.order(field: 5, pilots: 1, form: 1) == [1, 2, 3, 4, 0])
        // Form only seats a lone pilot; a table of pilots keeps the old grid.
        #expect(StartingGrid.order(field: 4, pilots: 2, form: 0) == [2, 3, 1, 0])
    }

    @Test func aFirstRaceSeatsThePilotAnywhere() {
        // Rivals keep pace order around whatever slot the pilot drew.
        #expect(StartingGrid.order(field: 5, pilotSlot: 0) == [0, 1, 2, 3, 4])
        #expect(StartingGrid.order(field: 5, pilotSlot: 2) == [1, 2, 0, 3, 4])
        #expect(StartingGrid.order(field: 5, pilotSlot: 4) == [1, 2, 3, 4, 0])
        #expect(StartingGrid.order(field: 1, pilotSlot: 0) == [0])
        for slot in 0 ..< 5 {
            #expect(StartingGrid.seats(StartingGrid.order(field: 5, pilotSlot: slot), field: 5))
        }
    }

    @Test func theEngineSeatsTheGridItIsGiven() {
        let race = engine(grid: [0, 3, 1, 2])
        let radius = race.configuration.shipRadius
        for (slot, car) in [0, 3, 1, 2].enumerated() {
            #expect(race.state.cars[car].position == race.track.gridSlot(slot, shipRadius: radius).position)
        }
        #expect(race.state.place(of: 0) == 1)
        // A grid that does not seat the field is ignored.
        let fallback = engine(grid: [0, 0, 1, 2])
        #expect(fallback.state.cars[0].position == race.track.gridSlot(3, shipRadius: radius).position)
    }

    @Test(arguments: TrackCatalog.all.map(\.id))
    func aFullGridFitsBehindTheLine(trackID: String) {
        var tuning = TrackTuningSnapshot.defaults
        tuning.trackID = trackID
        tuning.rivalCount = TrackEngine.maximumRivals
        let race = TrackEngine(track: tuning.track, configuration: tuning.configuration, laps: 2)
        let cars = race.state.cars
        for car in cars {
            #expect(car.lapProgress < 0 && car.lapProgress > -0.5)
        }
        for a in cars.indices {
            for b in cars.indices where b > a {
                #expect(simd_distance(cars[a].position, cars[b].position) > race.configuration.shipRadius * 2.5)
            }
        }
        // Pole really is in front: race order on the grid is slot order.
        #expect(race.state.standings == StartingGrid.order(field: cars.count, pilots: 1))
    }

    // MARK: Lights

    @Test func threeRedsThenAHeldGreen() {
        var race = engine(hold: 1.0)
        let configuration = race.configuration
        // 2.5 s staging (300 ticks) with the lights dark, then a red a second.
        #expect(TrackEngine.redLights(tick: 0, configuration: configuration) == 0)
        #expect(TrackEngine.redLights(tick: 290, configuration: configuration) == 0)
        #expect(TrackEngine.redLights(tick: 300, configuration: configuration) == 1)
        #expect(TrackEngine.redLights(tick: 430, configuration: configuration) == 2)
        #expect(TrackEngine.redLights(tick: 550, configuration: configuration) == 3)
        #expect(TrackEngine.redLights(tick: 700, configuration: configuration) == 3)
        _ = toTheGreen(&race)
        // Staging, three seconds of reds and one of hold.
        #expect(abs(Double(race.state.tick) * configuration.stepDuration - 6.5) < 0.02)
    }

    // MARK: Launch

    @Test func onTheGasAtTheGreenFloodsTheEngine() {
        var race = engine(rivals: 0)
        let events = toTheGreen(&race, thrust: true)
        #expect(launches(events).map(\.grade) == [.jumped])
        let dt = race.configuration.stepDuration
        var relit: Double?
        var burned = false
        // Held on the gas, it never catches until the engine gives in.
        for tick in 0 ..< Int(race.configuration.relightAutoSeconds / dt) + 2 {
            race.step(input: PlayerInput(tick: UInt64(tick), torque: 0, thrust: true))
            if relit == nil, race.lastEvents.contains(.relit(car: 0)) { relit = race.state.elapsed }
            if relit == nil, race.state.cars[0].thrusting { burned = true }
        }
        #expect(abs((relit ?? 0) - race.configuration.relightAutoSeconds) < 0.02)
        #expect(!burned, "a flooded engine burns nothing")
        for tick in 0 ..< 60 {
            race.step(input: PlayerInput(tick: UInt64(tick), torque: 0, thrust: true))
        }
        #expect(race.state.cars[0].speed > 0.1)
    }

    @Test func pumpingTheGasRelightsAFloodedEngine() {
        var race = engine()
        _ = toTheGreen(&race, thrust: true)
        let dt = race.configuration.stepDuration
        var relit: Double?
        // Off, on, off, on, off, on: three pumps in the first half second.
        for tick in 0 ..< Int(race.configuration.relightAutoSeconds / dt) {
            let gas = tick < 60 ? (tick / 10) % 2 == 1 : true
            race.step(input: PlayerInput(tick: UInt64(tick), torque: 0, thrust: gas))
            if relit == nil, race.lastEvents.contains(.relit(car: 0)) { relit = race.state.elapsed }
        }
        // Pumped early, it still owes the minimum flood.
        #expect(abs((relit ?? 0) - race.configuration.jumpStartStallSeconds) < 0.02)
    }

    @Test(arguments: [(0.1, LaunchGrade.perfect), (0.25, .good), (0.45, .late)])
    func aLaunchIsGradedOnTheReaction(reaction: Double, grade: LaunchGrade) {
        // The launch speeds were authored at collision radius 0.048; since 2026-12-21 the default
        // ship is 1.3x that, and at 1.3 the late launch leaves a hair faster.
        var tuning = TrackTuningSnapshot.defaults
        tuning.rivalCount = 3
        var configuration = tuning.configuration
        configuration.shipRadius = TrackConfiguration.unitShipRadius
        var race = TrackEngine(track: tuning.track, configuration: configuration, laps: 2)
        _ = toTheGreen(&race)
        let wait = Int((reaction / race.configuration.stepDuration).rounded())
        var events: [TrackEvent] = []
        for tick in 0 ..< wait + 1 {
            race.step(input: PlayerInput(tick: UInt64(tick), torque: 0, thrust: tick >= wait))
            events += race.lastEvents
        }
        #expect(launches(events).filter { $0.car == 0 }.map(\.grade) == [grade])
        let boost = race.configuration.launchBoost(reaction: race.state.elapsed)
        #expect(race.state.cars[0].speed > boost * 0.95)
        #expect(race.state.cars[0].speed < boost + 0.1)
    }

    @Test func theBoostIsPaidByTheMillisecond() {
        let configuration = TrackConfiguration()
        let boosts = stride(from: 0.0, through: 0.6, by: 0.05).map { configuration.launchBoost(reaction: $0) }
        #expect(zip(boosts, boosts.dropFirst()).allSatisfy { $0 > $1 || $1 == 0 })
        #expect(configuration.launchBoost(reaction: configuration.launchWindowSeconds) == 0)
        #expect(configuration.launchBoost(reaction: 1.0) == 0)
    }

    @Test func a100msLaunchLeavesA300msOneBehind() {
        // A second and a half in -- the run to the first corner -- the
        // 0.2 s between the reactions has grown to over 0.4 s of road.
        let sharp = launched(at: 0.1, seconds: 1.5), slow = launched(at: 0.3, seconds: 1.5)
        let behind = simd_distance(sharp.position, slow.position) / slow.speed
        #expect(behind > 0.4)
        #expect(sharp.lapProgress > slow.lapProgress)
    }

    @Test func aGuestIsGradedOnTheGreenItSaw() {
        // The press lands 0.3 s after the host's green, but the guest
        // pressed 0.12 s after the green reached its screen.
        var race = engine(rivals: 0)
        _ = toTheGreen(&race)
        let dt = race.configuration.stepDuration
        var reaction: Double?
        for tick in 0 ..< 60 {
            let on = Double(tick + 1) * dt >= 0.3
            race.step(input: PlayerInput(tick: UInt64(tick), torque: 0, thrust: on, launchReaction: on ? 0.12 : nil))
            for case let .launch(0, _, paid) in race.lastEvents { reaction = paid }
        }
        #expect(abs((reaction ?? 1) - 0.12) < 0.01)
    }

    @Test func aGuestsLatencyCreditIsCapped() {
        // Claimed reactions never beat a round trip of `launchLatencyCredit`,
        // nor come out slower than the press reached the host.
        #expect(TrackEngine.launchReaction(heard: 0.8, reported: 0.0) == 0.8 - TrackEngine.launchLatencyCredit)
        #expect(TrackEngine.launchReaction(heard: 0.2, reported: 0.5) == 0.2)
        #expect(TrackEngine.launchReaction(heard: 0.2, reported: nil) == 0.2)
        #expect(TrackEngine.launchReaction(heard: 0.1, reported: -1) == 0)
    }

    @Test func rivalsWaitOutTheirReaction() {
        var race = engine(rivals: 6)
        _ = toTheGreen(&race)
        let start = race.state.cars.map(\.position)
        race.step(input: .idle(tick: 0))
        for car in 1 ..< race.state.cars.count {
            #expect(simd_distance(race.state.cars[car].position, start[car]) < 1e-9)
        }
        // A second in, every rival is away: the slowest reaction is 0.5 s,
        // and one passed by a sharper starter may have to lift for it.
        for tick in 0 ..< 120 { race.step(input: .idle(tick: UInt64(tick))) }
        for car in 1 ..< race.state.cars.count {
            #expect(race.state.cars[car].speed > 0.05, "rival \(car) never launched")
        }
    }

    // MARK: Weapons

    @Test func weaponsAreColdOffTheLine() {
        var race = engine()
        race.configuration.aimLaser = false  // one press fires: this is not about the targeting laser
        _ = toTheGreen(&race)
        let cold = Int(race.configuration.weaponsColdSeconds / race.configuration.stepDuration)
        for tick in 0 ..< cold - 1 {
            race.step(input: PlayerInput(tick: UInt64(tick), torque: 0, thrust: true, fire: tick % 2 == 0))
            #expect(!race.lastEvents.contains { if case .boltFired(0, _) = $0 { true } else { false } })
        }
        #expect(TrackEngine.weaponsColdSecondsRemaining(state: race.state, configuration: race.configuration) > 0)
        // Past the seconds, the opening lap still holds them (Ian, 2026-10-28).
        for tick in 0 ..< 10 {
            race.step(input: PlayerInput(tick: UInt64(tick), torque: 0, thrust: true, fire: tick % 2 == 0))
            #expect(!race.lastEvents.contains { if case .boltFired(0, _) = $0 { true } else { false } })
        }
        #expect(TrackEngine.firstLapCold(race.state))
        // Someone starts lap two: live for everyone.
        race.state.cars[1].lapsCompleted = 1
        var fired = false
        for tick in 0 ..< 10 {
            race.step(input: PlayerInput(tick: UInt64(tick), torque: 0, thrust: true, fire: tick % 2 == 0))
            fired = fired || race.lastEvents.contains { if case .boltFired(0, _) = $0 { true } else { false } }
        }
        #expect(fired)
        #expect(TrackEngine.weaponsColdSecondsRemaining(state: race.state, configuration: race.configuration) == 0)
    }

    // MARK: Form

    @Test func formIsTheLastFewFinishes() {
        var form = PilotForm()
        #expect(form.rating == nil)
        form.record(place: 1, field: 1)
        #expect(form.rating == nil, "a time trial says nothing about a grid")
        form.record(place: 1, field: 5)
        form.record(place: 5, field: 5)
        #expect(form.rating == 0.5)
        for _ in 0 ..< PilotForm.racesKept { form.record(place: 1, field: 5) }
        #expect(form.rating == 0)
        #expect(form.recent.count == PilotForm.racesKept)
    }

    @Test func aLaunchCrossesTheWire() throws {
        let codec = WireCodec()
        let events: [TrackEvent] = [.launch(car: 2, grade: .perfect, reaction: 0.123), .relit(car: 2)]
        let data = try codec.encode(WireEnvelope(sequence: 1, payload: .events(events)))
        #expect(try codec.decode(data).payload == .events(events))
        #expect(events.localized(for: 2) == [.launch(car: 0, grade: .perfect, reaction: 0.123), .relit(car: 0)])
    }
}
