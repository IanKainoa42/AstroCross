import Foundation

/// Flies every online track a moment, with the rivals and the guest's
/// predictor, so the first race frame after GO is not the first time any
/// of it runs: lazily built tables, cold caches and first-use paths in
/// the engine, the bots and the replay all get touched here, in the lobby,
/// off the main thread. It changes nothing a race reads.
public enum SimPrewarm {
    /// Steps flown in all (engine steps, predictor steps and replayed steps).
    @discardableResult
    public static func run(trackIDs: [String]? = nil, ticks: Int = 90) -> Int {
        var flown = 0
        for track in TrackCatalog.onlineTracks where trackIDs?.contains(track.id) ?? true {
            if Task.isCancelled { break }
            var tuning = TrackTuningSnapshot.defaults
            tuning.trackID = track.id
            tuning.rivalCount = 2
            var engine = TrackEngine(track: tuning.track, configuration: tuning.configuration, laps: tuning.racedLaps, pilots: 2)
            engine.state.phase = .racing
            var predictor = ShipPredictor(track: tuning.track, configuration: tuning.configuration, car: engine.state.cars[0])
            for tick in 1 ... ticks {
                let pads = PlayerInput(tick: UInt64(tick), torque: sin(Double(tick) / 9), thrust: true)
                engine.step(inputs: [0: pads, 1: pads])
                predictor.advance(pads, phase: .racing)
                flown += 2
            }
            var budget = ShipPredictor.maximumReplayStepsPerFrame
            flown += predictor.reconcile(
                authoritative: engine.state.cars[0],
                acknowledgedTick: UInt64(ticks / 2),
                phase: .racing,
                rails: engine.state.deformation,
                railsTick: 0,
                ruts: engine.state.rutMap,
                rutsTick: 0,
                replayBudget: &budget
            )
        }
        return flown
    }
}
