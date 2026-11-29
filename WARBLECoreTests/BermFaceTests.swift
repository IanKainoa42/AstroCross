import Foundation
import Testing
import simd
@testable import WARBLECore

/// Ian, 2026-11-29: a painted berm is a face that steepens toward its rail
/// and keeps ships off it without braking them; an inside berm is a smooth
/// well that never costs speed going in or out.
@Suite("Berm face and inside well")
struct BermFaceTests {
    static func lab(berms: [TrackBlueprint.BermStretch] = [], inside: [TrackBlueprint.BermStretch] = []) -> TrackGeometry {
        var blueprint = TrackBlueprint(id: "lab", name: "Lab", blurb: "", pieces: [
            .flex(0.45), .left(1.2, 90, 0.45), .flex(0.45), .left(1.2, 90, 0.45),
            .straight(5.0, 0.45), .left(1.2, 90, 0.45), .straight(5.0, 0.45), .left(1.2, 90, 0.45),
        ], berms: berms)
        blueprint.insideBerms = inside
        return TrackGeometry(blueprint: blueprint)
    }

    static let straight = 4
    static let corner = 5
    static func stretch(_ piece: Int, _ side: RailSide = .right) -> TrackBlueprint.BermStretch {
        .init(side: side, from: .init(piece: piece, along: 0), to: .init(piece: piece, along: 1))
    }

    static func race(_ track: TrackGeometry, piece: Int, along: Double, offset: Double, velocity: (SIMD2<Double>, SIMD2<Double>) -> SIMD2<Double>) -> TrackEngine {
        var configuration = TrackTuningSnapshot.defaults.configuration
        configuration.rivalCount = 0
        var race = TrackEngine(track: track, configuration: configuration, laps: 3)
        let span = track.pieceSpans[piece]
        let index = track.sampleIndex(atArcLength: span.lowerBound + (span.upperBound - span.lowerBound) * along)
        let sample = track.samples[index]
        let position = sample.point + sample.normal * offset
        let placement = track.placement(of: position, near: index)
        let v = velocity(sample.tangent, sample.normal)
        race.state.cars[0].position = position
        race.state.cars[0].velocity = v
        race.state.cars[0].heading = atan2(v.y, v.x)
        race.state.cars[0].sampleIndex = placement.sampleIndex
        race.state.cars[0].railOffset = placement.offset
        race.state.cars[0].lastProgress = placement.progress
        race.state.cars[0].lapProgress = placement.progress
        race.state.phase = .racing
        return race
    }

    @Test("A painted berm's face turns a ship off its rail and keeps its speed", arguments: [15.0, 25.0, 35.0])
    func faceKeepsShipsOffTheRail(degrees: Double) {
        for berms in [[TrackBlueprint.BermStretch](), [Self.stretch(Self.straight)]] {
            let track = Self.lab(berms: berms)
            let angle = degrees * .pi / 180
            var race = Self.race(track, piece: Self.straight, along: 0.2, offset: 0) { t, n in
                (t * cos(angle) - n * sin(angle)) * 0.9
            }
            let start = race.state.player.speed
            var touched = false
            var slowest = start
            for _ in 0 ..< 400 {
                race.step(input: PlayerInput(tick: 0, torque: 0, thrust: false))
                let car = race.state.player
                // Until it heads back across the middle, for the far rail has no berm.
                guard track.pieceSpans[Self.straight].contains(track.samples[car.sampleIndex].arcLength),
                      car.railOffset <= 0.01 else { break }
                touched = touched || car.railContact
                slowest = min(slowest, car.speed)
            }
            if berms.isEmpty {
                #expect(touched, "a bare rail at \(degrees)° should still be struck")
            } else {
                #expect(!touched, "the berm let a \(degrees)° ship reach the rail")
                #expect(slowest > start * 0.97, "the berm braked a \(degrees)° ship: \(slowest) of \(start)")
            }
        }
    }

    @Test("Crossing an inside berm costs no speed", arguments: [0.1, 0.3])
    func insideBermKeepsSpeed(across: Double) {
        let track = Self.lab(inside: [Self.stretch(Self.straight), Self.stretch(Self.corner)])
        for piece in [Self.straight, Self.corner] {
            for sign in [-1.0, 1.0] {
                var race = Self.race(track, piece: piece, along: 0.1, offset: sign * 0.3) { t, n in
                    (t - n * (sign * across)) * 0.9
                }
                let start = race.state.player.speed
                var slowest = start
                for _ in 0 ..< 60 {
                    race.step(input: PlayerInput(tick: 0, torque: 0, thrust: false))
                    let car = race.state.player
                    guard !car.railContact else { break }
                    slowest = min(slowest, car.speed)
                }
                #expect(slowest >= start - 1e-6, "piece \(piece) side \(sign) across \(across): \(slowest) of \(start)")
            }
        }
    }
}
