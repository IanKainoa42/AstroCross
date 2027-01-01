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
    /// Sequential gear, 1 through `Gearbox.high`. 0 is direct drive: the
    /// ship with the shifter mode off, and the same thrust and cruise as
    /// `Gearbox.direct`.
    public var gear: Int

    public init(
        tick: UInt64,
        torque: Double,
        thrust: Bool,
        fire: Bool = false,
        tractor: Bool = false,
        rope: Bool = false,
        launchReaction: Double? = nil,
        gear: Int = 0
    ) {
        self.tick = tick
        self.torque = max(-1, min(1, torque))
        self.thrust = thrust
        self.fire = fire
        self.tractor = tractor
        self.rope = rope
        self.launchReaction = launchReaction
        self.gear = min(Gearbox.high, max(0, gear))
    }

    public static func idle(tick: UInt64) -> PlayerInput {
        PlayerInput(tick: tick, torque: 0, thrust: false)
    }

    /// Int16 steps over [-1, 1]. Fine enough that a pad cannot tell, and
    /// both boards fly the same snapped torque so prediction stays honest.
    public static let torqueSteps = 32_767

    public var packedTorque: Int16 {
        Int16((torque * Double(Self.torqueSteps)).rounded().clamped(to: Double(-Self.torqueSteps) ... Double(Self.torqueSteps)))
    }

    /// thrust, fire, tractor, rope in the low nibble; gear in bits 4...6.
    public var packedButtons: UInt8 {
        var bits: UInt8 = 0
        if thrust { bits |= 1 }
        if fire { bits |= 1 << 1 }
        if tractor { bits |= 1 << 2 }
        if rope { bits |= 1 << 3 }
        bits |= UInt8(gear & 0x7) << 4
        return bits
    }

    public func quantized() -> PlayerInput {
        PlayerInput(
            tick: tick,
            torque: Double(packedTorque) / Double(Self.torqueSteps),
            thrust: thrust,
            fire: fire,
            tractor: tractor,
            rope: rope,
            launchReaction: launchReaction,
            gear: gear
        )
    }

    public static func unpacked(tick: UInt64, packedTorque: Int16, packedButtons: UInt8, launchReaction: Double? = nil) -> PlayerInput {
        PlayerInput(
            tick: tick,
            torque: Double(packedTorque) / Double(torqueSteps),
            thrust: packedButtons & 1 != 0,
            fire: packedButtons & (1 << 1) != 0,
            tractor: packedButtons & (1 << 2) != 0,
            rope: packedButtons & (1 << 3) != 0,
            launchReaction: launchReaction,
            gear: Int((packedButtons >> 4) & 0x7)
        )
    }

    public func hasSamePackedPad(as other: PlayerInput) -> Bool {
        packedTorque == other.packedTorque && packedButtons == other.packedButtons
    }
}

private extension Comparable {
    func clamped(to range: ClosedRange<Self>) -> Self {
        min(max(self, range.lowerBound), range.upperBound)
    }
}

/// A sequential box, like a dirt bike's. Low gear punches hard out of corners,
/// caps speed lower, and adds engine-braking drag when downshifting into it.
/// High gear builds slower and pulls past stock speed on long straights.
/// Gear 0 is direct drive: stock ship with no gear limits, engine braking, or
/// over-rev blowout.
public enum Gearbox {
    public static let low = 1
    public static let high = 4
    /// Where a fresh shifter starts.
    public static let direct = 3
    /// Normalized RPM where the rev limiter / redline begins in gears 1...3.
    public static let redline = 0.94
    /// Whether holding the redline overheats and stalls the engine. Off
    /// (Ian 2026-12-30: "let him pin it ... We don't need to teach him
    /// stalling. We could add that later"): a gear held at its limit just
    /// holds its top speed.
    public static let stalls = false
    /// Seconds pinned at full redline before the engine blows/stalls.
    public static let overrevSeconds = 1.8
    /// Seconds per second engine heat cools once below redline or off gas.
    public static let coolRate = 0.65
    /// Stall minimum duration (seconds) after blowing the engine before shifting
    /// down to 1st gear relights it.
    public static let minStallSeconds = 0.65
    /// Initial hull wear taken the instant the engine blows from over-revving.
    public static let blownDamage = 0.05
    /// Base hull wear per second while stalled, plus ramp per second stalled
    /// (staying stalled hurts faster the longer you wait to shift down to 1st).
    public static let stallDamageBase = 0.04
    public static let stallDamageRamp = 0.04

