import Foundation

/// The Settings-screen defaults that are not part of a race's tuning
/// (`TrackTuningSnapshot` owns those). One place, so the sliders, the Reset
/// button and the code that reads a value before any slider has been touched
/// can't disagree. Before 2026-12-10 the engine volume did exactly that:
/// the slider said 0.15 and `SoundBank` played 0.35.
///
/// Ian 2026-12-10: pulled from his iPhone's saved Settings and Race Tuning
/// and made the default for everyone.
public enum PreferenceDefaults {
    public static let masterVolume = 0.6
    public static let engineVolume = 0.1
    public static let sfxVolume = 0.3
    public static let uiVolume = 0.75
    public static let glanceHaptics = 1.6
    public static let cameraFollowSpeed = 12.0
    /// The share of Ian's Maze visible at rest (`ianMazeCoverage3`).
    public static func mapCoverage(isPhone: Bool) -> Double { isPhone ? 0.37 : 0.5 }
}

/// One-time hand-over of the 2026-12-10 defaults to players who already have
/// the app.
///
/// A saved value beats a code default, so changing a default alone only
/// reaches fresh installs. Bumping each key (the usual trick) would also throw
/// away a setting somebody chose on purpose. This instead drops a saved value
/// only when it is one the app itself wrote while it was still the default
/// (an old default, or what Reset All stored), so the new default shows
/// through. A value somebody moved to something else stays.
public enum DefaultsMigration {
    public static let appliedKey = "warble.defaults.ianIPhone20261210"

    struct Entry {
        let key: String
        /// Every value the old app could have stored while "untouched".
        let untouched: [Double]
    }

    static func entries(isPhone: Bool) -> [Entry] {
        [
            Entry(key: "warble.bermGrab4", untouched: [0.2]),
            Entry(key: "warble.bermHold3", untouched: [0.8]),
            Entry(key: "warble.insideBermDrive2", untouched: [0.2]),
            Entry(key: "warble.insideBermSteer2", untouched: [6.5]),
            Entry(key: "warble.railHold1", untouched: [0.2]),
            Entry(key: "warble.railScrape2", untouched: [0.5]),
            Entry(key: "warble.onlineFrameRate1", untouched: [60]),
            Entry(key: "engineVolume2", untouched: [0.15, 0.35]),
            Entry(key: "sfxVolume2", untouched: [0.55]),
            Entry(key: "uiVolume", untouched: [0.9]),
            Entry(key: "glanceHaptics", untouched: [1.0]),
            Entry(key: "cameraFollowSpeed", untouched: [6.0]),
            Entry(key: "ianMazeCoverage3", untouched: [isPhone ? 0.2 : 0.5]),
        ]
    }

    /// Runs once per install. Call before anything reads these keys.
    /// Returns the keys it cleared (for tests and logs).
    @discardableResult
    public static func run(defaults: UserDefaults = .standard, isPhone: Bool) -> [String] {
        guard !defaults.bool(forKey: appliedKey) else { return [] }
        var cleared: [String] = []
        for entry in entries(isPhone: isPhone) {
            guard let saved = (defaults.object(forKey: entry.key) as? NSNumber)?.doubleValue else { continue }
            if entry.untouched.contains(where: { abs($0 - saved) < 1e-6 }) {
                defaults.removeObject(forKey: entry.key)
                cleared.append(entry.key)
            }
        }
        defaults.set(true, forKey: appliedKey)
        return cleared
    }
}
