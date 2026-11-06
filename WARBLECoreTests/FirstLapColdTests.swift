import Testing
import simd
@testable import WARBLECore

struct FirstLapColdTests {
    @Test func koruBotsHoldFireThroughLapOne() {
        var tuning = TrackTuningSnapshot.defaults
        tuning.trackID = "koru"
        let config = tuning.configuration
        var engine = TrackEngine(track: TrackCatalog.track(id: "koru"), configuration: config, laps: 3, pilots: 1)
        var firstLapDoneAt: Double?
        var firstFire: (Double, String)?
        for _ in 0..<(120 * 120) {
            engine.step(inputs: [0: PlayerInput(tick: engine.state.tick, torque: 0, thrust: false)])
            if firstLapDoneAt == nil, engine.state.cars.contains(where: { $0.lapsCompleted >= 1 }) {
                firstLapDoneAt = engine.state.elapsed
                let laps = engine.state.cars.map { "\($0.lapsCompleted)/\(String(format: "%.2f", $0.lapProgress))" }
            }
            for event in engine.lastEvents where firstFire == nil {
                switch event {
                case .boltFired(let car, _): firstFire = (engine.state.elapsed, "bolt car \(car)")
                case .ropeCast(let car, _, _, _): firstFire = (engine.state.elapsed, "rope car \(car)")
                default: break
                }
            }
            if firstLapDoneAt != nil && firstFire != nil { break }
        }
        #expect(firstFire.map { f in firstLapDoneAt.map { f.0 >= $0 } ?? false } ?? true)
    }
}

struct DamageLightensTests {
    @Test("A carried-wear Grand Prix makes a worn hull lighter: faster, looser, full steering")
    func wornHullIsLighterInASeries() {
        var tuning = TrackTuningSnapshot.defaults
        tuning.races = 10
        let series = tuning.configuration
        #expect(series.damageLightens)
        #expect(series.power(damage: 1) > series.power(damage: 0))
        #expect(series.grip(damage: 1) < series.grip(damage: 0))
        #expect(series.steering(damage: 1) == 1)
        tuning.races = 1
        let single = tuning.configuration
        #expect(!single.damageLightens)
        #expect(single.power(damage: 1) < 1)
    }
}
