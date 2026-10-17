import Foundation

public struct PlayerInput: Codable, Equatable, Sendable {
    public var tick: UInt64
    public var torque: Double
    public var thrust: Bool
    /// The bump bolt: a slug thrown off the nose. Fires on the press, not
    /// the hold.
    public var fire: Bool
    /// The retro burn: pushes out of the tail while held. Only the autopilot
    /// flies it; no pad or key does.
    public var tractor: Bool
    /// The gravity rope: a thin line cast dead ahead. Fires on the press.
    public var rope: Bool
    /// A guest's own launch: seconds from the green reaching its screen to
    /// its first press, timed on its own clock. The host's clock would add a
    /// whole round trip -- the green out, the press back. Nil for a pad
    /// whose pilot has not launched, and for the host's own pads.
    public var launchReaction: Double?

    public init(
        tick: UInt64,
        torque: Double,
        thrust: Bool,
        fire: Bool = false,
        tractor: Bool = false,
        rope: Bool = false,
        launchReaction: Double? = nil
    ) {
        self.tick = tick
        self.torque = max(-1, min(1, torque))
        self.thrust = thrust
        self.fire = fire
        self.tractor = tractor
        self.rope = rope
        self.launchReaction = launchReaction
    }

    public static func idle(tick: UInt64) -> PlayerInput {
        PlayerInput(tick: tick, torque: 0, thrust: false)
    }
}

public enum FlightControlDirection: Sendable {
    case left
    case right
}

public enum FlightControlMapping {
    public static func torque(for direction: FlightControlDirection) -> Double {
        switch direction {
        case .left: 1
        case .right: -1
        }
    }

    public static func input(
        tick: UInt64,
        leftPressed: Bool,
        rightPressed: Bool,
        thrustPressed: Bool,
        firePressed: Bool = false,
        brakePressed: Bool = false,
        ropePressed: Bool = false
    ) -> PlayerInput {
        let torque = (leftPressed ? torque(for: .left) : 0)
            + (rightPressed ? torque(for: .right) : 0)
        return PlayerInput(
            tick: tick,
            torque: torque,
            thrust: thrustPressed,
            fire: firePressed,
            tractor: brakePressed,
            rope: ropePressed
        )
    }
}

/// The steering strip is two buttons: the half the thumb is over is a full
/// turn that way. Sliding across the seam flips it; there is no half turn.
public enum SteeringSplit {
    public static func torque(x: Double, width: Double) -> Double {
        FlightControlMapping.torque(for: x < width / 2 ? .left : .right)
    }
}

public struct ControlPressTracker<ID: Hashable & Sendable>: Sendable {
    private var activeIDs: Set<ID> = []

    public init() {}

    public var isPressed: Bool { !activeIDs.isEmpty }

    public mutating func began(_ id: ID) { activeIDs.insert(id) }
    public mutating func ended(_ id: ID) { activeIDs.remove(id) }
    public mutating func cancelled(_ id: ID) { activeIDs.remove(id) }
    public mutating func cancelAll() { activeIDs.removeAll() }
}
