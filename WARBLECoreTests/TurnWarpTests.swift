import Foundation
import Testing
import simd
@testable import WARBLECore

/// Time warps that take turns (Ian 2026-12-30: "something new, both per lap
/// and per track"): the side that is open changes each time a ship crosses the line.
@Suite("Turn-taking time warps") struct TurnWarpTests {
    static func track(turns: Bool) -> TrackGeometry {
        var blueprint = TrackCatalog.builtInBlueprints.first { $0.id == "oval" }!
        blueprint.islands = []; blueprint.slopes = []; blueprint.berms = []; blueprint.insideBerms = nil; blueprint.insideLines = []
        blueprint.pads = [0, 1].map { turn in
            var pad = TrackBlueprint.SlopePad(at: .init(piece: 2, along: 0.5), across: turn == 0 ? 0.52 : -0.52, length: 0.7, width: 0.85, warp: 0.7)
            pad.turn = turns ? turn : nil
            return pad
        }
        return TrackGeometry(blueprint: blueprint)
    }

    /// Speed left after a full burn through the pocket on one side.
    static func speed(_ side: RailSide, lap: Int) -> Double {
        let track = track(turns: true)
        var engine = TrackEngine(track: track, configuration: TrackTuningSnapshot.defaults.configuration, laps: 9, pilots: 1)
        engine.state.phase = .racing
        let i = track.pads[0].centre, s = track.samples[i]
        var car = engine.state.cars[0]
        car.position = s.point + s.normal * (side.sign * 0.23)
        car.velocity = s.tangent * 2
        car.heading = atan2(s.tangent.y, s.tangent.x)
        car.sampleIndex = i
        car.lapsCompleted = lap
        car.lapProgress = Double(lap) + Double(i) / Double(track.samples.count)
        engine.state.cars[0] = car
        for _ in 0 ..< 12 { engine.step(inputs: [0: PlayerInput(tick: engine.state.tick, torque: 0, thrust: true)]) }
        return simd_length(engine.state.cars[0].velocity)
    }

    @Test("The open side swaps every lap", arguments: 0 ..< 4)
    func swaps(lap: Int) {
        let left = Self.speed(.left, lap: lap), right = Self.speed(.right, lap: lap)
        #expect(lap % 2 == 0 ? left < right * 0.8 : right < left * 0.8, "lap \(lap): left \(left), right \(right)")
    }

    @Test("A warp with no turn is there every lap")
    func steady() {
        let track = Self.track(turns: false), i = track.pads[0].centre
        for lap in 0 ..< 4 { #expect(track.warp(at: i, offset: 0.23, lap: lap) > 0.5) }
    }

    @Test("The turn is saved with the track, and an older track saves as it did")
    func roundTrip() throws {
        let pads = Self.track(turns: true).blueprint.pads
        #expect(try JSONDecoder().decode([TrackBlueprint.SlopePad].self, from: JSONEncoder().encode(pads)) == pads)
        #expect(!String(decoding: try JSONEncoder().encode(Self.track(turns: false).blueprint.pads), as: UTF8.self).contains("turn"))
    }
}
