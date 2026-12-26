import Foundation
import simd

/// A grind: riding the green, a berm's lip or the flat top of a spine. The
/// hull sits balanced on it for as long as the pilot leaves it alone; steering
/// tips it, letting go rights it, and a held steer rolls it off (Ian
/// 2026-12-26: "I don't know what happened to ... the grinding". The pipe used
/// to roll every hull off within 0.15 s whatever the pilot steered, so the
/// boost lasted 3 ticks).
public enum TrackGrind {
    /// Speed a second a balanced grind adds, up to the berms' own cap.
    public static let grindBoostAccel = 4.0
    /// How far a held steer tips the hull in the end, and how fast it gets
    /// there or rights itself (1/s).
    public static let steerTilt = 0.9
    public static let tiltRate = 5.5
    public static let rollOffTilt = 0.82
    public static let balancedBand = 0.4

    public struct State: Equatable, Sendable {
        public var active = false
        public var balanced = false
        public var tilt = 0.0
    }

    /// One tick; true while the grind pays. `steer` is -1...1.
    public static func step(
        state: inout State,
        onRail: Bool,
        steer: Double,
        stepDuration: Double
    ) -> Bool {
        let target = onRail ? max(-1, min(1, steer)) * steerTilt : 0
        state.tilt += (target - state.tilt) * (1 - exp(-tiltRate * stepDuration))
        state.active = onRail && abs(state.tilt) < rollOffTilt
        state.balanced = state.active && abs(state.tilt) <= balancedBand
        return state.balanced
    }
}
