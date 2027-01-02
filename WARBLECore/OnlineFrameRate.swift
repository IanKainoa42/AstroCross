import Foundation

/// The render frame rate an online race draws at. Nobody picks it: every board
/// says the fastest rate its own display can hold (`.display`, sent with the
/// handshake), the host agrees the lowest of them (120 unless some board can't
/// do 120, then 60), and that one rate rides
/// `TrackTuningSnapshot.onlineFrameRate` in seating and GO, so every board in
/// the race draws at the same rate (Ian, 2026-11-27: "no matter what, the
/// frames per second for everybody should be the same"; 2026-12-13: "just make
/// all online the same rules"). The physics tick stays 120 Hz whatever this
/// is: a slower display just runs more fixed steps per frame.
public enum OnlineFrameRate {
    /// Display rates a race may ask for.
    public static let choices = [30, 60, 120]
    /// What an unreadable value falls back to, and what a board draws at
    /// before a race says otherwise.
    public static let defaultValue = 60
    /// What Race Tuning starts a host on (Ian, 2026-12-10, from his iPhone).
    public static let defaultPick = 120
    /// Highest rate Low Power Mode allows. Only a 120 pick is ever lowered.
    public static let lowPowerCeiling = 60

    /// Nearest allowed rate; anything unreadable is the default.
    public static func clamped(_ value: Int) -> Int {
        guard value > 0 else { return defaultValue }
        return choices.min { abs($0 - value) < abs($1 - value) } ?? defaultValue
    }

    /// The fastest rate a board may hold: the largest allowed rate that its
    /// display (`UIScreen.maximumFramesPerSecond`) can show, and 60 at most in
    /// Low Power Mode. An unreadable display (0) counts as 60.
    public static func deviceCeiling(maximumFramesPerSecond: Int, lowPowerMode: Bool) -> Int {
        let ceiling = floorChoice(maximumFramesPerSecond > 0 ? maximumFramesPerSecond : defaultValue)
        return lowPowerMode ? min(ceiling, lowPowerCeiling) : ceiling
    }

    /// The match rate: the highest rate every board can hold, never above
    /// `defaultPick`. No boards heard yet means `defaultPick`.
    public static func agreed(ceilings: [Int]) -> Int {
        ceilings.map(floorChoice).min().map { min($0, defaultPick) } ?? defaultPick
    }

    /// Largest allowed rate not above `value` (the lowest allowed rate for
    /// anything smaller or unreadable). 90 is 60, not 120.
    public static func floorChoice(_ value: Int) -> Int {
        choices.last { $0 <= value } ?? choices[0]
    }

    /// What this board draws at. Low Power Mode may only pull a 120 pick
    /// down to 60; 30 and 60 stand as chosen.
    public static func effective(chosen: Int, lowPowerMode: Bool) -> Int {
        let rate = clamped(chosen)
        return lowPowerMode ? min(rate, lowPowerCeiling) : rate
    }

    /// The rate this board asks its display link for in an online race.
    /// A display can only draw at a whole divisor of its refresh rate, so a
    /// 100 Hz iPad asked for 60 draws every other refresh: 50 (build 245 link
    /// log, "AGREED 60 · THIS DEVICE MAX 100", 250 frames per 5 s). When the
    /// agreed rate does not divide the display's maximum, the board draws at
    /// the display's own maximum instead, which is never below the agreed
    /// rate. Drawing only: the fixed-step simulation and the agreed rate on
    /// the wire are unchanged.
    public static func renderRate(agreed: Int, displayMaximum: Int) -> Int {
        let rate = clamped(agreed)
        guard displayMaximum > 0, displayMaximum % rate != 0, displayMaximum > rate else { return rate }
        return displayMaximum
    }

    /// Whether a measured rate is short of what this board should draw.
    /// Judged against the rate the display was asked for, so a board drawing
    /// its display's maximum is not called slow against a lower agreed rate.
    public static func isBelowRate(measured: Double, asked: Int) -> Bool {
        measured < Double(asked) * 0.8
    }

    /// Fixed 120 Hz steps one display frame covers at `rate`.
    public static func stepsPerFrame(at rate: Int, stepsPerSecond: Int = 120) -> Int {
        let rate = clamped(rate)
        return max(1, (stepsPerSecond + rate - 1) / rate)
    }

    /// Most predicted steps a guest runs in one frame: twice a frame's
    /// worth so one late frame catches up, never fewer than the 6 the 60
    /// and 120 Hz paths have always used. 30 Hz is 4 steps a frame, cap 8.
    public static func maximumGuestSteps(at rate: Int) -> Int {
        max(6, 2 * stepsPerFrame(at: rate))
    }

    /// Replay steps a guest may spend in one frame. Fewer frames a second
    /// get proportionally more each, so a correction drains in the same
    /// wall time at 30 Hz as at 60.
    public static func replayBudget(at rate: Int, base: Int) -> Int {
        base * max(1, lowPowerCeiling / clamped(rate))
    }

    /// Replay steps one frame may spend for the first `launchWindow`
    /// seconds after the green light. A guest's first frames after GO are
    /// the slow ones (the grid, the scene and the first snapshots all
    /// land together), and a snapshot that arrives after a long frame has
    /// that many more pads to fly again: 26 steps in one frame on build
    /// 134, on top of the hitch that caused them. The rest carries over
    /// (`ShipPredictor.continueReplay`) and drains in the next frames.
    public static let launchReplayCap = 10
    public static let launchWindow: TimeInterval = 1.5

    /// `replayBudget(at:base:)`, held to `launchReplayCap` while
    /// `secondsSinceGo` (nil before the green) is inside `launchWindow`.
    public static func replayBudget(at rate: Int, base: Int, secondsSinceGo: TimeInterval?) -> Int {
        let budget = replayBudget(at: rate, base: base)
        guard let secondsSinceGo, secondsSinceGo < launchWindow else { return budget }
        return min(budget, launchReplayCap)
    }
}
