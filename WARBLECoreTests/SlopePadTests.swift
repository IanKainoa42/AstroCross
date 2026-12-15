import Foundation
import Testing
import simd
@testable import WARBLECore

@Suite("Slope pads")
struct SlopePadTests {
    static func track(_ pads: [TrackBlueprint.SlopePad]) -> TrackGeometry {
        TrackGeometry(blueprint: TrackBlueprint(id: "pad", name: "Pad", blurb: "", pieces: [
            .straight(4, 0.45), .left(1.2, 90, 0.45), .straight(2, 0.45), .left(1.2, 90, 0.45),
            .flex(0.45), .left(1.2, 90, 0.45), .flex(0.45), .left(1.2, 90, 0.45),
        ], pads: pads))
    }

    @Test("A pad pulls only inside its patch, towards its angle")
    func patch() {
        let pad = TrackBlueprint.SlopePad(at: .init(piece: 0, along: 0.5), across: 0, length: 0.6, width: 0.8, angle: 90, depth: 2)
        let track = Self.track([pad])
        let mid = track.samples.indices.min { abs(track.samples[$0].arcLength - track.pieceSpans[0].lowerBound - 0.5 * (track.pieceSpans[0].upperBound - track.pieceSpans[0].lowerBound)) < abs(track.samples[$1].arcLength - track.pieceSpans[0].lowerBound - 0.5 * (track.pieceSpans[0].upperBound - track.pieceSpans[0].lowerBound)) }!
        let inside = track.padPull(at: mid, offset: 0)
        #expect(simd_length(inside) > 1.5)
        #expect(abs(simd_dot(inside, track.samples[mid].tangent)) < 0.01)
        #expect(track.padPull(at: mid, offset: 0.9 * 0.45) == .zero)
        #expect(track.padPull(at: 0, offset: 0) == .zero)
    }

    @Test("Painted forces follow starting thrust and buildup while coasting", arguments: GlideMode.allCases)
    func glidePull(_ mode: GlideMode) {
        let piece = ObstacleTests.straight
        let track = ObstacleTests.track {
            $0.slopes = [.init(side: .left, from: .init(piece: piece, along: 0.1),
                               to: .init(piece: piece, along: 0.9), depth: 1, angle: 0)]
            $0.pads = [.init(at: .init(piece: piece, along: 0.5), across: 0,
                             length: 1, width: 0.8, angle: 90, depth: 1)]
        }
        var race = ObstacleTests.flying(track, along: 0.5, offset: 0, speed: 0)
        let start = race.state.player
        let sample = track.samples[start.sampleIndex]
        func pull(_ config: TrackConfiguration, speed: Double) -> SIMD2<Double> {
            race.updateConfiguration(config)
            race.state.cars[0] = start
            let velocity = sample.tangent * speed
            race.state.cars[0].velocity = velocity
            var events: [TrackEvent] = []
            race.settle(car: 0, events: &events)
            return (race.state.player.velocity - velocity) / config.stepDuration
        }
        let classic = pull(TrackTuningSnapshot.defaults.configuration, speed: 0)
        #expect(abs(simd_dot(classic, sample.normal)) > 1)
        #expect(abs(simd_dot(classic, sample.tangent)) > 1)
        let launch = TrackTuningSnapshot(glideMode: mode).configuration.thrustAcceleration
        for (startScale, buildup) in [(0.25, 2.0), (1.0, 0.0), (1.0, 1.0)] {
            let config = TrackTuningSnapshot(glideMode: mode, glideStart: startScale, glideBuildup: buildup).configuration
            for fraction in [0, 0.5, 1.0, 1.5] {
                let expected = launch * (startScale + 2 * buildup * min(1, fraction)) / 2.75
                let actual = pull(config, speed: fraction * config.terminalSpeed)
                #expect(simd_distance(actual, classic * expected) < 1e-9)
            }
        }
    }

    @Test("Pads survive a round trip through Codable")
    func codable() throws {
        let pad = TrackBlueprint.SlopePad(at: .init(piece: 0, along: 0.5))
        let blueprint = TrackBlueprint(id: "p", name: "P", blurb: "", pieces: [.straight(1, 0.45)], pads: [pad])
        let back = try JSONDecoder().decode(TrackBlueprint.self, from: JSONEncoder().encode(blueprint))
        #expect(back.pads == [pad])
    }

    @Test("A one-direction slope pulls the same world way all round a turn")
    func fixedSlope() {
        func track(_ fixed: Bool?) -> TrackGeometry {
            TrackGeometry(blueprint: TrackBlueprint(id: "f", name: "F", blurb: "", pieces: [
                .straight(4, 0.45), .left(1.2, 90, 0.45), .straight(2, 0.45), .left(1.2, 90, 0.45),
                .flex(0.45), .left(1.2, 90, 0.45), .flex(0.45), .left(1.2, 90, 0.45),
            ], slopes: [.init(side: .left, from: .init(piece: 1, along: 0), to: .init(piece: 1, along: 1), depth: 2, angle: 90, fixed: fixed)]))
        }
        let fixed = track(true), turning = track(nil)
        let span = fixed.pieceSpans[1]
        let inside = fixed.samples.indices.filter { span.contains(fixed.samples[$0].arcLength) }
        let a = inside[inside.count / 4], b = inside[3 * inside.count / 4]
        func unit(_ v: SIMD2<Double>) -> SIMD2<Double> { v / simd_length(v) }
        #expect(simd_dot(unit(fixed.slopeVector(at: a)), unit(fixed.slopeVector(at: b))) > 0.999)
        #expect(simd_dot(unit(turning.slopeVector(at: a)), unit(turning.slopeVector(at: b))) < 0.9)
    }
}
