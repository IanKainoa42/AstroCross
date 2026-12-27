import Foundation
import Testing
import simd
@testable import WARBLECore

/// The shared clock is the track's, averaged over the live humans (Ian
/// 2026-12-06), each guest read where their screen has them; each pilot's own
/// slow motion is their own road alone (`LocalClock`).
@Suite("Road clock")
struct RoadClockTests {
    typealias Slow = SlowMotionTests

    /// Two humans parked: car 0 on `a`, car 1 on `b`.
    static func engine(_ a: Int, _ b: Int, pilots: Int = 2) -> TrackEngine {
        var engine = Slow.racing(pilots: pilots)
        Slow.park(&engine, car: 0, at: a)
        Slow.park(&engine, car: 1, at: b)
        return engine
    }

    static func target(_ engine: TrackEngine, leads: [Double] = []) -> Double {
        TrackEngine.timeScaleTarget(
            state: engine.state, track: engine.track, configuration: engine.configuration, pilots: engine.humanSeats, leads: leads
        )
    }

    @Test("One human in a hairpin and one on a straight set the mean, not the min")
    func theAverageIsNotTheMinimum() {
        let engine = Self.engine(Slow.openSample(Slow.sprintTrack), Slow.zoneSample(Slow.sprintTrack))
        let zone = engine.track.sprintZone
        let sharp = zone[engine.state.cars[0].sampleIndex]
        let open = zone[engine.state.cars[1].sampleIndex]
        #expect(sharp < 0.01 && open > 0.99)
        let span = engine.configuration.sprintSpeed - TrackEngine.cornerClock
        let mean = TrackEngine.cornerClock + span * (sharp + open) / 2
        let min = TrackEngine.cornerClock + span * Swift.min(sharp, open)
        #expect(abs(Self.target(engine) - mean) < 1e-12, "got \(Self.target(engine)) want \(mean)")
        #expect(Self.target(engine) > min + 0.15)
    }

    @Test("Three humans average their roads; a lone human is their own road")
    func manyAndOne() {
        let track = Slow.sprintTrack
        let mid = Slow.partialSprint(track)!
        var engine = Slow.racing(pilots: 3)
        let open = Slow.zoneSample(track), sharp = Slow.openSample(track)
        Slow.park(&engine, car: 0, at: open)
        Slow.park(&engine, car: 1, at: mid)
        Slow.park(&engine, car: 2, at: sharp)
        let z = track.sprintZone
        let span = engine.configuration.sprintSpeed - TrackEngine.cornerClock
        let want = TrackEngine.cornerClock + span * (z[open] + z[mid] + z[sharp]) / 3
        #expect(abs(Self.target(engine) - want) < 1e-12)
        var solo = Slow.racing(pilots: 1)
        Slow.park(&solo, car: 0, at: mid)
        #expect(abs(Self.target(solo) - (TrackEngine.cornerClock + span * z[mid])) < 1e-12)
    }

    @Test("Bots, wrecked and finished pilots stay out of the mean, and nobody racing is base speed")
    func whoCounts() {
        let track = Slow.sprintTrack
        let open = Slow.zoneSample(track), sharp = Slow.openSample(track)
        var engine = Self.engine(open, sharp)
        let base = engine.configuration.baseSpeed
        engine.state.cars[1].wrecked = true
        #expect(abs(Self.target(engine) - engine.configuration.sprintSpeed) < 1e-12, "a wreck drops out")
        engine.state.cars[1].wrecked = false
        engine.state.cars[1].finishSeconds = 30
        #expect(abs(Self.target(engine) - engine.configuration.sprintSpeed) < 1e-12, "a finisher drops out")
        // Car 1 is a bot when only one seat is human.
        var botted = Self.engine(open, sharp, pilots: 1)
        #expect(abs(Self.target(botted) - botted.configuration.sprintSpeed) < 1e-12, "a bot never counts")
        botted.state.cars[0].wrecked = true
        #expect(Self.target(botted) == base)
        engine.state.cars[0].finishSeconds = 31
        #expect(Self.target(engine) == base)
    }

    @Test("The clock eases to the mean, and never starts below the lights' full speed")
    func easesToTheMean() {
        var engine = Self.engine(Slow.openSample(Slow.sprintTrack), Slow.zoneSample(Slow.sprintTrack))
        engine.state.timeScale = 1
        Slow.flyIdle(&engine, ticks: 120 * 6, pin: [(0, engine.state.cars[0].sampleIndex), (1, engine.state.cars[1].sampleIndex)])
        #expect(abs(engine.state.timeScale - (TrackEngine.fullClock + TrackEngine.cornerClock) / 2) < 0.01, "got \(engine.state.timeScale)")
    }

    @Test("The countdown is still full speed with a pilot in a hairpin")
    func countdownStaysUnscaled() {
        var engine = Self.engine(Slow.openSample(Slow.sprintTrack), Slow.openSample(Slow.sprintTrack))
        engine.state.phase = .countdown
        #expect(Self.target(engine) == TrackEngine.countdownClock)
    }

    // MARK: Lag

    /// The steepest drop in the road's straightness inside a placement
    /// window, over every built-in track: a sample and the one it falls to.
    static func straightIntoBend() -> (track: TrackGeometry, from: Int, to: Int)? {
        var best: (track: TrackGeometry, from: Int, to: Int, drop: Double)?
        for blueprint in TrackCatalog.builtInBlueprints {
            let track = TrackGeometry(blueprint: blueprint)
            let n = track.samples.count
            let zone = track.sprintZone
            for i in track.samples.indices {
                for k in 2 ... 28 {
                    let j = (i + k) % n
                    let drop = zone[i] - zone[j]
                    if drop > (best?.drop ?? 0.1) { best = (track, i, j, drop) }
                }
            }
        }
        return best.map { ($0.track, $0.from, $0.to) }
    }