    /// The gear a shift lands in. An unshifted ship (0) drives like
    /// `direct`, so its first shift counts from there.
    public static func shifted(_ gear: Int, by delta: Int) -> Int {
        min(high, max(low, (gear == 0 ? direct : gear) + delta))
    }

    /// Thrust scale, top-speed share (`cruise`), engine-braking drag rate
    /// (1/s when travelling faster than this gear's speed ceiling), and how
    /// hard the hull bites when it turns its travel onto the nose (b230).
    /// Direct drive (0) keeps stock (1, 1, 0, 1).
    /// Each gear is a tool (Ian 2026-12-30: "a more noticeable difference in
    /// the takeoffs ... each gear should be a utility"): first launches at more
    /// than twice the thrust and bites hardest but tops out at half speed;
    /// fourth pulls at about half thrust, slides, and runs a quarter faster.
    public static func scales(for gear: Int) -> (thrust: Double, cruise: Double, engineBrake: Double, grip: Double) {
        switch min(high, max(0, gear)) {
        case 1: (2.2, 0.5, 2.60, 1.6)
        case 2: (1.5, 0.72, 1.60, 1.25)
        case 3: (1.00, 0.95, 0.85, 1)
        case 4: (0.55, 1.25, 0.35, 0.7)
        default: (1.00, 1.00, 0.00, 1)
        }
    }

    /// The revs a perfect upshift starts from.
    public static let perfectRevs = 0.80
    /// A gear's revs must have been under this, climbing on the gas, before
    /// its upshift can pay: rocking down and up again earns nothing.
    public static let armRevs = 0.78
    /// Seconds a gear may sit at its limit before the upshift is late.
    public static let lateSeconds = 0.35
    /// A perfect upshift burns this much harder, for this long. The new
    /// gear's own top speed still caps it. An early or late shift costs
    /// nothing (Ian 2027-01-01: "shifting perfectly should ... benefit you").
    public static let perfectThrust = 0.6
    public static let perfectSeconds = 0.5

    /// How a shift out of `car`'s gear into `next` was timed.
    public static func grade(_ car: CarState, to next: Int, terminalSpeed: Double) -> ShiftGrade {
        guard car.gear > 0, next > car.gear, car.shift.armed else { return .plain }
        if car.shift.limitSeconds > lateSeconds { return .late }
        let revs = rpm(speed: car.speed, terminalSpeed: terminalSpeed, gear: car.gear, thrusting: false)
        return revs >= perfectRevs ? .perfect : .early
    }

    /// Normalized engine RPM (0...1.35; 1.0 = redline for the active gear).
    /// Gear 0 (direct drive) reports speed relative to `terminalSpeed`, capped at 1.
    public static func rpm(speed: Double, terminalSpeed: Double, gear: Int, thrusting: Bool) -> Double {
        let top = max(0.1, terminalSpeed)
        guard gear > 0 else {
            return min(1.0, max(0, speed / top))
        }
        let cap = max(0.1, top * scales(for: gear).cruise)
        let road = max(0, speed / cap)
        // Throttle spools RPM slightly ahead of road speed at low pace so
        // launches sound and flame crisp right off the line.
        let spooled = thrusting ? max(road, min(0.42, road + 0.16)) : road
        return min(1.35, spooled)
    }
}

public enum ShiftGrade: Sendable {
    /// A downshift, or a gear that was never wound up: nothing to grade.
    case plain
    case early, perfect, late
}

/// What grading a shift needs to remember. None of it is on the wire: the
/// guest keeps its own through a reconciliation (`ShipPredictor`).
public struct ShiftState: Equatable, Sendable {
    /// This gear has pulled from low revs.
    public var armed = false
    /// Seconds spent at this gear's limit.
    public var limitSeconds = 0.0
    /// What is left of a perfect shift's extra thrust.
    public var boostSeconds = 0.0

    public init() {}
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
        ropePressed: Bool = false
    ) -> PlayerInput {
        let torque = (leftPressed ? torque(for: .left) : 0)
            + (rightPressed ? torque(for: .right) : 0)
        return PlayerInput(
            tick: tick,
            torque: torque,
            thrust: thrustPressed,
            fire: firePressed,
            tractor: false,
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
