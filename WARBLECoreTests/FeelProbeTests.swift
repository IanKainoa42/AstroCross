import Foundation
import Testing
@testable import WARBLECore

/// Temporary measurement, not committed: how fast does a race actually run?
@Suite("Feel probe") struct FeelProbeTests {
    @Test func raceClockPerTrack() {
        var lines: [String] = []
        for blueprint in TrackCatalog.builtInBlueprints {
            var tuning = TrackTuningSnapshot.defaults
            tuning.trackID = blueprint.id
            tuning.rivalCount = 0
            tuning.laps = 2
            let track = tuning.track
            var engine = TrackEngine(track: track, configuration: tuning.configuration, laps: tuning.racedLaps, pilots: 2)
            engine.state.phase = .racing
            engine.state.timeScale = 1
            var ticks = 0, realSum = 0.0, gameSum = 0.0, scaleRealWeighted = 0.0, below75 = 0.0
            let dt = engine.configuration.stepDuration
            while ticks < 120 * 400, engine.state.cars[0].finishSeconds == nil, !engine.state.cars[0].wrecked {
                let s = max(0.05, engine.state.timeScale)
                engine.step(inputs: [:])
                ticks += 1
                let real = dt / s
                realSum += real; gameSum += dt
                scaleRealWeighted += s * real
                if s < 0.75 { below75 += real }
            }
            // Sample-mean straightness (distance-weighted) and the clock it implies.
            let zones = track.sprintZone
            let meanZone = zones.isEmpty ? 0 : zones.reduce(0, +) / Double(zones.count)
            let line = String(format: "PROBE %@ zoneMean %.2f distClock %.2f | game %.1fs real %.1fs  speed %.0f%%  timeMeanScale %.2f  under0.75 %.0f%%  finished %@",
                blueprint.id, meanZone, 0.5 + 0.5 * meanZone, gameSum, realSum, 100 * gameSum / max(1e-9, realSum),
                scaleRealWeighted / max(1e-9, realSum), 100 * below75 / max(1e-9, realSum),
                engine.state.cars[0].finishSeconds == nil ? "no" : "yes")
            lines.append(line)
            print(line)
        }
        #expect(!lines.isEmpty)
    }
}
