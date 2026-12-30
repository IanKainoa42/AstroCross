import Foundation
import Testing
@testable import WARBLECore

/// Bristler must stay rhythm-heavy without pinch traps or wall folds (Ian 2026-12-29).
@Suite struct BristlerLayoutTests {
    static let id = "bristler"

    @Test func parallelStraightsStayApart() {
        let track = TrackCatalog.track(id: Self.id)
        let gap = ShapingTests.clearance(track)
        #expect(gap > 0.08, "self-clearance \(gap)")
    }

    @Test func rhythmLanesStayWiderThanAShip() {
        let track = TrackCatalog.track(id: Self.id)
        let hull = TrackTuningSnapshot.defaults.configuration.shipRadius * 2
        #expect(track.narrowestHalfWidth * 2 >= hull * 1.05, "narrow \(track.narrowestHalfWidth * 2) vs hull \(hull)")
    }

    @Test func theAutopilotFinishesTwoLaps() {
        var tuning = TrackTuningSnapshot.defaults
        tuning.trackID = Self.id
        tuning.rivalCount = 0
        tuning.laps = 2
        var engine = TrackEngine(track: tuning.track, configuration: tuning.configuration, laps: tuning.racedLaps, pilots: 1)
        engine.state.phase = .racing
        var ticks = 0
        while ticks < 120 * 400, engine.state.cars[0].lapsCompleted < 2, !engine.state.cars[0].wrecked {
            let input = TrackEngine.paceCommand(
                track: engine.track,
                car: engine.state.cars[0],
                configuration: engine.configuration,
                pace: engine.configuration.rivalPace,
                tick: engine.state.tick
            )
            engine.step(input: input)
            ticks += 1
        }
        #expect(engine.state.cars[0].lapsCompleted >= 2 && !engine.state.cars[0].wrecked)
    }
}