import Foundation
import simd
import Testing
@testable import WARBLECore

@Suite struct ToothBiteTests {
    static let toothed = ["warpular", "shaveice", "sharkbait"]

    /// Teeth on one rail leave the berm across the road as deep as it would
    /// be with that rail smooth.
    @Test func teethDoNotNotchTheBermAcross() {
        var on = TrackTuningSnapshot.defaults.configuration, off = on
        on.toothBite = 1.5
        off.toothBite = 0
        var deeper = 0
        for track in TrackCatalog.all {
            for i in track.samples.indices {
                for side in RailSide.allCases {
                    let bite = side == .left ? track.toothRight[i] : track.toothLeft[i]
                    let a = TrackEngine.bowlProfile(side: side, index: i, track: track, configuration: on)
                    let b = TrackEngine.bowlProfile(side: side, index: i, track: track, configuration: off)
                    guard let a, let b else { #expect((a == nil) == (b == nil)); continue }
                    if bite == 0 { #expect(a.depth == b.depth) } else {
                        #expect(a.depth >= b.depth - 1e-12)
                        if a.depth > b.depth + 1e-9 { deeper += 1 }
                    }
                }
            }
        }
        #expect(deeper > 0)
    }

    /// Genesis piece 19 has crystals and a berm on the same rail. The berm
    /// takes the crystals away, so a jump may leave and land there; where the
    /// teeth really stand it still may not.
    @Test func teethABermTookAwayDoNotCount() {
        let genesis = TrackCatalog.track(id: "genesis"), span = genesis.pieceSpans[19]
        let on = genesis.samples.indices.filter { span.contains(genesis.samples[$0].arcLength) }
        #expect(!on.isEmpty && on.allSatisfy { genesis.toothLeft[$0] == 0 })
        #expect(on.allSatisfy { !TrackEngine.toothed(.left, at: $0, track: genesis) })
        let shark = TrackCatalog.track(id: "sharkbait")
        let teeth = shark.samples.indices.filter { shark.toothLeft[$0] != 0 }
        #expect(!teeth.isEmpty && teeth.allSatisfy { TrackEngine.toothed(.left, at: $0, track: shark) })
    }

    /// A pilot sliding down a toothed rail at race pace meets teeth as
    /// square hits and pays hull for them; a bot on the same line does not.
    @Test func aToothWrecksAPilotNotABot() {
        let c = TrackTuningSnapshot.defaults.configuration
        #expect(c.toothBite > 0)
        let track = TrackCatalog.track(id: "sharkbait")
        func square(teeth: Bool) -> Double {
            var hits = 0.0
            for start in track.samples.indices where track.toothLeft[start] > 0.5 * c.shipRadius {
                let from = (start - 12 + track.samples.count) % track.samples.count
                let sample = track.samples[from]
                var car = CarState(position: sample.point + sample.normal * (track.leftWidth[from] - c.shipRadius * 1.05),
                                   heading: atan2(sample.tangent.y, sample.tangent.x), sampleIndex: from)
                car.velocity = sample.tangent * TrackEngine.raceTop(c) * 0.9
                for _ in 0 ..< 40 {
                    car.position += car.velocity * c.stepDuration
                    let settled = TrackEngine.settle(car, index: 0, track: track, configuration: c,
                                                     deformation: RailDeformation(sampleCount: track.samples.count), rutMap: TrackRutMap(sampleCount: track.samples.count),
                                                     phase: .racing, lapsToWin: 3, elapsed: 10, teeth: teeth)
                    car = settled.car
                    for case let .railStrike(_, _, _, angle, _) in settled.events where angle == 1 { hits += 1 }
                }
                hits += car.damage
            }
            return hits
        }
        let pilot = square(teeth: true), bot = square(teeth: false)
        print("teeth: pilot \(pilot), bot \(bot)")
        #expect(pilot > bot)
        #expect(pilot > 0)
    }
}
