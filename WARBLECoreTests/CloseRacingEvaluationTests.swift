import Foundation
import Testing
import simd
@testable import WARBLECore

struct CloseRacingEvaluationTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["ASTRO_EVALUATE"] == "1"))
    func compareRacing() {
        for id in ["oval", "bristler", "crossover", "sloped-oval"] {
            var blueprint = TrackCatalog.blueprint(id: id == "sloped-oval" ? "oval" : id)!
            if id == "sloped-oval" {
                blueprint.slopes.append(.init(side: .right, from: .init(piece: 0, along: 0.1), to: .init(piece: 1, along: 0.8), depth: 0.3))
                blueprint.berms.append(.init(side: .left, from: .init(piece: 0, along: 0.1), to: .init(piece: 1, along: 0.8), depth: 1))
            }
            let track = TrackGeometry(blueprint: blueprint)
            var config = TrackTuningSnapshot.defaults.configuration
            if let value = ProcessInfo.processInfo.environment["ASTRO_SHIP_CRASH_SPEED"].flatMap(Double.init) {
                config.crashOutClosingSpeed = value
            }
            if ProcessInfo.processInfo.environment["ASTRO_NO_WEAPONS"] == "1" { config.boltMass = 0; config.boltSpin = 0; config.ropePull = 0 }
            var engine = TrackEngine(track: track, configuration: config, laps: 2)
            var near = [Int](repeating: 0, count: 11), eligible = near, longest = near, isolation = near
            var lasers = 0, wallRopes = 0, shipRopes = 0, fatalShips = 0, fatalWalls = 0
            var shipImpacts: [Double] = []
            var reference = 0.0
            let began = Date()
            let limit = Int(ProcessInfo.processInfo.environment["ASTRO_EVAL_SECONDS"] ?? "180") ?? 180
            for _ in 0..<limit * 120 {
                let state = engine.state
                let input = TrackEngine.paceCommand(track: track, car: state.cars[0], configuration: config,
                    pace: config.rivalPace, traffic: Array(state.cars.dropFirst()), tick: state.tick)
                engine.step(input: input)
                let active = engine.state.cars.filter { !$0.wrecked && $0.finishSeconds == nil }
                let mean = active.reduce(0.0) { $0 + max(0, simd_dot($1.velocity, track.samples[$1.sampleIndex].tangent)) } / Double(max(1,active.count))
                reference += (mean-reference) * (1-exp(-config.stepDuration / 0.75))
                if engine.state.elapsed > 5 && reference > 0.1 {
                    for (i, car) in engine.state.cars.enumerated() where !car.wrecked && car.finishSeconds == nil {
                        eligible[i] += 1
                        let nearby = engine.state.cars.enumerated().contains { j, other in
                            i != j && !other.wrecked && other.finishSeconds == nil
                                && other.lapsCompleted == car.lapsCompleted
                                && track.sameLevel(car.sampleIndex, other.sampleIndex)
                                && abs(other.lapProgress-car.lapProgress)*track.totalLength/reference <= 1.5
                        }
                        if nearby { near[i] += 1; isolation[i] = 0 }
                        else { isolation[i] += 1; longest[i] = max(longest[i],isolation[i]) }
                    }
                }
                let firstRail = engine.lastEvents.firstIndex { if case .railStrike = $0 { return true }; return false } ?? engine.lastEvents.count
                for (eventIndex,event) in engine.lastEvents.enumerated() {
                    if case let .impact(_, share) = event, eventIndex < firstRail, share > 1 { shipImpacts.append(share * config.crashOutClosingSpeed) }
                    if case .carWrecked(let car, _, _, _) = event {
                        print("EVALWRECK \(id) car=\(car) at=\(String(format: "%.2f", engine.state.elapsed))")
                        if engine.lastEvents.contains(where: { if case .railStrike(let index, _, _, _, _) = $0 { return index == car }; return false }) { fatalWalls += 1 }
                        else { fatalShips += 1 }
                    }
                    if case .boltFired = event { lasers += 1 }
                    if case .ropeCast(_, .wall, _, _) = event { wallRopes += 1 }
                    if case .ropeCast(_, .car, _, _) = event { shipRopes += 1 }
                }
                if engine.state.cars.allSatisfy({ $0.wrecked || $0.finishSeconds != nil }) { break }
            }
            let fractions = zip(near,eligible).map { n,e in e > 0 ? Double(n)/Double(e) : 0 }
            let nearShare = Double(near.reduce(0,+)) / Double(max(1,eligible.reduce(0,+)))
            let majority = zip(near,eligible).filter { $0.1 > 0 && $0.0 * 2 >= $0.1 }.count
            print("EVAL \(id) nearShare=\(String(format:"%.2f",nearShare)) majority=\(majority)/11 near=\(fractions.map{String(format:"%.2f",$0)}.joined(separator:",")) longest=\(longest.map{String(format:"%.1f",Double($0)/120)}.joined(separator:",")) finishes=\(engine.state.finishOrder.count) wrecks=\(engine.state.cars.filter(\.wrecked).count) fatal=\(fatalShips)/\(fatalWalls) shipSpeeds=\(shipImpacts.map{String(format:"%.1f",$0)}.joined(separator:",")) weapons=\(lasers)/\(shipRopes)/\(wallRopes) seconds=\(engine.state.elapsed) wall=\(Date().timeIntervalSince(began))")
            #expect(engine.state.cars.allSatisfy { $0.position.x.isFinite && $0.position.y.isFinite })
        }
    }
}
