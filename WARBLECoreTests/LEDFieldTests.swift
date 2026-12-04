import Foundation
import Testing
@testable import WARBLECore

@Suite("LED field")
struct LEDFieldTests {
    /// The walk the scene used to make: every sample of every kind.
    struct Naive {
        var levels: [[Float]]
        let count: Int

        init(kinds: Int, count: Int) {
            self.count = count
            levels = Array(repeating: Array(repeating: 0, count: count), count: kinds)
        }

        mutating func raise(_ kind: Int, _ sample: Int, to level: Float) -> Bool {
            let next = max(levels[kind][sample], level)
            levels[kind][sample] = next
            return next > 0.04
        }

        mutating func fade(by amount: Float) -> [Bool] {
            var lit = Array(repeating: false, count: levels.count)
            for k in levels.indices {
                for i in 0 ..< count where levels[k][i] > 0 {
                    levels[k][i] = max(0, levels[k][i] - amount)
                    if levels[k][i] > 0.04 { lit[k] = true }
                }
            }
            return lit
        }

        func drawn(_ kind: Int) -> [Int] {
            (0 ..< count).filter { max(levels[kind][$0], levels[kind][($0 + 1) % count]) > 0.04 }
        }
    }

    struct Noise {
        var state: UInt64
        mutating func next() -> UInt64 {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return state >> 33
        }
    }

    @Test func itDrawsExactlyWhatTheFullWalkDrew() {
        let kinds = 4, count = 997
        var field = LEDField(kinds: kinds, count: count)
        var naive = Naive(kinds: kinds, count: count)
        var noise = Noise(state: 7)
        for frame in 0 ..< 600 {
            let fieldLit = field.fade(by: 1.7 / 60)
            let naiveLit = naive.fade(by: 1.7 / 60)
            #expect(fieldLit == naiveLit, "frame \(frame)")
            var lit = fieldLit
            // Three ships worth of lighting a frame, wrapping the lap's seam.
            for ship in 0 ..< 3 {
                let kind = Int(noise.next() % UInt64(kinds))
                let at = (frame * 3 + ship * 331 + Int(noise.next() % 4)) % count
                let level = Float(noise.next() % 100) / 100
                for (d, w) in [(0, Float(1)), (-1, Float(0.6))] {
                    let i = (at + d + count) % count
                    let a = field.raise(kind, i, to: level * w)
                    let b = naive.raise(kind, i, to: level * w)
                    #expect(a == b)
                    if a { lit[kind] = true }
                }
            }
            for kind in 0 ..< kinds {
                let drawn = field.drawnSegments(kind)
                #expect(drawn == naive.drawn(kind), "frame \(frame) kind \(kind)")
                for segment in drawn {
                    #expect(field.segmentLevel(kind, segment) == max(naive.levels[kind][segment], naive.levels[kind][(segment + 1) % count]))
                }
            }
        }
    }

    @Test func aTrailTakesNoMoreWorkOnALongerLap() {
        // A ship lights two cells a frame and the trail fades in about
        // 0.6 s: what is alight depends on the trail, never on the lap.
        for count in [800, 12_000] {
            var field = LEDField(kinds: 4, count: count)
            for frame in 0 ..< 1200 {
                _ = field.fade(by: 1.7 / 60)
                field.raise(0, (frame * 2) % count, to: 1)
                field.raise(0, (frame * 2 + count - 1) % count, to: 0.6)
            }
            #expect(field.alightCount < 140, "lap of \(count): \(field.alightCount) cells alight")
            #expect(field.drawnSegments(0).count < 140)
        }
    }

    @Test func everythingFadesOutAndLeavesNothingToVisit() {
        var field = LEDField(kinds: 4, count: 500)
        for i in stride(from: 0, to: 500, by: 7) { field.raise(i % 4, i, to: 0.9) }
        for _ in 0 ..< 120 { _ = field.fade(by: 0.05) }
        #expect(field.alightCount == 0)
        #expect((0 ..< 4).allSatisfy { field.drawnSegments($0).isEmpty })
    }

    @Test func visitingTheTrailBeatsWalkingTheLap() {
        // On the lap of the longest online track, with the trail of one ship
        // alight, a frame's fade and cell list against the full walk.
        let count = TrackCatalog.onlineTracks.map(\.samples.count).max() ?? 0
        var field = LEDField(kinds: 4, count: count)
        var naive = Naive(kinds: 4, count: count)
        for i in 0 ..< 40 {
            field.raise(0, 100 + i, to: 0.9)
            _ = naive.raise(0, 100 + i, to: 0.9)
        }
        let frames = 300
        func time(_ body: () -> Void) -> Double {
            let began = DispatchTime.now().uptimeNanoseconds
            for _ in 0 ..< frames { body() }
            return Double(DispatchTime.now().uptimeNanoseconds - began) / 1e6 / Double(frames)
        }
        let walked = time {
            _ = naive.fade(by: 0.0001)
            for k in 0 ..< 4 { _ = naive.drawn(k) }
        }
        let visited = time {
            _ = field.fade(by: 0.0001)
            for k in 0 ..< 4 { _ = field.drawnSegments(k) }
        }
        print("LED frame on \(count) samples: walk \(String(format: "%.3f", walked)) ms, visit \(String(format: "%.3f", visited)) ms")
        #expect(visited * 5 < walked, "visiting \(visited) ms vs walking \(walked) ms")
    }
}
