import Foundation
import Testing
@testable import WARBLECore

@Suite struct RhythmWallTests {
    @Test func aOneWallTripleKeepsEveryPocketOnTheFirstWall() throws {
        let one = TrackBlueprint.Rhythm(piece: 0, count: 3, startSide: .right, oneWall: true)
        #expect((0 ..< 3).map(one.side(ofPocket:)) == [.right, .right, .right])
        let swapping = TrackBlueprint.Rhythm(piece: 0, count: 3, startSide: .right)
        #expect((0 ..< 3).map(swapping.side(ofPocket:)) == [.right, .left, .right])

        let data = try JSONEncoder().encode(one)
        #expect(try JSONDecoder().decode(TrackBlueprint.Rhythm.self, from: data) == one)
        // Saved tracks without the key keep swapping walls.
        let plain = try JSONEncoder().encode(swapping)
        #expect(!String(decoding: plain, as: UTF8.self).contains("oneWall"))
        #expect(try JSONDecoder().decode(TrackBlueprint.Rhythm.self, from: plain).oneWall == false)
    }
}
