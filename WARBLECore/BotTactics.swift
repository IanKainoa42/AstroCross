import Foundation
import simd

struct BotPreferences: Sendable {
    let seed: Int
    func weight(for maneuver: BotManeuver) -> Double {
        let bucket = ((abs(seed % 11)) * 7 + maneuver.rawValue * 3) % 11
        return 0.9 + Double(bucket) * 0.02
    }
}
enum BotCatchUp {
    static func request(gapSeconds: Double?, secondsSinceImpact: Double) -> Double {
        guard let gap = gapSeconds, gap.isFinite, secondsSinceImpact >= 2 else { return 0 }
        return 0.03 * min(1, max(0, (gap - 2) / 3))
    }
    static func gap(context c: BotContext, referenceSpeed: Double) -> Double? {
        guard referenceSpeed > 0.1, referenceSpeed.isFinite else { return nil }
        let distances = c.state.cars.enumerated().compactMap { index, other -> Double? in
            guard index != c.carIndex, !other.wrecked, other.finishSeconds == nil,
                  other.lapsCompleted == c.car.lapsCompleted,
                  c.track.sameLevel(other.sampleIndex, c.car.sampleIndex) else { return nil }
            let distance = (other.lapProgress - c.car.lapProgress) * c.track.totalLength
            return distance > 0 ? distance : nil
        }
        return distances.min().map { $0 / referenceSpeed }
    }
}

/// Aim, then press the same beam pad a human pilot has. A wall whip is
/// held for `ropeSeconds`. A ship is held through the safe window, and one
/// catch in four is clung to until the line breaks.
struct BotWeaponPlan: Sendable {
    private var target: RopeTarget?
    private var began = 0.0
    private var nextAction = 0.0
    /// Radians off the ship's middle this lasso is aimed. Zero is a fair
    /// catch; anything else sits outside the beam.
    private var aimBias = 0.0
    /// When the beam caught, while it holds.
    private var holding: Double?
    /// Extra seconds past the safe window on this catch. Zero lets go clean.
    private var overstay = 0.0
    /// When some ship's beam caught this bot, while it holds.
    private var held: Double?
    /// Bolts taken so far; two in five are pulled off the target.
    private var shots = 0
    /// Ticks left steering off the target before a pulled shot goes.
    private var pullTicks = 0
    private var pullTorque = 0.0
    private(set) var maneuver: BotManeuver?

    /// Heading error a ship lasso settles to before the pad goes down.
    /// Wider than this and the press is still sweeping through the target.
    static let lassoSettle = 0.02

    /// Radians off the target's middle. Dead on for one window in five;
    /// otherwise 10°–14°, outside the beam, so the press misses.
    static func lassoBias(car: Int, window: Int) -> Double {
        let roll = (window &* 3 &+ car &* 5) % 5
        if roll == 0 { return 0 }
        let side = (window &+ car) % 2 == 0 ? 1.0 : -1.0
        let degrees = 10.0 + Double((window &* 7 &+ car) % 5)
        return side * degrees * .pi / 180
    }

