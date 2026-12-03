import Foundation
import Testing
@testable import WARBLECore

@Suite("Launch hitch")
struct LaunchHitchTests {
    // MARK: Replay cap on the first window

    @Test("The first moments after the green hold a frame's replay to ten steps, at every frame rate")
    func launchWindowCapsReplay() {
        for rate in OnlineFrameRate.choices {
            let normal = OnlineFrameRate.replayBudget(at: rate, base: ShipPredictor.maximumReplayStepsPerFrame)
            #expect(OnlineFrameRate.replayBudget(at: rate, base: ShipPredictor.maximumReplayStepsPerFrame, secondsSinceGo: nil) == normal)
            #expect(OnlineFrameRate.replayBudget(at: rate, base: ShipPredictor.maximumReplayStepsPerFrame, secondsSinceGo: 0) == OnlineFrameRate.launchReplayCap)
            #expect(OnlineFrameRate.replayBudget(at: rate, base: ShipPredictor.maximumReplayStepsPerFrame, secondsSinceGo: 1.4) == OnlineFrameRate.launchReplayCap)
            #expect(OnlineFrameRate.replayBudget(at: rate, base: ShipPredictor.maximumReplayStepsPerFrame, secondsSinceGo: OnlineFrameRate.launchWindow) == normal)
        }
        #expect(OnlineFrameRate.launchReplayCap <= 10)
        // A small base is never raised to the cap.
        #expect(OnlineFrameRate.replayBudget(at: 60, base: 4, secondsSinceGo: 0.1) == 4)
    }

    @Test("A 26-step backlog after a launch hitch replays ten steps a frame and lands where a full replay does")
    func capSpreadsABacklogWithoutChangingTheResult() {
        var tuning = TrackTuningSnapshot.defaults
        tuning.trackID = "oval"
        tuning.rivalCount = 0
        var host = TrackEngine(track: tuning.track, configuration: tuning.configuration, laps: tuning.racedLaps, pilots: 1)
        host.state.phase = .racing
        var paced = ShipPredictor(track: tuning.track, configuration: tuning.configuration, car: host.state.cars[0])
        var full = paced
        let backlog = 26
        for tick in 1 ... backlog {
            let input = PlayerInput(tick: UInt64(tick), torque: sin(Double(tick) / 9), thrust: true)
            host.step(input: input)
            paced.advance(input, phase: .racing)
            full.advance(input, phase: .racing)
        }
        let authoritative = host.state.cars[0]
        var unlimited = Int.max
        full.reconcile(
            authoritative: authoritative, acknowledgedTick: 0, phase: .racing,
            rails: host.state.deformation, railsTick: 0, ruts: host.state.rutMap, rutsTick: 0,
            replayBudget: &unlimited
        )
        let cap = OnlineFrameRate.replayBudget(at: 60, base: ShipPredictor.maximumReplayStepsPerFrame, secondsSinceGo: 0.2)
        var budget = cap
        var perFrame = [paced.reconcile(
            authoritative: authoritative, acknowledgedTick: 0, phase: .racing,
            rails: host.state.deformation, railsTick: 0, ruts: host.state.rutMap, rutsTick: 0,
            replayBudget: &budget
        )]
        #expect(paced.isReplaying, "ten steps cannot cover 26")
        while paced.isReplaying {
            var frame = cap
            perFrame.append(paced.continueReplay(phase: .racing, budget: &frame))
        }
        #expect(perFrame.max()! <= 10, "a frame replayed \(perFrame.max()!) steps: \(perFrame)")
        #expect(perFrame.reduce(0, +) == backlog)
        #expect(perFrame.count == 3)
        #expect(paced.car == full.car)
        #expect(paced.tick == full.tick)
    }

    // MARK: Startup frames

    @Test("The start watch reports once, after its frames, naming the slowest")
    func startWatchReportsOnce() {
        var watch = StartupFrameWatch(frames: 5, slowThreshold: 0.05)
        #expect(watch.record(work: 0.010, gap: 0.017) == nil)
        #expect(watch.record(work: 0.095, gap: 0.267) == nil)
        #expect(watch.record(work: 0.012, gap: 0.017) == nil)
        #expect(watch.record(work: 0.011, gap: 0.016) == nil)
        let line = watch.record(work: 0.010, gap: 0.017)
        #expect(line == "START: 5 FRAMES AFTER GO · WORST WORK 95 MS (#2) · WORST GAP 267 MS (#2) · 1 OVER 50 MS")
        #expect(watch.isDone)
        #expect(watch.record(work: 1, gap: 1) == nil)
    }

    // MARK: Auth callbacks during a race

    @Test("Mid-race events are held and counted; only the newest is handed back, once, after")
    func deferralHoldsTheNewest() {
        var hold = DeferredWhileRacing<String>()
        #expect(hold.offer("first", raceActive: false) == "first")
        #expect(!hold.hasPending)
        #expect(hold.offer("a", raceActive: true) == nil)
        #expect(hold.offer("b", raceActive: true) == nil)
        #expect(hold.offer("c", raceActive: true) == nil)
        #expect(hold.hasPending)
        let taken = hold.takePending()
        #expect(taken?.event == "c")
        #expect(taken?.count == 3)
        #expect(hold.takePending() == nil)
        #expect(hold.deferredCount == 0)
    }

    // MARK: Warm-up

    @Test("The sim warm-up flies a track without touching anything a race reads")
    func simPrewarmRuns() {
        let before = TrackTuningSnapshot.defaults
        let flown = SimPrewarm.run(trackIDs: ["oval"], ticks: 30)
        #expect(flown >= 60)
        #expect(TrackTuningSnapshot.defaults == before)
    }
}
