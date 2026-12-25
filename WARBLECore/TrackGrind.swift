import Foundation
import simd

/// Rounded coping / spine grind: unstable balance on a pipe; boost only while centered.
public enum TrackGrind {
    public static let grindBoostAccel = 14.0
    public static let pipeTorque = 9.0
    public static let counterTorque = 5.5
    public static let tiltDecay = 5.5
    public static let rollOffTilt = 0.82
    public static let balancedBand = 0.22

    public struct State: Equatable, Sendable {
        public var active = false
        public var balanced = false
        public var tilt = 0.0
    }

    /// Integrate grind balance for one tick. `steer` is -1...1 pilot torque input.
    public static func step(
        state: inout State,
        onRail: Bool,
        steer: Double,
        stepDuration: Double
    ) -> Bool {
        guard onRail else {
            state.active = false
            state.balanced = false
            state.tilt *= max(0, 1 - tiltDecay * stepDuration)
            return false
        }
        state.active = true
        // The pipe always tries to roll the hull; steering with the roll
        // speeds the tip, counter-steer fights it (steer -1...1).
        state.tilt += (pipeTorque - steer * counterTorque) * stepDuration
        let decay = exp(-tiltDecay * stepDuration)
        state.tilt *= decay
        if abs(state.tilt) >= rollOffTilt {
            state.active = false
            state.balanced = false
            return false
        }
        state.balanced = abs(state.tilt) <= balancedBand
        return state.balanced
    }
}