    mutating func apply(to original: PlayerInput, route: BotRoute?, context c: BotContext) -> PlayerInput {
        var input = original
        input.rope = false
        maneuver = nil
        guard !c.car.wrecked, c.car.finishSeconds == nil else { holding = nil; return input }
        // Caught on a beam: after a beat, fight back -- three holds in five
        // get a zap, the rest are ridden out with the pads still, so a stray
        // shot or cast never counters by accident. Bots never sling: flung
        // along the nose it wrecked them on a bank turn's outer rail.
        if c.state.ropes.contains(where: { $0.target == .car(c.carIndex) }) {
            pullTicks = 0
            let since = held ?? c.state.elapsed
            held = since
            let roll = (Int(since / c.configuration.stepDuration) &+ c.carIndex &* 7) % 5
            let reaction = 0.35 + 0.05 * Double(c.carIndex % 5)
            input.fire = roll >= 2 && c.weaponCooldownTicks == 0 && c.state.elapsed - since >= reaction && c.car.boltAmmo > 0
            return input
        }
        held = nil
        if c.state.ropes.contains(where: { $0.owner == c.carIndex }) {
            target = nil
            if holding == nil {
                holding = c.state.elapsed
                let tick = Int((c.state.elapsed / c.configuration.stepDuration).rounded())
                overstay = (tick &+ c.carIndex &* 3) % 4 == 0 ? 0.55 : 0
            }
            let since = holding ?? c.state.elapsed
            let ship = c.state.ropes.contains { rope in
                guard rope.owner == c.carIndex, case .car = rope.target else { return false }
                return true
            }
            let limit = ship ? c.configuration.ropeSafeSeconds + overstay : c.configuration.ropeSeconds
            input.rope = c.state.elapsed - since < limit
            nextAction = c.state.elapsed + 1.0
            return input
        }
        holding = nil
        if pullTicks > 0 {
            input.torque = pullTorque
            pullTicks -= 1
            if pullTicks == 0 {
                // Out of bolts: the pulled shot is dropped, not waited on.
                if c.car.boltAmmo > 0 { input.fire = true; maneuver = .laser }
            }
            return input
        }
        if let wanted = target {
            let point: SIMD2<Double>?
            switch wanted {
            case .wall(let p): point = p
            case .car(let index):
                point = c.state.cars.indices.contains(index) && !c.state.cars[index].wrecked
                    && c.state.cars[index].finishSeconds == nil ? c.state.cars[index].position : nil
            }
            let valid: Bool
            switch wanted {
            case .wall(let anchor):
                valid = route?.anchor.map { simd_distance($0, anchor) < 0.18 } == true
                    && BotRoutePlanner.wallAnchorReachable(anchor, context: c)
            case .car(let index):
                valid = point != nil && c.track.sameLevel(c.car.sampleIndex, c.state.cars[index].sampleIndex)
            }
            guard valid, let point, c.state.elapsed - began < 0.85 else {
                target = nil
                nextAction = c.state.elapsed + 0.5
                return input
            }
            let direction = point - c.car.position
            let error = atan2(sin(atan2(direction.y, direction.x) - c.car.heading),
                              cos(atan2(direction.y, direction.x) - c.car.heading))
            // A wall whip waits until the cast is on the anchor. A ship lasso
            // presses when the nose reaches its aim, usually wide of the hull,
            // and does not sweep the beam across them on the way.
            let linedUp: Bool
            var steer = error
            switch wanted {
            case .wall:
                let actual = TrackEngine.castRope(from: c.carIndex, charge: 1, state: c.state,
                    track: c.track, configuration: c.configuration)
                if case .wall(let anchor) = actual.target, simd_distance(anchor, point) < 0.18 {
                    linedUp = true
                } else {
                    linedUp = false
                }
            case .car:
                steer = atan2(sin(error - aimBias), cos(error - aimBias))
                linedUp = abs(steer) < Self.lassoSettle
            }
            if linedUp {
                // A wide ship aim that lands on the rail is a flub, not a
                // wall whip. Pressing there is how a miss turned into a latch.
                if case .car = wanted {
                    let actual = TrackEngine.castRope(from: c.carIndex, charge: 1, state: c.state,
                        track: c.track, configuration: c.configuration)
                    if case .wall = actual.target {
                        target = nil
                        nextAction = c.state.elapsed + 0.8
                        return input
                    }
                }
                input.rope = true
                target = nil
                nextAction = c.state.elapsed + 1.5
                maneuver = { if case .wall = wanted { return .wallSwing }; return .shipLasso }()
                return input
            }
            input.torque = max(-1, min(1, steer / max(0.001, c.configuration.torqueRate * c.configuration.turnBoost * c.configuration.stepDuration)))
            input.thrust = abs(error) < 0.25 && original.thrust
            input.tractor = false
            return input
        }
        guard c.weaponCooldownTicks == 0, c.state.elapsed >= nextAction else { return input }
        // Nothing left to throw: race on instead of lining up a dead weapon.
        guard c.car.boltAmmo > 0 || c.car.lassoAmmo > 0 else { return input }
        let cast = TrackEngine.castRope(from: c.carIndex, charge: 1, state: c.state, track: c.track, configuration: c.configuration)
        if let anchor = route?.anchor, route?.maneuver == .wallSwing, c.car.lassoAmmo > 0 {
            target = .wall(anchor); began = c.state.elapsed
            return apply(to: input, route: route, context: c)
        } else if case .car(let index) = cast.target {
            let distance = simd_distance(c.car.position, c.state.cars[index].position)
            // Alternate available attacks; neither is exclusive to a profile.
            let window = Int(c.state.elapsed / 1.1)
            if (window + c.carIndex) % 2 == 0 && distance > 0.25 && c.car.lassoAmmo > 0 {
                // Two lasso chances in five are let go: bots roped about
                // 40% too often (Ian, 2026-10-07). The pause is as long as
                // a held rope ties the bot up (`ropeSeconds` + the 1 s
                // after), so a passed-up lasso turns into no other throw.
                if (window / 2 + c.carIndex) % 5 < 2 {
                    nextAction = c.state.elapsed + c.configuration.ropeSeconds + 1.0
                    return input
                }
                target = .car(index)
                began = c.state.elapsed
                aimBias = Self.lassoBias(car: c.carIndex, window: window)
                return apply(to: input, route: route, context: c)
            } else if distance < 1.2 && c.car.boltAmmo > 0 {
                // The cast above means dead on, so a bot that fired on it
                // never missed. Two shots in five yank the nose off first,
                // 4 to 8 ticks of full lock (Ian, 2026-11-08).
                nextAction = c.state.elapsed + 1.5
                let shot = shots
                shots &+= 1
                if (shot &+ c.carIndex) % 5 < 2 {
                    pullTicks = 4 + (shot &* 3 &+ c.carIndex) % 5
                    pullTorque = (shot &+ c.carIndex) % 2 == 0 ? 1 : -1
                    return apply(to: input, route: route, context: c)
                }
                input.fire = true; maneuver = .laser
            }
        }
        return input
    }
}

/// Leave room for the collision response to be a consequence, not the normal way to pass.
enum BotTraffic {
    static func avoid(_ original: PlayerInput, context c: BotContext) -> PlayerInput {
        var input = original
        for other in c.traffic where c.track.sameLevel(c.car.sampleIndex, other.sampleIndex) {
            let gap = other.position - c.car.position
            let relative = c.car.velocity - other.velocity
            let square = simd_length_squared(relative)
            guard square > 0.04 else { continue }
            let approach = simd_dot(gap, relative) / square
            guard approach > 0, approach < 0.45 else { continue }
            let miss = simd_length(gap - relative * approach)
            if miss < c.configuration.shipRadius * 2.5 {
                input.thrust = false
                input.tractor = false
                if c.car.speed > 0.1 {
                    let travelDir = c.car.velocity / c.car.speed
                    let cross = travelDir.x * gap.y - travelDir.y * gap.x
                    input.torque = cross >= 0 ? -1 : 1
                }
                return input
            }
        }
        return input
    }
}
