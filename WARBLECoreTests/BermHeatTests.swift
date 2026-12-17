import Testing
import simd
@testable import WARBLECore

/// Stage C: berm heat colours and builder tags (display only).
@Suite("Berm heat") struct BermHeatTests {
    @Test("Heat rises with slope from violet through yellow to red, and a stock berm sits in the middle")
    func heatRamp() {
        #expect(BermHeat.level(slopeScale: 0) == 0)
        #expect(abs(BermHeat.level(slopeScale: 1) - 0.4) < 1e-12)
        #expect(BermHeat.level(slopeScale: 2.5) == 1)
        #expect(BermHeat.level(slopeScale: 9) == 1)
        #expect(BermHeat.rgb(0) == BermHeat.cool)
        #expect(BermHeat.rgb(0.5) == BermHeat.warm)
        #expect(simd_length(BermHeat.rgb(1) - BermHeat.hot) < 1e-12)
        // Redder (less blue) as it heats.
        var last = 2.0
        for h in stride(from: 0.0, through: 1, by: 0.1) {
            #expect(BermHeat.rgb(h).z <= last + 1e-12)
            last = BermHeat.rgb(h).z
        }
    }

    @Test("Each berm's heat on the track follows its own slope")
    func trackHeat() {
        let steep = TrackBlueprint.BermStretch(side: .right, from: RailFeelTests.straightBerm.from, to: RailFeelTests.straightBerm.to, slope: 2)
        let flat = TrackBlueprint.BermStretch(side: .right, from: RailFeelTests.straightBerm.from, to: RailFeelTests.straightBerm.to, slope: 0.5)
        let c = TrackTuningSnapshot.defaults.configuration
        func heat(_ b: TrackBlueprint.BermStretch) -> Double {
            let track = RailFeelTests.lab([b])
            let span = track.pieceSpans[RailFeelTests.straight]
            let index = track.sampleIndex(atArcLength: (span.lowerBound + span.upperBound) / 2)
            return BermHeat.level(.right, at: index, track: track, configuration: c)
        }
        #expect(abs(heat(steep) - 0.8) < 0.02)
        #expect(abs(heat(flat) - 0.2) < 0.02)
        #expect(heat(steep) > heat(flat))
    }

    @Test("The builder tags a berm with its slope, width (as Race Tuning shows it) and squish")
    func labels() {
        let b = TrackBlueprint.BermStretch(side: .left, from: RailFeelTests.straightBerm.from, to: RailFeelTests.straightBerm.to, squish: 0.35, slope: 1.2, bowl: 1.4)
        #expect(BermHeat.label(b) == "Slope 120% · W 70% · Squish 35%")
        let glide = TrackTuningSnapshot(glideMode: .float).configuration
        #expect(BermHeat.label(b, configuration: glide).hasSuffix("Squish 8%"))
        var flat = b
        flat.slope = 0
        #expect(BermHeat.label(flat, configuration: glide).hasSuffix("Squish 35%"))
        let stock = TrackBlueprint.BermStretch(side: .left, from: RailFeelTests.straightBerm.from, to: RailFeelTests.straightBerm.to)
        #expect(BermHeat.label(stock) == "Slope 100% · W 50% · Squish 0%")
    }
}

