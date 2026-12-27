import Foundation

/// The colour grade that says "this is slow motion": a wash of one hue over
/// the race view whose strength follows how slow the pilot's own clock is.
///
/// Visual only and local to each device. It reads `LocalClock.scale` (the
/// pilot's own road, eased), never the shared clock, never touches the sim,
/// the wire or a snapshot, and every pilot picks their own look in Race Tuning.
public struct SlowMoLook: Equatable, Sendable {
    /// Wash colours. `ice` is a cold desaturated blue, `mono` drains colour.
    public enum Hue: Int, CaseIterable, Sendable {
        case ice, violet, amber, mono

        public var title: String {
            switch self {
            case .ice: "Ice"
            case .violet: "Violet"
            case .amber: "Amber"
            case .mono: "Mono"
            }
        }

        /// 0...1 sRGB.
        public var rgb: (red: Double, green: Double, blue: Double) {
            switch self {
            case .ice: (0.40, 0.60, 0.95)
            case .violet: (0.52, 0.30, 0.90)
            case .amber: (0.95, 0.62, 0.22)
            case .mono: (0.50, 0.52, 0.58)
            }
        }
    }

    /// What one frame of the look draws.
    public struct Grade: Equatable, Sendable {
        /// Opacity of the full-screen wash.
        public var tintAlpha: Double
        /// Opacity added to the edge vignette on top of its own.
        public var vignetteAlpha: Double

        public init(tintAlpha: Double, vignetteAlpha: Double) {
            self.tintAlpha = tintAlpha
            self.vignetteAlpha = vignetteAlpha
        }
    }

    public static let intensityRange: ClosedRange<Double> = 0 ... 2
    public static let defaultIntensity = 1.0
    public static let defaultHue = Hue.ice
    public static let intensityKey = "warble.slowLookIntensity1"
    public static let hueKey = "warble.slowLookHue1"

    /// Wash opacity at the deepest slow motion at intensity 1.
    static let fullTint = 0.42
    static let fullVignette = 0.28
    /// How quickly the grade follows its target, per second. The clock it
    /// reads is already eased; this only softens a slider moved mid-race and
    /// a clock that changes direction.
    public static let easeRate = 7.0

    public var intensity: Double
    public var hue: Hue

    public init(intensity: Double = SlowMoLook.defaultIntensity, hue: Hue = SlowMoLook.defaultHue) {
        self.intensity = Self.clamped(intensity)
        self.hue = hue
    }

    public static func clamped(_ value: Double) -> Double {
        guard value.isFinite else { return defaultIntensity }
        return min(max(value, intensityRange.lowerBound), intensityRange.upperBound)
    }

    /// 0 at full speed, 1 at the corner clock (half speed, the slowest the
    /// clock ever goes). Unlike the effects' depth, which is full from 70%,
    /// this keeps climbing the whole way so a gentle bend and a hairpin differ.
    public static func depth(timeScale: Double) -> Double {
        guard timeScale.isFinite else { return 0 }
        let span = TrackEngine.fullClock - TrackEngine.cornerClock
        return min(1, max(0, (TrackEngine.fullClock - timeScale) / span))
    }

    /// Depth to opacity. The curve starts gently (a shallow slow-mo is a hint)
    /// and steepens, so deep slow motion is unmistakable.
    public func grade(depth: Double) -> Grade {
        let d = depth.isFinite ? min(1, max(0, depth)) : 0
        guard intensity > 0, d > 0 else { return Grade(tintAlpha: 0, vignetteAlpha: 0) }
        let curve = d * d * (3 - 2 * d) * 0.35 + d * d * 0.65
        return Grade(
            tintAlpha: min(0.75, Self.fullTint * intensity * curve),
            vignetteAlpha: min(0.5, Self.fullVignette * intensity * curve)
        )
    }

    /// One frame of `dt` seconds of the follow from `current` toward `target`.
    public static func eased(current: Double, toward target: Double, dt: Double) -> Double {
        guard current.isFinite, target.isFinite, dt.isFinite, dt > 0 else { return target.isFinite ? target : 0 }
        return current + (target - current) * (1 - exp(-dt * easeRate))
    }

    /// The saved look; a missing or unknown value is the default.
    public static func load(from defaults: UserDefaults = .standard) -> SlowMoLook {
        let intensity = defaults.object(forKey: intensityKey) as? Double ?? defaultIntensity
        let hue = (defaults.object(forKey: hueKey) as? Int).flatMap(Hue.init(rawValue:)) ?? defaultHue
        return SlowMoLook(intensity: intensity, hue: hue)
    }
}
