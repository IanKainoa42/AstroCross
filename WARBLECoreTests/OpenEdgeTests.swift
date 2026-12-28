import simd
import Testing
@testable import WARBLECore

struct OpenEdgeTests {
    /// A pilot parked on a bare straight edge and pushed square at it.
    private func shove(open: Bool, toucher: Bool = false) -> TrackEngine {
        var tuning = TrackTuningSnapshot.defaults
        tuning.trackID = "oval"
        tuning.rivalCount = 1
        tuning.openEdges = open ? true : nil
        var engine = TrackEngine(track: tuning.track, configuration: tuning.configuration, laps: 3, pilots: 1)
        engine.state.phase = .racing
        let track = engine.track
        let index = track.samples.indices.first { i in
            abs(track.curvature[i]) < 1e-6 && TrackEngine.edgeIsOpen(.left, at: i, track: track)
                && TrackEngine.edgeIsOpen(.left, at: (i + 12) % track.samples.count, track: track)
        }!
        let sample = track.samples[(index + 6) % track.samples.count]
        engine.state.cars[0].position = sample.point + sample.normal * (track.leftWidth[index] * 0.6)
        engine.state.cars[0].velocity = sample.normal * 1.0
        engine.state.cars[0].lapProgress = 0.5
        engine.state.cars[0].lastProgress = track.placement(of: engine.state.cars[0].position).progress
        if toucher { engine.touch(0, by: 1) }
        for _ in 0 ..< 240 where !engine.state.cars[0].wrecked { engine.step(inputs: [0: PlayerInput(tick: engine.state.tick, torque: 0, thrust: false)]) }
        return engine
    }

    @Test("With the bumpers on, a bare edge holds a ship in")
    func bumpersHold() {
        #expect(!shove(open: false).state.cars[0].wrecked)
    }

    @Test("With the bumpers off, a ship pushed over a bare edge is out")
    func overTheEdge() {
        let engine = shove(open: true)
        #expect(engine.state.cars[0].wrecked)
        #expect(engine.kills.allSatisfy { $0 == 0 })
    }

    @Test("Whoever touched it last, inside three seconds, scores the kill and a series point")
    func killScores() {
        let engine = shove(open: true, toucher: true)
        #expect(engine.state.cars[0].wrecked)
        #expect(engine.kills[1] == 1)
        var series = GrandPrix(rounds: 3, cars: 2)
        series.record([1, 0], kills: engine.kills)
        #expect(series.points(of: 1) == GrandPrix.points(forPlace: 1, round: 1, of: 3) + 1)
    }

    @Test("Over the edge a ship drifts off at the rate it left with, and never stops")
    func driftsIntoTheVoid() {
        var engine = shove(open: true)
        let drift = engine.state.cars[0].adrift
        #expect(drift != nil && simd_length(drift ?? .zero) > 0.5)
        let from = engine.state.cars[0].position
        for _ in 0 ..< 120 { engine.step(inputs: [0: PlayerInput(tick: engine.state.tick, torque: 0, thrust: false)]) }
        #expect(engine.state.cars[0].position == from)
        for _ in 0 ..< 120 { engine.driftFallen(engine.configuration.stepDuration) }
        let moved = engine.state.cars[0].position - from
        #expect(simd_length(moved - (drift ?? .zero) * (120 * engine.configuration.stepDuration)) < 1e-6)
        #expect(engine.state.cars[0].adrift == drift)
    }
}
