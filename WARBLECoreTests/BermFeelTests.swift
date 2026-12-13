import Foundation
import Testing
import simd
@testable import WARBLECore

@Suite("Berm hold and squish")
struct BermFeelTests {
    @Test("Hold does not depend on squish: a stock berm (squish 0) holds at full")
    func stockBermHoldsAtFull() {
        let blueprint = ShapingTests.blueprint(berms: [.init(
            side: .right,
            from: .init(piece: ShapingTests.straight, along: 0.1),
            to: .init(piece: ShapingTests.straight, along: 0.9)
        )])
        let track = TrackGeometry(blueprint: blueprint)
        let index = ShapingTests.index(track, piece: ShapingTests.straight, along: 0.5)
        #expect(track.berm(.right, at: index) > 0)
        #expect(track.bermSquish(.right, at: index) == 0)
        #expect(track.bermHoldScale(.right, at: index) == 1)
    }

    @Test("Hold and squish survive a JSON round-trip on the blueprint")
    func holdAndSquishRoundTripThroughJSON() throws {
        var blueprint = ShapingTests.blueprint(berms: [
            .init(
                side: .right,
                from: .init(piece: ShapingTests.straight, along: 0.1),
                to: .init(piece: ShapingTests.straight, along: 0.9),
                hold: 0.4,
                squish: 0.7
            )
        ])
        blueprint.origin = "oval"
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let data = try encoder.encode(blueprint)
        let json = try #require(String(data: data, encoding: .utf8))
        #expect(json.contains("\"hold\":"))
        #expect(json.contains("\"squish\":"))
        let back = try JSONDecoder().decode(TrackBlueprint.self, from: data)
        #expect(back.berms.count == 1)
        #expect(back.berms[0].hold == 0.4)
        #expect(back.berms[0].squish == 0.7)
        #expect(try encoder.encode(back) == data)
        let track = TrackGeometry(blueprint: back)
        let index = ShapingTests.index(track, piece: ShapingTests.straight, along: 0.5)
        #expect(abs(track.bermHoldScale(.right, at: index) - 0.4) < 0.02)
    }

    @Test("Authored 0% hold stays 0 instead of falling back to stock full hold")
    func zeroHoldStaysZero() {
        let blueprint = ShapingTests.blueprint(berms: [.init(
            side: .right,
            from: .init(piece: ShapingTests.straight, along: 0.1),
            to: .init(piece: ShapingTests.straight, along: 0.9),
            hold: 0,
            squish: 0.35
        )])
        let track = TrackGeometry(blueprint: blueprint)
        let index = ShapingTests.index(track, piece: ShapingTests.straight, along: 0.5)
        #expect(track.berm(.right, at: index) > 0)
        #expect(track.bermHoldScale(.right, at: index) == 0)
        #expect(abs(track.bermSquish(.right, at: index) - 0.35) < 0.02)
    }

    @Test("Squish springs a ship back onto the track instead of gluing it into the wall")
    func squishReboundsBackOntoTrack() {
        let blueprint = ShapingTests.blueprint(berms: [.init(
            side: .right,
            from: .init(piece: ShapingTests.straight, along: 0.1),
            to: .init(piece: ShapingTests.straight, along: 0.9),
            hold: 0.25,
            squish: 0.8,
            // A flat berm: per-berm squish is the spring off a berm with no
            // bowl. Since bowls are stock (sim 91) a stock berm is a bowl and
            // tops out with no bounce; bowl squish is BermCurveTests'.
            slope: 0
        )])
        let track = TrackGeometry(blueprint: blueprint)
        var config = TrackTuningSnapshot.defaults.configuration
        config.rivalCount = 0
        var race = TrackEngine(track: track, configuration: config, laps: 2)
        let index = ShapingTests.index(track, piece: ShapingTests.straight, along: 0.3)
        let sample = track.samples[index]
        let limit = track.halfWidth(.right, index: index) - config.shipRadius
        // Just past the rail limit, diving squarely into the right berm.
        let pos = sample.point - sample.normal * (limit + 0.002)
        let placement = track.placement(of: pos, near: index)
        race.state.cars[0].position = pos
        race.state.cars[0].velocity = sample.tangent * 0.5 - sample.normal * 0.6
        race.state.cars[0].heading = atan2(sample.tangent.y, sample.tangent.x)
        race.state.cars[0].sampleIndex = placement.sampleIndex
        race.state.cars[0].lastProgress = placement.progress
        race.state.cars[0].lapProgress = placement.progress
        race.state.cars[0].railOffset = placement.offset
        race.state.phase = .racing

        race.step(input: .idle(tick: 0))
        // After hitting a squishy right berm, velocity must point back inward (+normal), never deeper into the wall.
        let inward = simd_dot(race.state.player.velocity, sample.normal)
        #expect(inward > 0.1, "squishy berm must rebound back onto the track, got inward=\(inward)")
    }

    @Test("A slow ship against a berm is never trapped like a flytrap")
    func slowShipIsNotTrappedOnBerm() {
        let blueprint = ShapingTests.blueprint(berms: [.init(
            side: .right,
            from: .init(piece: ShapingTests.straight, along: 0.1),
            to: .init(piece: ShapingTests.straight, along: 0.9),
            hold: 1.0,
            squish: 0.5
        )])
        let track = TrackGeometry(blueprint: blueprint)
        var config = TrackTuningSnapshot.defaults.configuration
        config.rivalCount = 0
        var race = TrackEngine(track: track, configuration: config, laps: 2)
        let index = ShapingTests.index(track, piece: ShapingTests.straight, along: 0.25)
        let sample = track.samples[index]
        let limit = track.halfWidth(.right, index: index) - config.shipRadius
        let pos = sample.point - sample.normal * limit
        let placement = track.placement(of: pos, near: index)
        race.state.cars[0].position = pos
        // Almost stopped, nose pointed gently off the right rail into the lane.
        race.state.cars[0].velocity = sample.tangent * 0.06
        race.state.cars[0].heading = atan2(sample.tangent.y, sample.tangent.x) + 0.45
        race.state.cars[0].sampleIndex = placement.sampleIndex
        race.state.cars[0].lastProgress = placement.progress
        race.state.cars[0].lapProgress = placement.progress
        race.state.cars[0].railOffset = placement.offset
        race.state.phase = .racing

        for tick in 0 ..< 60 {
            race.step(input: PlayerInput(tick: UInt64(tick), torque: 0, thrust: true))
        }
        let endPlacement = track.placement(of: race.state.player.position, near: race.state.player.sampleIndex)
        let gap = (track.halfWidth(.right, at: endPlacement) - config.shipRadius) + endPlacement.offset
        #expect(gap > config.shipRadius, "ship remained stuck to berm wall (gap=\(gap))")
        #expect(race.state.player.speed > 0.3, "ship could not accelerate away from berm (speed=\(race.state.player.speed))")
    }
}
