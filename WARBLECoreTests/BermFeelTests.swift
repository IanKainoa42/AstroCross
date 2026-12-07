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
}
