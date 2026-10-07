import Foundation
import Testing
import simd
@testable import WARBLECore

struct RopeRateTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["ASTRO_EVALUATE"] == "1"))
    func ropeRates() {
        var lasers = 0, ship = 0, wall = 0, carSeconds = 0.0
        for id in ["oval", "bristler", "crossover", "iansmaze", "serpent"] {
            for hold in [0.3, 0.5, 0.7, 0.9, 1.1, 1.3, 1.5, 1.7] {
                let tuning = TrackTuningSnapshot.defaults
                let track = TrackCatalog.track(id: id)
                var engine = TrackEngine(track: track, configuration: tuning.configuration, laps: 2, pilots: 1, grid: nil, startHold: hold)
                for _ in 0 ..< 120 * 60 {
                    engine.step(inputs: [:])
                    if engine.state.phase == .racing {
                        carSeconds += Double(engine.state.cars.dropFirst().filter { !$0.wrecked && $0.finishSeconds == nil }.count) * engine.configuration.stepDuration
                    }
                    for event in engine.lastEvents {
                        if case .boltFired(let car, _) = event, car != 0 { lasers += 1 }
                        if case .ropeCast(let car, .wall, _, _) = event, car != 0 { wall += 1 }
                        if case .ropeCast(let car, .car, _, _) = event, car != 0 { ship += 1 }
                    }
                    if engine.isSettled { break }
                }
            }
        }
        let per = { (n: Int) in String(format: "%.2f", Double(n) / carSeconds * 60) }
        print("RATES per bot-minute lasers=\(per(lasers)) shipRopes=\(per(ship)) wallRopes=\(per(wall)) ropes=\(per(ship + wall)) counts=\(lasers)/\(ship)/\(wall) botSeconds=\(Int(carSeconds))")
    }
}
