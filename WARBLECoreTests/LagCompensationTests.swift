import Foundation
import Testing
import simd
@testable import WARBLECore

/// Automatic lag handling: a spike is a blip in the round trip, correction
/// feel follows the link, a hard snap eases, the playout buffer starts sized
/// for the jitter, and the host judges a guest's bolts, beams and ropes against the field the
/// guest saw. The shared delay covers the slowest guest, not the first pong.
@Suite("Lag compensation")
struct LagCompensationTests {
    // MARK: Round trip

    @Test("One stalled ping is a blip in the estimate, but the jitter still sees it")
    func aSpikeIsNotASwing() {
        var rtt = RoundTripEstimator()
        for _ in 0 ..< 3 { rtt.record(50) }
        rtt.record(800)
        #expect((rtt.milliseconds ?? 0) < 100, "got \(rtt.milliseconds ?? 0); uncapped it would be 200")
        #expect(rtt.jitterMilliseconds > 100, "the raw spike stays in the jitter window")
        var first = RoundTripEstimator()
        first.record(900)
        #expect(first.milliseconds == 900, "the first sample sets the baseline whole")
    }

    @Test("A real, lasting rise still gets through")
    func aRealRiseGetsThrough() {
        var rtt = RoundTripEstimator()
        for _ in 0 ..< 5 { rtt.record(50) }
        for _ in 0 ..< 30 { rtt.record(300) }
        #expect((rtt.milliseconds ?? 0) > 270, "got \(rtt.milliseconds ?? 0)")
    }

    // MARK: Correction feel

    @Test("Corrections get gentler and the snap wider as the link gets longer")
    func correctionFollowsTheLink() {
        let base = ShipPredictor.correctionTuning(roundTripMilliseconds: 40)
        #expect(base.decayRate == 12 && base.snapDistance == 0.3, "100 ms and under is the old feel")
        #expect(ShipPredictor.correctionTuning(roundTripMilliseconds: 100) == base)
        let far = ShipPredictor.correctionTuning(roundTripMilliseconds: 200)
        #expect(far.decayRate == 6 && abs(far.snapDistance - 0.6) < 1e-12)
        #expect(ShipPredictor.correctionTuning(roundTripMilliseconds: 5000) == far, "capped at twice as gentle")
        #expect(ShipPredictor.correctionTuning(roundTripMilliseconds: .nan) == base)
        let mid = ShipPredictor.correctionTuning(roundTripMilliseconds: 150)
        #expect(mid.decayRate < base.decayRate && mid.decayRate > far.decayRate)
    }

    private static func predictorAndHost() -> (ShipPredictor, TrackEngine) {
        var tuning = TrackTuningSnapshot.defaults
        tuning.trackID = "oval"
        tuning.rivalCount = 0
        tuning.laps = 99
        tuning.crashOutMode = false
        var host = TrackEngine(track: tuning.track, configuration: tuning.configuration, laps: tuning.racedLaps, pilots: 1)
        host.state.phase = .racing
        let start = host.state.cars[0]
        var predictor = ShipPredictor(track: tuning.track, configuration: tuning.configuration, car: start)
        for tick in 1 ... 60 {
            predictor.advance(PlayerInput(tick: UInt64(tick), torque: 0, thrust: true), phase: .racing)
        }
        return (predictor, host)
    }

    @Test("A far link carries a correction's offset longer than a near one")
    func aFarLinkEasesSlower() {
        func leftAfter(rtt: Double) -> Double {
            var (predictor, host) = Self.predictorAndHost()
            predictor.tuneCorrection(roundTripMilliseconds: rtt)
            var authoritative = predictor.car
            authoritative.position += SIMD2(0, 0.1)
            var budget = ShipPredictor.maximumReplayStepsPerFrame
            predictor.reconcile(
                authoritative: authoritative, acknowledgedTick: 60, phase: .racing,
                rails: host.state.deformation, railsTick: 0, ruts: host.state.rutMap, rutsTick: 0,
                field: nil, replayBudget: &budget
            )
            predictor.decay(dt: 0.1)
            return simd_length(predictor.displayed.position - predictor.car.position)
        }
        let near = leftAfter(rtt: 40)
        let far = leftAfter(rtt: 200)
        #expect(near > 0 && far > near * 1.5, "near \(near), far \(far)")
    }