    @Test("A guest's road is read where their screen has them, by their own latency")
    func lagLeadsTheRoad() throws {
        let found = try #require(Self.straightIntoBend())
        var config = TrackTuningSnapshot.defaults.configuration
        config.rivalCount = 1
        var engine = TrackEngine(track: found.track, configuration: config, laps: 3, pilots: 2)
        engine.state.phase = .racing
        engine.state.timeScale = 1
        let lead = 0.2
        let from = found.track.samples[found.from].point
        let to = found.track.samples[found.to].point
        // Placed the way the engine places a ship, so no lead means no move.
        let here = found.track.placement(of: from, near: found.from).sampleIndex
        for car in 0 ..< 2 {
            engine.state.cars[car].position = from
            engine.state.cars[car].sampleIndex = here
        }
        // Car 1 is carried to the bend inside `lead` seconds of game time.
        engine.state.cars[1].velocity = (to - from) / lead
        let none = Self.target(engine)
        let span = config.sprintSpeed - TrackEngine.cornerClock
        #expect(abs(none - (TrackEngine.cornerClock + span * found.track.sprintZone[here])) < 1e-12, "no lag reads the sample under both ships")
        let lagged = Self.target(engine, leads: [0, lead])
        #expect(lagged < none - 0.02, "the guest already in the bend pulls the mean down: \(lagged) vs \(none)")
        #expect(Self.target(engine, leads: [lead, 0]) == none, "car 0 is not moving, so its lag moves nothing")
        #expect(Self.target(engine, leads: [0, .nan]) == none, "a bad lead reads as none")
        #expect(Self.target(engine, leads: [0, 99]) == Self.target(engine, leads: [0, TrackEngine.maximumPilotLead]), "lag is capped")
    }

    @Test("Per-guest latency: each board is told apart, unmeasured cars read zero")
    func peerLatency() {
        var latency = PeerLatency()
        latency.record(100, from: "guest-a")
        latency.record(300, from: "guest-b")
        let seating = ["host": 0, "guest-a": 1, "guest-b": 2, "guest-c": 3]
        let leads = latency.leads(seating: seating, excluding: "host", cars: 5)
        #expect(leads.count == 5)
        #expect(leads[0] == 0 && leads[3] == 0 && leads[4] == 0)
        #expect(abs(leads[1] - 0.05) < 1e-12 && abs(leads[2] - 0.15) < 1e-12)
        latency.reset()
        #expect(latency.leads(seating: seating, excluding: "host", cars: 4) == [0, 0, 0, 0])
    }

    // MARK: Local presentation

    @Test("Your own screen follows your own road, whatever the rival is in")
    func localFollowsOwnRoad() {
        let track = Slow.sprintTrack
        let open = Slow.zoneSample(track), sharp = Slow.openSample(track)
        let mine = Self.engine(open, sharp)
        let theirs = Self.engine(sharp, open)
        let config = mine.configuration
        let straight = LocalClock.target(car: mine.state.cars[0], state: mine.state, track: track, configuration: config)
        let bend = LocalClock.target(car: theirs.state.cars[0], state: theirs.state, track: track, configuration: config)
        #expect(abs(straight - config.sprintSpeed) < 1e-12, "own straight is full speed with a rival in a hairpin")
        #expect(abs(bend - TrackEngine.cornerClock) < 1e-12, "own bend is half speed with a rival on a straight")
        // The shared clock is the same either way: the table's mean.
        #expect(abs(Self.target(mine) - Self.target(theirs)) < 1e-12)
        // The rival's move changes nothing on this screen.
        var moved = mine
        Slow.park(&moved, car: 1, at: open)
        #expect(LocalClock.target(car: moved.state.cars[0], state: moved.state, track: track, configuration: config) == straight)
    }

    @Test("Out of the race, or watching, the screen feels the shared clock; the lights are full speed")
    func localFallbacks() {
        let track = Slow.sprintTrack
        var engine = Self.engine(Slow.zoneSample(track), Slow.openSample(track))
        engine.state.timeScale = 0.63
        let config = engine.configuration
        #expect(LocalClock.target(car: nil, state: engine.state, track: track, configuration: config) == 0.63)
        engine.state.cars[0].wrecked = true
        #expect(LocalClock.target(car: engine.state.cars[0], state: engine.state, track: track, configuration: config) == 0.63)
        engine.state.cars[0].wrecked = false
        engine.state.phase = .countdown
        #expect(LocalClock.target(car: engine.state.cars[0], state: engine.state, track: track, configuration: config) == 1)
    }

    @Test("The local clock eases on the same time constant and never pops")
    func localEases() {
        let config = TrackTuningSnapshot.defaults.configuration
        var clock = LocalClock()
        let frame = 1.0 / 60
        clock.advance(toward: TrackEngine.cornerClock, dt: frame, configuration: config)
        #expect(clock.scale < 1 && clock.scale > 0.98, "one frame moves a hair, not the whole way: \(clock.scale)")
        // One time constant covers 63% of the gap.
        var one = LocalClock()
        for _ in 0 ..< Int((config.clockEaseSeconds / frame).rounded()) {
            one.advance(toward: 0.5, dt: frame, configuration: config)
        }
        #expect(abs(one.scale - (1 - 0.5 * (1 - exp(-1)))) < 0.005, "got \(one.scale)")
        // Non-finite input is ignored, not absorbed.
        let before = one.scale
        one.advance(toward: .nan, dt: frame, configuration: config)
        one.advance(toward: 0.5, dt: .infinity, configuration: config)
        #expect(one.scale == before)
    }
}
