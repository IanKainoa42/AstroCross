import Foundation
import simd

/// How hot a berm's face reads, for the race and the builder (display only;
/// nothing here touches the sim). Ian, 2026-12-15: "i want to be able to see
/// the intensity of the slope. and the differences between each berm".
public enum BermHeat {
    /// The steepest slope scale the builder offers.
    public static let steepestScale = 2.5

    /// 0...1: the berm's slope (its scale times the race tuning's bowl
    /// slope) over the steepest the builder allows at the stock bowl slope.
    /// A stock berm reads 0.4.
    public static func level(slopeScale: Double, bowlSlope: Double = TrackConfiguration().bermBowlSlope) -> Double {
        let stock = TrackConfiguration().bermBowlSlope
        guard slopeScale.isFinite, bowlSlope.isFinite, stock > 0 else { return 0 }
        return min(1, max(0, slopeScale * bowlSlope / (steepestScale * stock)))
    }

    /// The heat at sample index on side, 0 with no bowl there.
    public static func level(_ side: RailSide, at index: Int, track: TrackGeometry, configuration: TrackConfiguration) -> Double {
        guard track.berm(side, at: index) > 0 else { return 0 }
        return level(slopeScale: track.bermSlopeScale(side, at: index), bowlSlope: configuration.bermBowlSlope) * min(1, track.berm(side, at: index))
    }

    /// Cool (flat) violet, through yellow, to red (steepest). RGB 0...1.
    public static let cool = SIMD3<Double>(0.55, 0.38, 1.0)
    public static let warm = SIMD3<Double>(1.0, 0.82, 0.22)
    public static let hot = SIMD3<Double>(1.0, 0.2, 0.14)

    public static func rgb(_ heat: Double) -> SIMD3<Double> {
        let h = min(1, max(0, heat.isFinite ? heat : 0))
        return h < 0.5 ? cool + (warm - cool) * (h / 0.5) : warm + (hot - warm) * ((h - 0.5) / 0.5)
    }

    /// The builder's tag for a painted berm: slope, width (as Race Tuning
    /// shows it, half the share) and squish, in percent.
    public static func label(_ stretch: TrackBlueprint.BermStretch, defaultWidth: Double = TrackTuningSnapshot.defaults.bermBowlWidth, configuration: TrackConfiguration? = nil) -> String {
        let slope = Int((stretch.feltSlope * 100).rounded())
        let width = Int(((stretch.bowl ?? defaultWidth) * 50).rounded())
        let soft = configuration.map { stretch.feltSlope > 0 && $0.bermBowlSlope > 0 ? $0.bermSquish : stretch.feltSquish } ?? stretch.feltSquish
        let squish = Int((soft * 100).rounded())
        return "Slope \(slope)% · W \(width)% · Squish \(squish)%"
    }
}

