import Foundation
import Testing
import simd
@testable import WARBLECore

/// Ian, 2026-12-20: inside berms beside a bunker "should definitely be
/// independent of its shape", "I would like to be able to control how
/// wide", "I still want the Bezier curves to be smoother", and "the inside
/// berm should give us a pinch more speed".
@Suite("Inside lines keep their own shape") struct InsideLineShapeTests {
    private func line(width: Double? = nil, across: Double = 0.6) -> TrackBlueprint.InsideLine {
        TrackBlueprint.InsideLine(points: [
            .init(at: .init(piece: 0, along: 0.1), across: across),
            .init(at: .init(piece: 0, along: 0.9), across: across),
        ], curve: true, width: width)
    }

    private func track(teeth: Bool, width: Double? = nil) -> TrackGeometry {
        let warble: TrackBlueprint.Warble? = teeth ? .teeth(side: .left, spacing: 0.35, depth: 0.06) : nil
        return TrackGeometry(blueprint: TrackBlueprint(id: "zz_inside", name: "Inside", blurb: "", pieces: [
            .straight(3.0, 0.45, warble), .left(1.2, 120, 0.45), .flex(0.45), .left(1.6, 120, 0.45), .flex(0.45), .left(1.6, 120, 0.45),
        ], insideLines: [line(width: width)]))
    }

    private func middle(_ track: TrackGeometry) -> Range<Int> {
        let a = track.arcLength(of: .init(piece: 0, along: 0.3))!, b = track.arcLength(of: .init(piece: 0, along: 0.7))!
        return track.sampleIndex(atArcLength: a) ..< track.sampleIndex(atArcLength: b)
    }

    @Test func aLineBesideBunkerTeethKeepsItsOwnShape() {
        let plain = track(teeth: false), toothed = track(teeth: true)
        #expect(plain.samples.count == toothed.samples.count)
        var pressed = 0.0
        for i in middle(plain) {
            pressed = max(pressed, plain.leftWidth[i] - toothed.leftWidth[i])
            #expect(abs(toothed.insideLanes[1].offset[i] - plain.insideLanes[1].offset[i]) < 1e-9)
            #expect(abs(toothed.lineWidth[i] - plain.lineWidth[i]) < 1e-9)
        }
        // The teeth really do press the rail in beside it.
        #expect(pressed > 0.03)
    }

    @Test func aLineOnlyGivesWayWhereAWallStandsAcrossIt() {
        // Laid right out at the rail, the teeth are in its way: there it
        // stays on the road.
        let toothed = TrackGeometry(blueprint: TrackBlueprint(id: "zz_edge", name: "Edge", blurb: "", pieces: [
            .straight(3.0, 0.45, .teeth(side: .left, spacing: 0.35, depth: 0.06)), .left(1.2, 120, 0.45), .flex(0.45), .left(1.6, 120, 0.45), .flex(0.45), .left(1.6, 120, 0.45),
        ], insideLines: [line(across: 1)]))
        for i in middle(toothed) {
            #expect(toothed.insideLanes[1].offset[i] <= toothed.uncutLeft[i] + 1e-9)
        }
    }

    @Test func widthSetsHowWideTheRutGrabs() throws {
        let i = middle(track(teeth: false)).lowerBound
        #expect(track(teeth: false).insideLanes[1].thickness(at: i) == 1)
        #expect(track(teeth: false, width: 2).insideLanes[1].thickness(at: i) == 2)
        #expect(track(teeth: false, width: 0.5).insideLanes[1].thickness(at: i) == 0.5)
        // Clamped to the slider's range.
        #expect(track(teeth: false, width: 9).insideLanes[1].thickness(at: i) == TrackBlueprint.InsideLine.widthRange.upperBound)
        // Saved and loaded with the track; a stock line saves no width.
        let wide = try JSONDecoder().decode(TrackBlueprint.InsideLine.self, from: JSONEncoder().encode(line(width: 1.75)))
        #expect(wide.width == 1.75)
        let stock = String(data: try JSONEncoder().encode(line()), encoding: .utf8) ?? ""
        #expect(!stock.contains("width"))
        let old = try JSONDecoder().decode(TrackBlueprint.InsideLine.self, from: Data(#"{"points":[]}"#.utf8))
        #expect(old.width == nil)
    }

    @Test func anchoredCurvesAreSampledFinerThanTheTrack() {
        let curve = TrackGeometry.curved([(at: 0, across: 0), (at: 1, across: 0.8), (at: 2.5, across: -0.4)])
        let steps = zip(curve.dropFirst(), curve).map { $0.at - $1.at }
        #expect((steps.max() ?? 1) <= TrackGeometry.curveStep + 1e-9)
        // Finer than the track's own samples (about 0.016).
        #expect(TrackGeometry.curveStep < 0.01)
    }

    /// Bristler's island stood on its cut, and the cut drove ships into it.
    @Test func aCutClosesShortOfAnIsland() {
        for track in TrackCatalog.onlineTracks.map({ TrackCatalog.track(id: $0.id) }) {
            for block in track.blocks {
                for lane in track.insideLanes {
                    for i in track.samples.indices where lane.strength[i] > 0.05 && track.sameLevel(i, block.sampleIndex) {
                        let at = track.samples[i].point + track.samples[i].normal * lane.offset[i]
                        #expect(simd_distance(block.closest(to: at), at) > block.radius + TrackGeometry.racingRadius, "\(track.id) @\(i)")
                    }
                }
            }
        }
    }

    @Test func theInsideBermGivesAPinchMoreSpeed() {
        let t = TrackGeometry(blueprint: TrackBlueprint(id: "zz_speed", name: "Speed", blurb: "", pieces: [
            .straight(4.0, 0.45), .left(1.2, 120, 0.45), .flex(0.45), .left(1.6, 120, 0.45), .flex(0.45), .left(1.6, 120, 0.45),
        ], insideLines: [line(across: 0)]))
        let configuration = TrackTuningSnapshot.defaults.configuration
        let i = t.sampleIndex(atArcLength: t.arcLength(of: .init(piece: 0, along: 0.5))!)
        let sample = t.samples[i]
        // Just over the old cap (burnTopSpeed x (1 + bermSpeedCap)): the
        // line still drives it on, up to the new one.
        let old = TrackEngine.raceTop(configuration) * (1 + configuration.bermSpeedCap)
        var car = CarState(position: sample.point, heading: atan2(sample.tangent.y, sample.tangent.x), sampleIndex: i, lapProgress: 0, lastProgress: 0)
        car.velocity = sample.tangent * (old * 1.01)
        let placement = t.placement(of: car.position, near: i)
        guard let lane = t.insideLane(near: placement.offset, at: i) else { Issue.record("no lane"); return }
        for _ in 0 ..< 240 {
            TrackEngine.rut(&car, lane: lane, placement: placement, track: t, configuration: configuration)
        }
        let cap = TrackEngine.raceTop(configuration) * TrackEngine.rutCeiling
        #expect(car.speed > old * 1.01 + 1e-4)
        #expect(car.speed <= cap + 1e-9)
    }
}
