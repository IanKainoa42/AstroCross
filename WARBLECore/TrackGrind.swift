import Foundation

/// Sliding on a mint rail: a berm's lip or a spine's bar (Ian's dial-in
/// sheet, 2026-12-26). There is no balance to keep. A spine is a snowboard
/// box: a ship slides across it the way it came on, and only thrust along the
/// nose changes that. A berm's lip holds whoever gets all the way up.
public enum TrackGrind {
    /// "Electric speed" off the sheet: how hard each rail pushes, as a share
    /// of the ship's own full-burn top speed a second (times 1.1, the sheet's
    /// own rate), and how far past that top speed it may carry a ship.
    static let spineSpeed = 0.3, lipSpeed = 0.3
    // Ian 2026-12-26: "way too much speed given for fun things to do. It
    // could give us maybe a 5% to 10% boost."
    static let spineCeiling = 1.08, lipCeiling = 1.08
    /// What is left of the engine on a spine's bar: enough to feather the
    /// slide, not to drive straight across it.
    static let spineThrust = 0.35
    /// Riding a rail off its end (Ian 2026-12-26: "it should hurt"): the hull
    /// it costs and the share of speed kept. No stun: a stunned ship wrecks
    /// on a lighter touch, and bots rode off rail ends into wrecks.
    static let endDamage = 0.08, endKeep = 0.7

    public struct State: Equatable, Sendable {
        /// On a rail, and paid for it.
        public var active = false
        public var balanced = false
        /// The rail is a spine's.
        public var spine = false
        /// How far the hull leans, -1...1. On a berm it only ever leans in.
        public var tilt = 0.0
    }
}
