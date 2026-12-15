import Foundation
import Testing
import simd
@testable import WARBLECore

/// Stage C: drawn inside lines are anchored curves like ride lines.
@Suite("Anchored inside lines") struct AnchoredInsideLineTests {
    static func lane(_ line: TrackBlueprint.InsideLine) -> (track: TrackGeometry, offsets: [Double], strength: [Double]) {
        let base = RailFeelTests.lab()
        var blueprint = base.blueprint
        blueprint.insideLines = [line]
        let track = TrackGeometry(blueprint: blueprint)
        return (track, track.insideLanes[1].offset, track.insideLanes[1].strength)
    }

    static func anchors(_ across: [Double], track: TrackGeometry) -> [TrackBlueprint.InsideLine.Point] {
        let span = track.pieceSpans[RailFeelTests.straight]
        return across.enumerated().map { number, a in
            let arc = span.lowerBound + (span.upperBound - span.lowerBound) * (0.1 + 0.8 * Double(number) / Double(across.count - 1))
            return .init(at: track.spot(atArcLength: arc), across: a)
        }
    }

    @Test("A curve inside line runs smoothly through its anchors, like a ride line")
    func curveRunsThroughAnchors() {
        let base = RailFeelTests.lab()
        let points = Self.anchors([0, 0.5, -0.3, 0], track: base)
        let laid = Self.lane(.init(points: points, curve: true))
        // Through every anchor (the uncut road is the lab's own road here).
        for point in points.dropFirst().dropLast() {
            let index = laid.track.sampleIndex(atArcLength: laid.track.arcLength(of: point.at)!)
            #expect(laid.strength[index] > 0.05)
            #expect(abs(laid.track.uncutAcross(offset: laid.offsets[index], at: index) - point.across) < 0.06, "at \(point.across): \(laid.track.uncutAcross(offset: laid.offsets[index], at: index))")
        }
        // Smooth: no kinks between samples where it holds.
        let held = laid.offsets.indices.filter { laid.strength[$0] > 0.5 }
        var worst = 0.0
        for i in held.dropFirst().dropLast() where held.contains(i - 1) && held.contains(i + 1) {
            worst = max(worst, abs(laid.offsets[i + 1] - 2 * laid.offsets[i] + laid.offsets[i - 1]))
        }
        #expect(worst < 0.01, "second difference \(worst)")
    }

    @Test("Handles shape the line, mirror with the track, and old lines still read")
    func handlesAndCompatibility() throws {
        let base = RailFeelTests.lab()
        let points = Self.anchors([0, 0.4, 0], track: base)
        let plain = Self.lane(.init(points: points, curve: true))
        let bent = Self.lane(.init(points: points, curve: true, handles: [
            .init(along: 0.1, across: 0, back: 0.1), .init(along: 0.3, across: 0.4, back: 0.3), .init(along: 0.1, across: 0, back: 0.1),
        ]))
        #expect(zip(plain.offsets, bent.offsets).contains { abs($0 - $1) > 1e-3 })
        // Mirror flips the handles too.
        var blueprint = base.blueprint
        blueprint.insideLines = [.init(points: points, curve: true, handles: [.init(along: 0.2, across: 0.1, back: 0.2, backAcross: -0.05)])]
        let mirrored = blueprint.mirrored()
        #expect(mirrored.insideLines[0].curve == true)
        #expect(mirrored.insideLines[0].handles?[0].across == -0.1)
        #expect(mirrored.insideLines[0].handles?[0].backAcross == 0.05)
        // A line saved before anchors decodes as freehand, and a curve line round-trips.
        let old = try JSONDecoder().decode(TrackBlueprint.InsideLine.self, from: Data(#"{"points":[]}"#.utf8))
        #expect(old.curve == nil && old.handles == nil)
        let line = TrackBlueprint.InsideLine(points: points, curve: true)
        #expect(try JSONDecoder().decode(TrackBlueprint.InsideLine.self, from: JSONEncoder().encode(line)) == line)
        // Nil fields are left out, so built-in tracks hash the same.
        let json = String(decoding: try JSONEncoder().encode(TrackBlueprint.InsideLine(points: points)), as: UTF8.self)
        #expect(!json.contains("curve") && !json.contains("handles"))
    }
}