    // MARK: Spike recovery

    @Test("A small error after a hard snap eases out; a big one pops")
    func hardSnapEases() {
        func snap(by offset: SIMD2<Double>) -> (shownBefore: SIMD2<Double>, predictor: ShipPredictor) {
            var (predictor, host) = Self.predictorAndHost()
            // A GO-sized backlog: more unacknowledged pads than a replay can finish.
            for tick in 61 ... 300 {
                predictor.advance(PlayerInput(tick: UInt64(tick), torque: 0, thrust: true), phase: .racing)
            }
            for _ in 0 ..< 300 { host.step(input: PlayerInput(tick: host.state.tick + 1, torque: 0, thrust: true)) }
            var authoritative = host.state.cars[0]
            authoritative.position += offset
            host.state.cars[0] = authoritative
            let shown = predictor.displayed.position
            var budget = ShipPredictor.maximumReplayStepsPerFrame
            predictor.reconcile(
                authoritative: authoritative, acknowledgedTick: 0, phase: .racing,
                rails: host.state.deformation, railsTick: 0, ruts: host.state.rutMap, rutsTick: 0,
                field: host.state, replayBudget: &budget
            )
            return (shown, predictor)
        }
        let small = snap(by: SIMD2(0.2, 0))
        #expect(small.predictor.snapCount == 1, "still counted as a hard snap")
        // Whatever the distance to the host's copy, the ship on screen does
        // not move on the frame of the snap.
        #expect(simd_length(small.predictor.displayed.position - small.shownBefore) < 0.9 * 3 * 0.3 + 1,
                "eased ships stay near where they were drawn")
        var eased = small.predictor
        let before = simd_length(eased.displayed.position - eased.car.position)
        eased.decay(dt: 0.5)
        let after = simd_length(eased.displayed.position - eased.car.position)
        #expect(after < before * 0.05 || before < 1e-9, "eased: \(before) -> \(after)")
        let big = snap(by: SIMD2(8, 0))
        #expect(big.predictor.displayed.position == big.predictor.car.position, "a real jump is not eased")
    }

    // MARK: Playout

    @Test("The playout buffer starts at 50 ms plus the spread of the pings, capped")
    func baseDelayFollowsJitter() {
        #expect(RaceSmoothing.baseDelay(jitterMilliseconds: 0) == 0.05)
        #expect(abs(RaceSmoothing.baseDelay(jitterMilliseconds: 30) - 0.08) < 1e-12)
        #expect(RaceSmoothing.baseDelay(jitterMilliseconds: 900) == 0.15)
        #expect(RaceSmoothing.baseDelay(jitterMilliseconds: .nan) == 0.05)
        #expect(RaceSmoothing.baseDelay(jitterMilliseconds: -5) == 0.05)
    }

    // MARK: Host rewind

    @Test("Rewind ticks: the shooter's one-way lag plus a playout delay, in game ticks, capped")
    func rewindMath() {
        let step = 1.0 / 120
        #expect(TrackEngine.rewindTicks(lead: 0, timeScale: 1, stepDuration: step) == 0, "no measured lag, no rewind")
        #expect(TrackEngine.rewindTicks(lead: .nan, timeScale: 1, stepDuration: step) == 0)
        #expect(TrackEngine.rewindTicks(lead: 0.04, timeScale: 1, stepDuration: step) == 11)
        #expect(TrackEngine.rewindTicks(lead: 0.04, timeScale: 0.7, stepDuration: step) == 8, "game ticks scale with the clock")
        #expect(TrackEngine.rewindTicks(lead: 5, timeScale: 1, stepDuration: step) == TrackEngine.maximumRewindTicks)
    }

    /// A target that was at `old` when the shooter looked and has since moved
    /// well clear of it, and a bolt that crosses `old` this tick.
    private static func shot(rewind: [Int]) -> [TrackEvent] {
        let track = SlowMotionTests.sprintTrack
        var config = TrackTuningSnapshot.defaults.configuration
        config.rivalCount = 1
        config.aimLaser = false  // one press fires: this is not about the targeting laser
        var engine = TrackEngine(track: track, configuration: config, laps: 3, pilots: 2)
        engine.state.phase = .racing
        let s = SlowMotionTests.zoneSample(track)
        let here = track.samples[s].point
        var dir = track.samples[(s + 1) % track.samples.count].point - here
        dir /= simd_length(dir)
        let old = here
        let now = here + dir * 3
        engine.state.cars[0].position = now
        engine.state.cars[0].sampleIndex = s
        engine.state.cars[1].position = here - dir * 2
        engine.state.cars[1].sampleIndex = s
        engine.pilotRewind = rewind
        engine.carTrail = Array(repeating: [old, here - dir * 2], count: 12)
        engine.state.bolts = [Bolt(owner: 1, position: old - dir * 0.02, velocity: dir * 6, sampleIndex: s, ticksLeft: 100)]
        var events: [TrackEvent] = []
        engine.flyBolts(events: &events)
        return events
    }

    private static func hits(_ events: [TrackEvent]) -> Bool {
        events.contains { if case .boltHit(1, 0, _) = $0 { return true } else { return false } }
    }

    @Test("A guest's bolt hits the ship where its shooter saw it, not where the host has it now")
    func theHostRewindsAGuestsShot() {
        #expect(Self.hits(Self.shot(rewind: [0, 10])), "the shooter saw the target on the line")
        #expect(!Self.hits(Self.shot(rewind: [0, 0])), "judged on the host's present, it flies past empty air")
    }

    @Test("Rewind is the shooter's own: a bolt from a seat with none is judged in the present")
    func rewindIsPerShooter() {
        #expect(!Self.hits(Self.shot(rewind: [10, 0])), "a rewind on the target's seat moves nothing")
        #expect(!Self.hits(Self.shot(rewind: [])), "no rewinds is the old behaviour")
        // A trail shorter than the rewind reads the present, never past the start.
        #expect(!Self.hits(Self.shot(rewind: [0, TrackEngine.maximumRewindTicks])), "12 trail entries cannot reach 30 ticks back")
    }

    @Test("The trail is kept only while a seat has a rewind, and is bounded")
    func trailIsBounded() {
        var engine = SlowMotionTests.racing(pilots: 2)
        for _ in 0 ..< 60 { engine.step(inputs: [0: .idle(tick: engine.state.tick)]) }
        #expect(engine.carTrail.isEmpty, "no rewind, no trail")
        engine.pilotRewind = [0, 8]
        for _ in 0 ..< 60 { engine.step(inputs: [0: .idle(tick: engine.state.tick)]) }
        #expect(engine.carTrail.count == TrackEngine.maximumRewindTicks)
        engine.pilotRewind = []
        engine.step(inputs: [0: .idle(tick: engine.state.tick)])
        #expect(engine.carTrail.isEmpty)
    }

    /// A target that sat on the guest's nose when they looked, and has since
    /// stepped well off it. The beam / rope is a tube test from the shooter
    /// in the present against the field they saw.
    private static func beam(rewind: [Int]) -> RopeTarget? {
        let track = SlowMotionTests.sprintTrack
        var config = TrackTuningSnapshot.defaults.configuration
        config.rivalCount = 1
        config.aimLaser = false  // one press fires: this is not about the targeting laser
        var engine = TrackEngine(track: track, configuration: config, laps: 3, pilots: 2)
        engine.state.phase = .racing
        let s = SlowMotionTests.zoneSample(track)
        let here = track.samples[s].point
        var dir = track.samples[(s + 1) % track.samples.count].point - here
        dir /= simd_length(dir)
        let old = here + dir * 1.2
        let now = here + dir * 1.2 + SIMD2(-dir.y, dir.x) * 1.4
        engine.state.cars[0].position = now
        engine.state.cars[0].sampleIndex = s
        engine.state.cars[1].position = here
        engine.state.cars[1].sampleIndex = s
        engine.state.cars[1].heading = atan2(dir.y, dir.x)
        engine.pilotRewind = rewind
        engine.carTrail = Array(repeating: [old, here], count: 12)
        return engine.castRope(from: 1, charge: 1).target
    }

    private static func beamCaught(_ target: RopeTarget?) -> Bool {
        if case .car(0) = target { return true }
        return false
    }

    @Test("A guest's beam catches the ship where its shooter saw it, not where the host has it now")
    func theHostRewindsAGuestsBeam() {
        #expect(Self.beamCaught(Self.beam(rewind: [0, 10])), "the shooter saw the target on the line")
        #expect(!Self.beamCaught(Self.beam(rewind: [0, 0])), "judged on the host's present, the cone is empty")
    }

    @Test("A guest's rope catch uses the same rewind as the beam, and only that shooter's")
    func theHostRewindsAGuestsRope() {
        #expect(Self.beamCaught(Self.beam(rewind: [0, 10])))
        #expect(!Self.beamCaught(Self.beam(rewind: [10, 0])), "a rewind on the target's seat moves nothing")
        #expect(!Self.beamCaught(Self.beam(rewind: [])), "no rewinds is the old behaviour")
        #expect(!Self.beamCaught(Self.beam(rewind: [0, TrackEngine.maximumRewindTicks])), "12 trail entries cannot reach 30 ticks back")
        // Through fireWeapons: a fresh pad on the guest's seat hangs the
        // rope on the ship they saw, not the one the host has now.
        let track = SlowMotionTests.sprintTrack
        var config = TrackTuningSnapshot.defaults.configuration
        config.rivalCount = 1
        config.aimLaser = false  // one press fires: this is not about the targeting laser
        var engine = TrackEngine(track: track, configuration: config, laps: 3, pilots: 2)
        engine.state.phase = .racing
        let s = SlowMotionTests.zoneSample(track)
        let here = track.samples[s].point
        var dir = track.samples[(s + 1) % track.samples.count].point - here
        dir /= simd_length(dir)
        let old = here + dir * 1.2
        let now = here + dir * 1.2 + SIMD2(-dir.y, dir.x) * 1.4
        engine.state.cars[0].position = now
        engine.state.cars[0].sampleIndex = s
        engine.state.cars[1].position = here
        engine.state.cars[1].sampleIndex = s
        engine.state.cars[1].heading = atan2(dir.y, dir.x)
        engine.pilotRewind = [0, 10]
        engine.carTrail = Array(repeating: [old, here], count: 12)
        var events: [TrackEvent] = []
        engine.fireWeapons(controls: [
            PlayerInput(tick: 0, torque: 0, thrust: false),
            PlayerInput(tick: 0, torque: 0, thrust: false, rope: true)
        ], events: &events)
        #expect(engine.state.ropes.contains { $0.owner == 1 && $0.target == .car(0) }, "the catch hung on the ship they saw")
        #expect(events.contains { if case .ropeCast(1, .car(0), _, _) = $0 { return true }; return false })
    }

    // MARK: Shared delay covers the slowest guest

    @Test("The shared delay is sized for the slowest measured guest, not the first pong")
    func sharedDelayCoversTheSlowestGuest() {
        var latency = PeerLatency()
        #expect(latency.slowest() == nil, "nobody has answered yet")
        #expect(latency.slowest(among: ["a"]) == nil)
        latency.record(80, from: "fast")
        latency.record(200, from: "slow")
        latency.record(120, from: "mid")
        let worst = latency.slowest()
        #expect(worst?.milliseconds == 200)
        #expect(latency.slowest(among: ["fast", "mid"])?.milliseconds == 120, "a seat that left is not covered")
        #expect(latency.slowest(among: ["spectator"]) == nil, "an unanswered seat is not guessed")
        // A jittery nearer guest can still be the one the delay must cover:
        // one way plus jitter, not the average alone. The same samples the
        // estimator would see on the wire: a steady 60 ms link then a 400
        // ms stall, against a smooth 140 ms guest.
        var jittery = PeerLatency()
        for _ in 0 ..< 3 { jittery.record(60, from: "near") }
        jittery.record(400, from: "near")
        for _ in 0 ..< 4 { jittery.record(140, from: "far") }
        let pick = jittery.slowest()
        let near = jittery.estimators["near"]
        let far = jittery.estimators["far"]
        #expect(pick?.milliseconds == near?.milliseconds, "the spike on the near link is the larger need")
        #expect((pick?.jitterMilliseconds ?? 0) > (far?.jitterMilliseconds ?? 0))
    }
}
