import Foundation

public struct PlayerInput: Codable, Equatable, Sendable {
    public var tick: UInt64
    public var torque: Double
    public var thrust: Bool
    /// Unused by the race. Kept so the pads and keys share one input type.
    public var fire: Bool
    /// The retro burn: pushes out of the tail while held.
    public var tractor: Bool
    /// Angled thrusters: push 45 degrees to the left or right of the nose,
    /// so the ship slides sideways without turning.
    public var veerLeft: Bool
    public var veerRight: Bool

    public init(
        tick: UInt64,
        torque: Double,
        thrust: Bool,
        fire: Bool = false,
        tractor: Bool = false,
        veerLeft: Bool = false,
        veerRight: Bool = false
    ) {
        self.tick = tick
        self.torque = max(-1, min(1, torque))
        self.thrust = thrust
        self.fire = fire
        self.tractor = tractor
        self.veerLeft = veerLeft
        self.veerRight = veerRight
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
        tractorPressed: Bool = false,
        veerLeftPressed: Bool = false,
        veerRightPressed: Bool = false
    ) -> PlayerInput {
        let torque = (leftPressed ? torque(for: .left) : 0)
            + (rightPressed ? torque(for: .right) : 0)
        return PlayerInput(
            tick: tick,
            torque: torque,
            thrust: thrustPressed,
            fire: firePressed,
            tractor: tractorPressed,
            veerLeft: veerLeftPressed,
            veerRight: veerRightPressed
        )
    }
}

/// Turns a finger's position on the steering strip into a torque command.
///
/// The pad has no modes: a press and a drag are the same gesture. Touching
/// down places a *virtual centre* out past the finger, on the far side of
/// whichever half was touched, far enough that the first sample already reads
/// `initialTorque` -- half a turn, with `sharpenTravel` points of pad left
/// between the thumb and the stop to lean into a sharper one. Sliding back
/// toward that virtual centre eases the torque down continuously, through
/// zero, and on into the opposite turn.
public struct SteeringCurve: Sendable, Equatable {
    /// Torque a fresh press lands on, before the finger has moved at all.
    public let initialTorque: Double
    /// Travel left between a fresh press and full deflection.
    public let sharpenTravel: Double
    /// Shapes the ramp. 1 is linear; above 1 stretches the slow-turn end.
    public let gamma: Double

    public init(sharpenTravel: Double = 44, initialTorque: Double = 0.5, gamma: Double = 2) {
        self.sharpenTravel = sharpenTravel
        self.initialTorque = min(0.99, max(0.01, initialTorque))
        self.gamma = gamma
    }

    public static let standard = SteeringCurve()

    /// Points of travel between neutral and full deflection.
    public var span: Double { sharpenTravel / (1 - pow(initialTorque, 1 / gamma)) }

    /// How far past the finger the virtual centre sits at touch-down.
    public var anchorOffset: Double { span - sharpenTravel }

    /// Where neutral sits for a touch that began at `anchorX` on a pad that is
    /// `width` points across.
    public func virtualCenter(anchorX: Double, width: Double) -> Double {
        // Positive torque is a left turn, and the left half of the pad turns
        // left, so neutral goes to the right of a left-half touch. Never nearer
        // the edge than one span, or a thumb that landed in the last few points
        // could not reach full deflection at all.
        if anchorX < width / 2 {
            return max(anchorX + anchorOffset, span)
        }
        return min(anchorX - anchorOffset, width - span)
    }

    /// Torque for a finger at `x`, given the neutral point fixed at touch-down.
    public func torque(x: Double, virtualCenter: Double) -> Double {
        let u = min(1, max(-1, (virtualCenter - x) / span))
        let magnitude = pow(abs(u), gamma)
        return u < 0 ? -magnitude : magnitude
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
