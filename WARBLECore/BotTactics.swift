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

/// Press, charge and release exactly as the human does. No direct weapon spawning.
struct BotWeaponPlan: Sendable {
    private var target: RopeTarget?
    private var began = 0.0
    private var invalidSince: Double?
    private var nextAction = 0.0
    private(set) var maneuver: BotManeuver?
    private(set) var cancelCharge = false

    mutating func apply(to original: PlayerInput, route: BotRoute?, context c: BotContext) -> PlayerInput {
        var input = original
        maneuver = nil
        cancelCharge = false
        guard !c.car.wrecked, c.car.finishSeconds == nil else { return input }
        if c.state.ropes.contains(where: { $0.owner == c.carIndex }) {
            target = nil
            nextAction = c.state.elapsed + 1.0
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
            if !valid && invalidSince == nil { invalidSince = c.state.elapsed }
            if let invalidSince {
                let elapsed = c.state.elapsed - invalidSince
                let result = Self.safeRelease(original, context: c, secondsLeft: max(0, 0.5 - elapsed))
                input = result.input
                if result.clear || elapsed >= 0.5 {
                    input.rope = false
                    cancelCharge = !result.clear
                    target = nil
                    self.invalidSince = nil
                    nextAction = c.state.elapsed + 1.5
                } else { input.rope = true }
                return input
            }
            let charge = min(1, Double(c.ropeChargeTicks) * c.configuration.stepDuration / max(0.001, c.configuration.ropeChargeSeconds))
            let actual = TrackEngine.castRope(from: c.carIndex, charge: max(0.2, charge), state: c.state, track: c.track, configuration: c.configuration)
            let elapsed = c.state.elapsed - began
            let aimed: Bool
            switch (wanted, actual.target) {
            case (.car(let a), .car(let b)): aimed = a == b
            case (.wall(let a), .wall(let b)): aimed = simd_distance(a,b) < 0.18
            default: aimed = false
            }
            // Charge runs through the real trigger. Release once the real cast reaches the target.
            if elapsed >= c.configuration.ropeChargeSeconds + 0.5 && !aimed {
                invalidSince = c.state.elapsed
                input.rope = true
                return input
            }
            if aimed && c.ropeChargeTicks > 0 {
                input.rope = false
                target = nil
                nextAction = c.state.elapsed + 1.5
                return input
            }
            if let point {
                let direction = point - c.car.position
                let error = atan2(sin(atan2(direction.y, direction.x) - c.car.heading), cos(atan2(direction.y, direction.x) - c.car.heading))
                input.torque = max(-1, min(1, error / max(0.001, c.configuration.torqueRate * c.configuration.stepDuration)))
                input.thrust = abs(error) < 0.25 && original.thrust
                input.tractor = false
            }
            input.rope = true
            maneuver = { if case .wall = wanted { return .wallSwing }; return .shipLasso }()
            return input
        }
        guard c.weaponCooldownTicks == 0, c.state.elapsed >= nextAction else { return input }
        let cast = TrackEngine.castRope(from: c.carIndex, charge: 1, state: c.state, track: c.track, configuration: c.configuration)
        if let anchor = route?.anchor, route?.maneuver == .wallSwing {
            target = .wall(anchor); began = c.state.elapsed
            input.rope = true; maneuver = .wallSwing
        } else if case .car(let index) = cast.target {
            let distance = simd_distance(c.car.position, c.state.cars[index].position)
            // Alternate available attacks; neither is exclusive to a profile.
            if (Int(c.state.elapsed / 1.1) + c.carIndex) % 2 == 0 && distance > 0.25 {
                target = .car(index); began = c.state.elapsed
                input.rope = true; maneuver = .shipLasso
            } else if distance < 1.2 {
                input.fire = true; maneuver = .laser
                nextAction = c.state.elapsed + 1.5
            }
        }
        return input
    }
    /// Search only headings reachable before the recovery deadline. If none clears,
    /// the driver cancels the charge rather than casting into an unintended target.
    private static func safeRelease(_ original: PlayerInput, context c: BotContext,
                                    secondsLeft: Double) -> (input: PlayerInput, clear: Bool) {
        let dt = c.configuration.stepDuration
        let turn = c.configuration.torqueRate * c.configuration.power(damage: c.car.damage)
        let reach = turn * max(dt, secondsLeft)
        let charge = max(0.2, min(1, Double(c.ropeChargeTicks) * dt / max(0.001,c.configuration.ropeChargeSeconds)))
        var best = original
        var bestScore = Double.infinity
        for fraction in [-1.0,-0.75,-0.5,-0.25,0,0.25,0.5,0.75,1] {
            let heading = c.car.heading + reach * fraction
            var hypothetical = c.state
            hypothetical.cars[c.carIndex].heading = heading
            let cast = TrackEngine.castRope(from: c.carIndex,charge: charge,state: hypothetical,track: c.track,configuration: c.configuration)
            let risk: Double
            switch cast.target {
            case nil: risk = 0
            case .wall(let point): risk = 2 + 1 / max(0.05,simd_distance(point,c.car.position))
            case .car: risk = 10
            }
            let score = risk + abs(fraction) * 0.01
            if score < bestScore {
                bestScore = score
                best.torque = max(-1,min(1,reach * fraction / max(0.001,turn * dt)))
            }
        }
        best.thrust = false
        best.tractor = false
        // Fire happens after integration; inspect the position and heading the cast will actually use.
        var predicted = c.state
        predicted.cars[c.carIndex] = TrackEngine.fly(c.car,control: best,configuration: c.configuration,
            wallGrip: TrackEngine.wallGrip(c.car,track: c.track,configuration: c.configuration,deformation: c.state.deformation))
        let cast = TrackEngine.castRope(from: c.carIndex,charge: charge,state: predicted,track: c.track,configuration: c.configuration)
        return (best, cast.target == nil)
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
                let nose = SIMD2(cos(c.car.heading),sin(c.car.heading))
                input.tractor = simd_dot(nose,c.car.velocity) > c.car.speed * 0.8
                return input
            }
        }
        return input
    }
}
