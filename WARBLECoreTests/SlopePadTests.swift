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

    @Test("Pads survive a round trip through Codable")
    func codable() throws {
        let pad = TrackBlueprint.SlopePad(at: .init(piece: 0, along: 0.5))
        let blueprint = TrackBlueprint(id: "p", name: "P", blurb: "", pieces: [.straight(1, 0.45)], pads: [pad])
        let back = try JSONDecoder().decode(TrackBlueprint.self, from: JSONEncoder().encode(blueprint))
        #expect(back.pads == [pad])
    }
}
