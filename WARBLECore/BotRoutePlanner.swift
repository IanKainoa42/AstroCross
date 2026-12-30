import Foundation
import simd

struct BotRoute: Sendable {
    var maneuver: BotManeuver
    var normalizedOffset: Double
    var anchor: SIMD2<Double>?
    var utility: Double
}

enum BotRoutePlanner {
    static func choose(_ routes: [BotRoute], preferences: BotPreferences) -> BotRoute? {
        routes.filter { $0.utility.isFinite }.max {
            $0.utility + (preferences.weight(for: $0.maneuver) - 1) * 0.1
              < $1.utility + (preferences.weight(for: $1.maneuver) - 1) * 0.1
        }
    }
    static func immediateClear(_ route: BotRoute, context c: BotContext) -> Bool {
        let car = c.car
        if route.maneuver != .cleanLine && islandAhead(c) { return false }
        if let anchor = route.anchor {
            guard wallAnchorReachable(anchor, context: c) else { return false }
        }
        if route.maneuver != .cleanLine && route.anchor == nil {
            let i = c.track.index(from: car.sampleIndex, advancing: max(0.1, car.speed * 0.15))
            let sample = c.track.samples[i]
            let room = max(0, c.track.minimumHalfWidth(at: i) - c.configuration.shipRadius - 0.02)
            let offset = route.normalizedOffset * room
            let side: RailSide = offset >= 0 ? .left : .right
            guard abs(offset) + c.configuration.shipRadius <= c.track.halfWidth(side,index: i,deformation: c.state.deformation) else { return false }
            for block in c.track.blocks where c.track.sameLevel(i,block.sampleIndex) {
                var distance = abs(sample.arcLength - c.track.samples[block.sampleIndex].arcLength)
                distance = min(distance, c.track.totalLength - distance)
                if distance < block.reach + c.configuration.shipRadius,
                   abs(offset - block.offset) < block.radius + c.configuration.shipRadius { return false }
            }
        }
        let t = c.track.placement(of: car.position, near: car.sampleIndex, forkBranch: car.forkBranch).tangent
        for other in c.traffic where c.track.sameLevel(car.sampleIndex, other.sampleIndex) {
            let delta = other.position - car.position
            let ahead = simd_dot(delta, t)
            if ahead > 0 && ahead < c.configuration.shipRadius * 3,
               abs(simd_dot(delta, SIMD2(-t.y,t.x))) < c.configuration.shipRadius * 1.8 {
                return false
            }
        }
        return true
    }
    /// Give the established island-avoidance steering sole control of the
    /// line while a block is within its braking/turning lookahead.
    static func islandAhead(_ c: BotContext) -> Bool {
        let here = c.track.samples[c.car.sampleIndex].arcLength
        for block in c.track.blocks where c.track.sameLevel(c.car.sampleIndex,block.sampleIndex) {
            var gap = c.track.samples[block.sampleIndex].arcLength - here
            gap -= c.track.totalLength * (gap / c.track.totalLength).rounded(.down)
            if gap > c.track.totalLength / 2 { gap -= c.track.totalLength }
            let prepare = max(TrackEngine.islandLookahead, c.car.speed * 1.5)
            if gap > -block.reach && gap < block.reach + prepare { return true }
        }
        return false
    }
    static func wallAnchorReachable(_ anchor: SIMD2<Double>, context c: BotContext) -> Bool {
        guard c.configuration.ropeSeconds > 0, c.configuration.ropeRange > 0 else { return false }
        let placement = c.track.placement(of: anchor, near: c.car.sampleIndex, forkBranch: c.car.forkBranch)
        let side: RailSide = simd_dot(anchor - placement.closest, placement.normal) >= 0 ? .left : .right
        let currentWall = c.track.railPoint(side,index: placement.sampleIndex,deformation: c.state.deformation)
        guard simd_distance(anchor,currentWall) < c.configuration.shipRadius * 0.5 else { return false }
        var state = c.state
        let delta = anchor - c.car.position
        state.cars[c.carIndex].heading = atan2(delta.y, delta.x)
        let cast = TrackEngine.castRope(from: c.carIndex, charge: 1, state: state, track: c.track, configuration: c.configuration)
        guard case .wall(let actual) = cast.target else { return false }
        return simd_distance(actual, anchor) < 0.18
    }
    static func candidates(_ c: BotContext) -> [BotRoute] {
        let dt = c.configuration.stepDuration
        guard dt > 0, dt.isFinite, c.car.speed.isFinite else { return [] }
        let index = c.track.index(from: c.car.sampleIndex, advancing: max(0.2, c.car.speed * 0.25))
        var routes = [BotRoute(maneuver: .cleanLine, normalizedOffset: 0, anchor: nil, utility: 0),
                      BotRoute(maneuver: .passLeft, normalizedOffset: 0.55, anchor: nil, utility: 0),
                      BotRoute(maneuver: .passRight, normalizedOffset: -0.55, anchor: nil, utility: 0)]
        for (side, maneuver, sign) in [(RailSide.left, BotManeuver.bermLeft, 1.0), (.right, .bermRight, -1.0)] {
            if c.track.berm(side, at: index) > 0.15 {
                routes.append(BotRoute(maneuver: maneuver, normalizedOffset: sign * 0.92, anchor: nil, utility: 0))
            }
        }
        if c.track.centerBerm(at: index) > 0.15 {
            let width = max(0.01, c.track.minimumHalfWidth(at: index) - c.configuration.shipRadius - 0.02)
            routes.append(BotRoute(maneuver: c.track.centerOffset(at: index) >= 0 ? .bermLeft : .bermRight,
                normalizedOffset: max(-1, min(1, c.track.centerOffset(at: index) / width)), anchor: nil, utility: 0))
        }
        if c.state.rutMap.revision > 0, let rut = c.state.rutMap.rutChannel(at: index, normalizedOffset: 0, reach: 20), rut.wear > 0.05 {
            routes.append(BotRoute(maneuver: .rut, normalizedOffset: rut.centerOffset, anchor: nil, utility: 0))
        }
        // At most one wall candidate per pass keeps forecasting bounded even on rich terrain.
        // Anchor toward the inside of the coming bend, including slopes pushing toward the opposite wall.
        // Three bends in ten a bot does not even consider the swing: wall
        // ropes were about 30% too frequent (Ian, 2026-10-07). Cut here, not
        // in the weapon plan, so the bot plans a line it will actually fly.
        let curvature = c.track.curvature[index]
        let swingWindow = Int(c.state.elapsed / 1.1) + c.carIndex * 3
        if !c.weaponsCold, abs(curvature) > 0.15, c.car.speed > 0.4, routes.count < 8, swingWindow % 10 >= 3 {
            let side: RailSide = curvature > 0 ? .left : .right
            let sample = c.track.samples[index]
            let width = c.track.halfWidth(side, index: index, deformation: c.state.deformation)
            let anchor = sample.point + sample.normal * width * (curvature > 0 ? 1.0 : -1.0)
            if simd_distance(anchor, c.car.position) < c.configuration.ropeRange * 0.9 {
                routes.append(BotRoute(maneuver: .wallSwing, normalizedOffset: 0, anchor: anchor, utility: 0))
            }
        }
        let available = islandAhead(c) ? routes.filter { $0.maneuver == .cleanLine } : Array(routes.prefix(8))
        return available.map { route in
            var result = route
            result.utility = evaluate(route, context: c)
            return result
        }
    }
    private static func evaluate(_ route: BotRoute, context c: BotContext) -> Double {
        var ship = c.car
        let dt = c.configuration.stepDuration
        let horizon = route.anchor == nil ? 0.3 : 0.6
        let steps = min(144, max(1, Int((horizon / dt).rounded())))
        var input = c.steering()
        var cost = 0.0
        var anchored = false
        var castOnce = false
        var ropeTicks = 0
        var heldAnchor: SIMD2<Double>?
        let traffic = c.traffic
        for step in 0..<steps {
            let elapsed = Double(step) * dt
            if step % 6 == 0 {
                input = TrackEngine.paceCommand(track: c.track, car: ship, configuration: c.configuration,
                    pace: c.configuration.rivalPace, traffic: [], tick: c.state.tick,
                    targetOffset: route.maneuver == .cleanLine || route.anchor != nil ? nil : route.normalizedOffset)
                if let anchor = route.anchor, !castOnce {
                    let direction = anchor - ship.position
                    let error = atan2(sin(atan2(direction.y,direction.x)-ship.heading),cos(atan2(direction.y,direction.x)-ship.heading))
                    input.torque = max(-1, min(1, error / max(0.001, c.configuration.torqueRate * c.configuration.turnBoost * dt)))
                    input.thrust = abs(error) < 0.25 && input.thrust
                    input.tractor = false
                }
            }
            let grip = TrackEngine.slip(ship,track: c.track,configuration: c.configuration,deformation: c.state.deformation)
            ship = TrackEngine.fly(ship,control: input,configuration: c.configuration,wallGrip: grip)
            if let anchor = route.anchor {
                // Casting every tick of a 72-step forecast for every wall
                // candidate was the host's biggest single cost; every third
                // tick anchors at most 17 ms late in a plan that is replanned
                // every 200 ms anyway.
                if !castOnce, step % 3 == 0 {
                    var forecast = c.state
                    forecast.cars[c.carIndex] = ship
                    if case .wall(let actual) = TrackEngine.castRope(from: c.carIndex, charge: 1, state: forecast, track: c.track, configuration: c.configuration).target,
                       simd_distance(actual, anchor) < 0.18 {
                        heldAnchor = actual
                        castOnce = true
                        anchored = true
                        ropeTicks = Int((c.configuration.ropeSeconds / dt).rounded())
                        ship.velocity -= SIMD2(cos(ship.heading),sin(ship.heading)) * c.configuration.ropeRecoil
                    }
                }
                if anchored {
                    ropeTicks -= 1
                    if let pull = TrackEngine.wallRopeImpulse(owner: ship,anchor: heldAnchor ?? anchor,remainingTicks: ropeTicks,
                        configuration: c.configuration,track: c.track,deformation: c.state.deformation) { ship.velocity += pull }
                    else { anchored = false }
                }
            }
            let settled = TrackEngine.settle(ship,index: c.carIndex,track: c.track,configuration: c.configuration,
                deformation: c.state.deformation,rutMap: c.state.rutMap,phase: .racing,lapsToWin: .max,elapsed: 0)
            ship = settled.car
            guard ship.position.x.isFinite, ship.position.y.isFinite, ship.speed.isFinite else { return -.infinity }
            for event in settled.events {
                if case let .railStrike(_, _, _, angle, speed) = event {
                    let impact = speed * c.configuration.headOn(angle)
                    if c.configuration.crashOutEnabled && impact > c.configuration.crashOutWallSpeed { return -.infinity }
                    cost += impact * 0.25
                }
            }
            if step % 6 == 0 {
                for other in traffic where c.track.sameLevel(ship.sampleIndex, other.sampleIndex) {
                    let delta = other.position + other.velocity * elapsed - ship.position
                    let distance = simd_length(delta)
                    if distance < c.configuration.shipRadius * 2.2 {
                        let normal = distance > 1e-9 ? delta / distance : SIMD2(1,0)
                        let closing = ShipContactSeverity.speed(relativeVelocity: ship.velocity - other.velocity, normal: normal)
                        if c.configuration.crashOutEnabled && closing > c.configuration.crashOutClosingSpeed { return -.infinity }
                        cost += 0.06 + closing * 0.05
                    }
                }
            }
        }
        if route.anchor != nil && !castOnce { return -.infinity }
        let progress = (ship.lapProgress - c.car.lapProgress) * c.track.totalLength / horizon
        return progress - cost
    }
}
