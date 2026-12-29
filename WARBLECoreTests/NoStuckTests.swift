import Foundation
import simd
import Testing
@testable import WARBLECore

/// Ian 2026-12-29: "make sure a ship can't get stuck anywhere". A ship is
/// dropped at rest all over every track, at several angles, and burns. If
/// it has gone nowhere after six seconds of a straight burn, it is stuck.
@Suite struct NoStuckTests {
    struct Spot: CustomStringConvertible {
        let track: String, sample: Int, across: Double, heading: Double
        var description: String { "\(track)#\(sample) across \(String(format: "%.2f", across)) heading \(String(format: "%.0f", heading * 180 / .pi))" }
    }

    final class Tally: @unchecked Sendable { var drops = 0, slow = 0 }
    static func stuck(on trackID: String, net: Bool, every: Int = 6, steer: Bool = true, track given: TrackGeometry? = nil, tally: Tally = Tally()) -> [Spot] {
        var tuning = TrackTuningSnapshot.defaults
        tuning.trackID = trackID
        tuning.rivalCount = 0
        tuning.openEdges = nil
        tuning.crashOutMode = false
        var configuration = tuning.configuration
        configuration.damagePerHit = 0
        if !net { configuration.unstickSeconds = 0 }
        var engine = TrackEngine(track: given ?? tuning.track, configuration: configuration, laps: 99, pilots: 1)
        engine.state.phase = .racing
        let track = engine.track, r = configuration.shipRadius
        let template = engine.state.cars[0]
        var found: [Spot] = []

        func fly(_ engine: inout TrackEngine, ticks: Int, torque: Double, thrust: Bool) {
            for _ in 0 ..< ticks { engine.step(inputs: [0: PlayerInput(tick: engine.state.tick, torque: torque, thrust: thrust)]) }
        }
        for index in stride(from: 0, to: track.samples.count, by: every) {
            let sample = track.samples[index]
            for share in [-0.97, -0.6, 0, 0.6, 0.97] {
                let width = share >= 0 ? track.leftWidth[index] : track.rightWidth[index]
                let across = share * max(0, width - r * 0.93)
                for turn in [0.0, 0.5, 1.0, 1.5] {
                    let heading = atan2(sample.tangent.y, sample.tangent.x) + turn * .pi
                    var car = template
                    car.position = sample.point + sample.normal * across
                    car.heading = heading
                    car.velocity = .zero
                    car.sampleIndex = index
                    car.lapProgress = 0.5
                    car.lastProgress = track.placement(of: car.position, near: index).progress
                    engine.state.cars[0] = car
                    // Burn straight, no steering: the worst a pilot can do.
                    fly(&engine, ticks: 720, torque: 0, thrust: true)
                    tally.drops += 1
                    var free = engine.state.cars[0].wrecked || simd_distance(engine.state.cars[0].position, car.position) > r * 3
                    if !free { tally.slow += 1 }
                    // Sliding up and down a face is not stuck if steering leaves it.
                    let held = engine.state
                    for lock in [1.0, -1.0] where !free && steer {
                        engine.state = held
                        let from = engine.state.cars[0].position
                        fly(&engine, ticks: 90, torque: lock, thrust: false)
                        fly(&engine, ticks: 480, torque: 0, thrust: true)
                        free = engine.state.cars[0].wrecked || simd_distance(engine.state.cars[0].position, from) > r * 3
                    }
                    if !free { found.append(Spot(track: trackID, sample: index, across: across, heading: turn * .pi)) }
                }
            }
        }
        return found
    }

    @Test("The sweep bites: without the net a straight burn dead-ends in many places, with it almost none")
    func theNetFreesAStraightBurn() {
        let bare = Tally(), netted = Tally()
        _ = Self.stuck(on: "bristler", net: false, every: 8, steer: false, tally: bare)
        _ = Self.stuck(on: "bristler", net: true, every: 8, steer: false, tally: netted)
        #expect(bare.drops > 1000)
        #expect(bare.slow > 100, "the sweep found no dead ends to free: \(bare.slow)")
        #expect(netted.slow * 20 < bare.slow, "\(netted.slow) of \(bare.slow) left")
    }

    @Test("Off the gas a ship is left where it sits")
    func aParkedShipStays() {
        var tuning = TrackTuningSnapshot.defaults
        tuning.trackID = "oval"
        tuning.rivalCount = 0
        var engine = TrackEngine(track: tuning.track, configuration: tuning.configuration, laps: 9, pilots: 1)
        engine.state.phase = .racing
        engine.state.cars[0].velocity = .zero
        let from = engine.state.cars[0].position
        for _ in 0 ..< 720 { engine.step(inputs: [0: PlayerInput(tick: engine.state.tick, torque: 0, thrust: false)]) }
        #expect(simd_distance(engine.state.cars[0].position, from) < 0.05)
    }

    @Test("No ship is stuck for good anywhere on any track", arguments: TrackCatalog.all.map(\.id))
    func nowhereHoldsAShip(trackID: String) {
        let spots = Self.stuck(on: trackID, net: true)
        #expect(spots.isEmpty, "\(spots.count) stuck, first \(spots.prefix(3))")
    }
}
