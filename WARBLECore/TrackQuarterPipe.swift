import Foundation
import simd

/// Quarter-pipe berm face: a curved climb into a vertical lip, optional wall
/// ride, and launch when speed carries past the top. Squish is gone; slope
/// slows the climb naturally.
public enum TrackQuarterPipePhysics {
    /// Builder Hold tops out at 1.5 for the old half-ship deck; the slider can
    /// reach `TrackEngine.bermDeckMaxHold` for two-level decks.
    public static let legacyDeckHold = 1.5

    /// Share of the curved face (before the lip) that transitions into a true
    /// vertical wall, from the berm's slope tuning (1 = stock).
    public static func verticalWallShare(slopeScale: Double, curveExponent: Double) -> Double {
        let slope = max(0, min(2, slopeScale.isFinite ? slopeScale : 1))
        let curve = max(1, min(8, curveExponent.isFinite ? curveExponent : 3))
        return min(0.45, max(0.08, 0.14 + 0.12 * slope + 0.02 * (curve - 3)))
    }

    /// Normalized height on the face: 0 at the foot, 1 at the lip, up to
    /// `1 + wallShare` while wall-riding the vertical section.
    public static func normalizedHeight(offset: Double, sideSign: Double, foot: Double, depth: Double, wallShare: Double) -> Double {
        guard depth > 1e-9 else { return 0 }
        return (sideSign * offset - foot) / depth
    }

    /// Whether a ship is on the vertical wall (between lip and launch cap).
    public static func onVerticalWall(height: Double, wallShare: Double) -> Bool {
        height > 1 + 1e-6 && height < 1 + wallShare - 1e-6
    }

    /// Pull down the face at a normalized height (includes vertical-wall hold).
    public static func facePull(lip: Double, height: Double, exponent: Double, wallShare: Double) -> Double {
        let h = max(0, height)
        if h <= 1 {
            return lip * pow(min(1, h), exponent)
        }
        let past = h - 1
        guard past < wallShare else { return 0 }
        // On the vertical wall, gravity pulls back down the wall (stick until launch).
        let stick = lip * (1 - past / max(1e-9, wallShare))
        return max(0, stick)
    }

    /// Work to reach a height on the face (for launch threshold).
    public static func climbWork(lip: Double, height: Double, depth: Double, exponent: Double, wallShare: Double) -> Double {
        let steps = 24
        var work = 0.0
        let top = max(0, min(1 + wallShare, height))
        let dh = top / Double(steps)
        var last = 0.0
        for step in 1 ... steps {
            let h = dh * Double(step)
            let pull = facePull(lip: lip, height: h, exponent: exponent, wallShare: wallShare)
            work += (pull + last) * 0.5 * dh * depth
            last = pull
        }
        return work
    }
}

/// A ship launched off a berm lip: 2D shadow-and-narrow visuals only.
public struct BermAirborne: Equatable, Sendable {
    public var side: RailSide
    public var height: Double
    public var verticalSpeed: Double
    public var faceIndex: Int
}