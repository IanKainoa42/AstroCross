import Foundation
import Testing
import simd
@testable import WARBLECore

@Suite("Berm hold and squish")
struct BermFeelTests {
    @Test("Effective hold is min(hold, squish, cap), never above half of stock full")
    func clampedHoldIsTheMinimumOfHoldSquishAndCap() {
        let cap = TrackBlueprint.BermStretch.holdCap
        #expect(abs(cap - 0.5) < 1e-12)
        #expect(TrackBlueprint.BermStretch.clampedHold(hold: 1, squish: 0) == 0)
        #expect(TrackBlueprint.BermStretch.clampedHold(hold: 2, squish: 0) == 0)
        #expect(TrackBlueprint.BermStretch.clampedHold(hold: 1, squish: 1) == cap)
        #expect(TrackBlueprint.BermStretch.clampedHold(hold: 0.8, squish: 0.3) == 0.3)
        #expect(TrackBlueprint.BermStretch.clampedHold(hold: 0.2, squish: 0.8) == 0.2)
        #expect(TrackBlueprint.BermStretch.clampedHold(hold: -1, squish: 1) == 0)
        var stock = TrackBlueprint.BermStretch(
            side: .right,
            from: .init(piece: 0, along: 0),
            to: .init(piece: 0, along: 1)
        )
        #expect(stock.feltHold == 1 && stock.feltSquish == 0 && stock.effectiveHold == 0)
        stock.hold = 1.4
        stock.squish = 0.6
        #expect(stock.effectiveHold == cap)
    }

    @Test("A 100% hold / 0% squish berm releases, including at part throttle")
    func fullHoldZeroSquishReleases() {
        let configuration = RailFeelTests.configuration {
            $0.bermHold = TrackConfiguration().bermHold
            $0.railHold = TrackConfiguration().railHold
        }
        let sticky = TrackBlueprint.BermStretch(
            side: .right,
            from: .init(piece: RailFeelTests.straight, along: 0),
            to: .init(piece: RailFeelTests.straight, along: 1),
            hold: 1,
            squish: 0
        )
        let track = RailFeelTests.lab([sticky])
        var part = RailFeelTests.riding(track, piece: RailFeelTests.straight, along: 0.1, speed: 1.35, configuration: configuration)
        let partLeave = RailFeelTests.ticksToLeave(&part, angle: .pi / 4, duty: 2, limit: 150)
        #expect(partLeave != nil, "100% hold / 0% squish used to glue the ship at part throttle")
        var full = RailFeelTests.riding(track, piece: RailFeelTests.straight, along: 0.1, speed: 1.35, configuration: configuration)
        let peel = RailFeelTests.ticksToLeave(&full, angle: .pi / 4, limit: 150)
        #expect(peel != nil && peel! < 90)
    }

    @Test("Laid hold is clamped to the berm's squish")
    func holdIsClampedToSquish() {
        var blueprint = ShapingTests.blueprint()
        blueprint.berms = [.init(
            side: .left,
            from: .init(piece: ShapingTests.straight, along: 0.2),
            to: .init(piece: ShapingTests.straight, along: 0.8),
            hold: 1,
            squish: 0.25
        )]
        let track = TrackGeometry(blueprint: blueprint)
        let index = ShapingTests.index(track, piece: ShapingTests.straight, along: 0.5)
        #expect(abs(track.bermSquish(.left, at: index) - 0.25) < 0.02)
        #expect(abs(track.bermHoldScale(.left, at: index) - 0.25) < 0.02)
    }

    @Test("Old berm JSON without hold/squish, and one stored at 100/0, still decode and clamp")
    func oldBermDataDecodesAndClamps() throws {
        let missing = Data(#"""
        {"depth":0.08,"from":{"along":0,"piece":4},"side":1,"to":{"along":1,"piece":4}}
        """#.utf8)
        let bare = try JSONDecoder().decode(TrackBlueprint.BermStretch.self, from: missing)
        #expect(bare.hold == nil && bare.squish == nil)
        #expect(bare.feltHold == 1 && bare.feltSquish == 0)
        #expect(bare.effectiveHold == 0)

        let sticky = Data(#"""
        {"depth":0.08,"from":{"along":0,"piece":4},"hold":2,"side":1,"squish":0,"to":{"along":1,"piece":4}}
        """#.utf8)
        let loaded = try JSONDecoder().decode(TrackBlueprint.BermStretch.self, from: sticky)
        #expect(loaded.hold == 2 && loaded.squish == 0)
        #expect(loaded.effectiveHold == 0)

        let blueprint = ShapingTests.blueprint(berms: [loaded])
        let track = TrackGeometry(blueprint: blueprint)
        let index = ShapingTests.index(track, piece: ShapingTests.straight, along: 0.5)
        #expect(track.berm(.right, at: index) > 0)
        #expect(track.bermHoldScale(.right, at: index) == 0)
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
