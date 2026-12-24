import Foundation
import Testing
import simd
@testable import WARBLECore

/// The cyan rut is drawn as segments from each sample on it to the next.
/// Past a rut's end the lane's offset is back at its default 0, so a segment
/// drawn on to that sample shot straight across to the centreline (Led Tasso
/// lane 1, Oval lane 3, Lady Lamp lanes 1, 3 and 8, Shave Ice lane 4).
@Suite("Cyan rut segments stop at the rut's end") struct InsideBermSegmentTests {
    /// Samples the race scene strides by (1) and the track preview by (4).
    private let strides = [1, 4]

    private func builtIns() -> [TrackGeometry] { TrackCatalog.onlineTracks }

    private func drawnSegments(_ track: TrackGeometry, lane: Int, stride: Int) -> [(Int, Int)] {
        let count = track.samples.count
        return Swift.stride(from: 0, to: count, by: stride).compactMap { i in
            let next = (i + stride) % count
            return track.drawsInsideBermSegment(lane: lane, from: i, to: next) ? (i, next) : nil
        }
    }

    @Test func noDrawnSegmentReachesASampleOffTheRut() {
        var checked = 0
        for track in builtIns() {
            for lane in track.insideLanes.indices {
                let strength = track.insideLanes[lane].strength
                for stride in strides {
                    for (i, next) in drawnSegments(track, lane: lane, stride: stride) {
                        checked += 1
                        #expect(strength[i] > 0.05, "\(track.id) lane \(lane) starts off the rut at \(i)")
                        #expect(strength[next] > 0, "\(track.id) lane \(lane) segment \(i)->\(next) (stride \(stride)) reaches a sample off the rut")
                    }
                }
            }
        }
        #expect(checked > 1000, "segments checked \(checked)")
    }

    @Test func onlyTheSegmentsPastARutsEndAreDropped() {
        // Every segment the old rule drew (start on the rut) is still drawn,
        // unless the sample it reaches has no strength at all.
        var dropped: [String] = []
        for track in builtIns() {
            for lane in track.insideLanes.indices {
                let strength = track.insideLanes[lane].strength
                let count = strength.count
                for stride in strides {
                    for i in Swift.stride(from: 0, to: count, by: stride) where strength[i] > 0.05 {
                        let next = (i + stride) % count
                        let drawn = track.drawsInsideBermSegment(lane: lane, from: i, to: next)
                        #expect(drawn == (strength[next] > 0), "\(track.id) lane \(lane) \(i)->\(next)")
                        if !drawn, stride == 1 { dropped.append("\(track.id) \(lane) \(i)") }
                    }
                }
            }
        }
        #expect(dropped.sorted() == [
            "ladylamp 1 1147", "ladylamp 3 1108", "ladylamp 8 832",
            "lasso 1 1000", "oval 3 444", "shaveice 4 1951",
        ], "dropped \(dropped)")
    }

    @Test func theOldRuleDidShootAcrossToTheCentreline() {
        // The six ends really were the 90-degree spurs: the rut sat well off
        // the centreline and the next sample's offset was back at 0.
        let ends: [(String, Int, Int)] = [
            ("ladylamp", 1, 1147), ("ladylamp", 3, 1108), ("ladylamp", 8, 832),
            ("lasso", 1, 1000), ("oval", 3, 444), ("shaveice", 4, 1951),
        ]
        for (id, lane, i) in ends {
            guard let track = builtIns().first(where: { $0.id == id }) else { Issue.record("no \(id)"); continue }
            let next = (i + 1) % track.samples.count
            let l = track.insideLanes[lane]
            #expect(l.strength[i] > 0.05 && l.strength[next] == 0, "\(id) lane \(lane) at \(i)")
            #expect(abs(l.offset[i]) > 0.1 && l.offset[next] == 0, "\(id) lane \(lane) offsets \(l.offset[i]) \(l.offset[next])")
            #expect(!track.drawsInsideBermSegment(lane: lane, from: i, to: next))
        }
    }
}
