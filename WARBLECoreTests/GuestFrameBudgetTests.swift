import Foundation
import Testing
import simd
@testable import WARBLECore

/// What a guest does on the main thread each frame that is not drawing:
/// turn a snapshot into a state, feed the rival smoothing, fly the ship's
/// own ticks, replay what the host has not seen, and ease the field. This
/// category of cost keeps coming back (builds 119, 123, 135, 136), so it has
/// a budget here, measured on the longest online tracks.
///
/// Debug builds run several times slower than the phone's release build, so
/// the limits are a few times what the phone should need: a regression that
/// matters (a per-frame copy of a lap-sized array, a rebuilt table) clears
/// them by a wide margin, ordinary machine noise does not.
@Suite("Guest frame budget", .serialized)
struct GuestFrameBudgetTests {
    struct Result {
        var average: Double
        var worst: Double
        var frames: Int
    }

    /// Flies `seconds` of a two-pilot race on the host, then plays it into a
    /// guest at 60 frames a second with snapshots at 30 a second, timing the
    /// guest's frames only.
    private func measureGuest(trackID: String, seconds: Double = 6) -> Result {
        var tuning = TrackTuningSnapshot.defaults
        tuning.trackID = trackID
        tuning.rivalCount = 2
        tuning.crashOutMode = false
        tuning.laps = 99
        var host = TrackEngine(track: tuning.track, configuration: tuning.configuration, laps: tuning.racedLaps, pilots: 2)
        host.state.phase = .racing
        let step = tuning.configuration.stepDuration
        func pads(_ tick: Int) -> PlayerInput {
            PlayerInput(tick: UInt64(tick), torque: sin(Double(tick) / 40) * 0.9, thrust: true)
        }
        var states: [TrackState] = []
        let ticks = Int(seconds / step)
        for tick in 1 ... ticks {
            host.step(inputs: [0: pads(tick), 1: pads(tick + 17)])
            if tick % 4 == 0 { states.append(host.state) }
        }

        var predictor = ShipPredictor(track: tuning.track, configuration: tuning.configuration, car: host.state.cars[0])
        var smoothing = RaceSmoothing(stepDuration: step)
        var rails = host.state.deformation
        var ruts = host.state.rutMap
        rails = RailDeformation(sampleCount: tuning.track.samples.count)
        ruts = TrackRutMap(sampleCount: tuning.track.samples.count)
        var leds = LEDField(kinds: 4, count: tuning.track.samples.count)
        var tick: UInt64 = 0
        var accumulator = 0.0
        var times: [Double] = []
        var lastFrame = 0.0
        var snapshotIndex = 0
        var frame = 0
        while snapshotIndex < states.count - 1 {
            let now = Double(frame) / 60
            frame += 1
            let began = DispatchTime.now().uptimeNanoseconds
            // A snapshot every other frame, a round trip behind.
            if frame % 2 == 0 {
                let state = states[snapshotIndex]
                let snapshot = RaceSnapshot(state, inputTicks: [0: UInt64(state.tick)])
                let corrected = snapshot.state(deformation: rails, rutMap: ruts).localized(for: 0)
                smoothing.insert(corrected, arrivedAt: now)
                var budget = ShipPredictor.maximumReplayStepsPerFrame
                predictor.reconcile(
                    authoritative: corrected.cars[0],
                    acknowledgedTick: UInt64(max(0, Int(state.tick) - 6)),
                    phase: .racing,
                    rails: rails, railsTick: 0, ruts: ruts, rutsTick: 0,
                    field: corrected,
                    replayBudget: &budget
                )
                tick = max(tick, predictor.tick)
                snapshotIndex += 1
            }
            accumulator += 1.0 / 60
            while accumulator >= step {
                accumulator -= step
                tick &+= 1
                predictor.advance(pads(Int(tick)), phase: .racing)
            }
            var budget = ShipPredictor.maximumReplayStepsPerFrame
            predictor.continueReplay(phase: .racing, budget: &budget)
            predictor.decay(dt: 1.0 / 60)
            smoothing.decay(dt: now - lastFrame)
            lastFrame = now
            if var shown = smoothing.shown(at: now, transit: 0.04) {
                shown.cars[0] = predictor.displayed
                // What the scene does with the lap's LED cells each frame.
                _ = leds.fade(by: Float(1.7 / 60))
                for car in shown.cars { leds.raise(0, min(max(0, car.sampleIndex), leds.count - 1), to: 0.9) }
                _ = (0 ..< 4).map { leds.drawnSegments($0).count }
            }
            let took = Double(DispatchTime.now().uptimeNanoseconds - began) / 1e6
            if frame > 30 { times.append(took) }
        }
        return Result(average: times.reduce(0, +) / Double(max(1, times.count)), worst: times.max() ?? 0, frames: times.count)
    }

    @Test(arguments: ["command", "kraken", "claw", "wigglywoo", "oval"])
    func aGuestFrameStaysInBudget(trackID: String) {
        // The quietest of three passes: the full suite runs on every core, and
        // a pass that lost the CPU says nothing about the frame.
        let passes = (0 ..< 3).map { _ in measureGuest(trackID: trackID) }
        let result = Result(
            average: passes.map(\.average).min() ?? 0,
            worst: passes.map(\.worst).min() ?? 0,
            frames: passes[0].frames
        )
        print("guest frame \(trackID): avg \(String(format: "%.2f", result.average)) ms, worst \(String(format: "%.2f", result.worst)) ms over \(result.frames) frames")
        #expect(result.frames > 200)
        // The phone has 16.7 ms a frame for all of it, drawing included.
        #expect(result.average < 5, "\(trackID): average guest frame \(result.average) ms")
        #expect(result.worst < 30, "\(trackID): worst guest frame \(result.worst) ms")
    }

    @Test func aReplayOfTheLongestBacklogFitsOneFrame() {
        var tuning = TrackTuningSnapshot.defaults
        tuning.trackID = "command"
        tuning.rivalCount = 0
        tuning.crashOutMode = false
        let engine = TrackEngine(track: tuning.track, configuration: tuning.configuration, laps: tuning.racedLaps, pilots: 1)
        var predictor = ShipPredictor(track: tuning.track, configuration: tuning.configuration, car: engine.state.cars[0])
        // The pre-green backlog the log showed: 26 steps in one reconcile.
        for tick in 1 ... 26 {
            predictor.advance(PlayerInput(tick: UInt64(tick), torque: 0.2, thrust: true), phase: .racing)
        }
        var budget = ShipPredictor.maximumReplayStepsPerFrame
        let began = DispatchTime.now().uptimeNanoseconds
        let replayed = predictor.reconcile(
            authoritative: engine.state.cars[0],
            acknowledgedTick: 0,
            phase: .racing,
            rails: engine.state.deformation, railsTick: 0,
            ruts: engine.state.rutMap, rutsTick: 0,
            replayBudget: &budget
        )
        let took = Double(DispatchTime.now().uptimeNanoseconds - began) / 1e6
        print("replay of \(replayed) steps: \(String(format: "%.2f", took)) ms")
        #expect(replayed == 26)
        #expect(took < 20, "26 replay steps took \(took) ms")
    }
}
