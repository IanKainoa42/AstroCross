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
        let t = c.track.samples[car.sampleIndex].tangent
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
        if let rut = c.state.rutMap.rutChannel(at: index, normalizedOffset: 0, reach: 20), rut.wear > 0.05 {
            routes.append(BotRoute(maneuver: .rut, normalizedOffset: rut.centerOffset, anchor: nil, utility: 0))
        }
        // At most one wall candidate per pass keeps forecasting bounded even on rich terrain.
        // Anchor toward the inside of the coming bend, including slopes pushing toward the opposite wall.
        let curvature = c.track.curvature[index]
        if abs(curvature) > 0.15, c.car.speed > 0.4, routes.count < 8 {
            let side: RailSide = curvature > 0 ? .left : .right
            let sample = c.track.samples[index]
            let width = c.track.halfWidth(side, index: index, deformation: c.state.deformation)
            let anchor = sample.point + sample.normal * width * (curvature > 0 ? 1.0 : -1.0)
            if simd_distance(anchor, c.car.position) < c.configuration.ropeRange * 0.9 {
                routes.append(BotRoute(maneuver: .wallSwing, normalizedOffset: 0, anchor: anchor, utility: 0))
            }
        }
        return routes.prefix(8).map { route in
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
        let traffic = c.traffic
        for step in 0..<steps {
            let elapsed = Double(step) * dt
            if step % 6 == 0 {
                input = TrackEngine.paceCommand(track: c.track, car: ship, configuration: c.configuration,
                    pace: c.configuration.rivalPace, traffic: [], tick: c.state.tick,
                    targetOffset: route.maneuver == .cleanLine || route.anchor != nil ? nil : route.normalizedOffset)
                if let anchor = route.anchor, !anchored {
                    let direction = anchor - ship.position
                    let error = atan2(sin(atan2(direction.y,direction.x)-ship.heading),cos(atan2(direction.y,direction.x)-ship.heading))
                    input.torque = max(-1, min(1, error / max(0.001, c.configuration.torqueRate * dt)))
                    input.thrust = abs(error) < 0.25 && input.thrust
                    input.tractor = false
                    let charge = min(1, elapsed / max(0.001, c.configuration.ropeChargeSeconds))
                    var forecast = c.state
                    forecast.cars[c.carIndex] = ship
                    if case .wall(let actual) = TrackEngine.castRope(from: c.carIndex, charge: max(0.2,charge), state: forecast, track: c.track, configuration: c.configuration).target,
                       simd_distance(actual, anchor) < 0.18, elapsed > dt {
                        anchored = true
                    }
                }
            }
            let settled = TrackEngine.stepShip(ship, control: input, track: c.track, configuration: c.configuration,
                deformation: c.state.deformation, rutMap: c.state.rutMap, phase: .racing)
            ship = settled.car
            if let anchor = route.anchor, anchored {
                let delta = anchor - ship.position
                let distance = simd_length(delta)
                if distance < c.configuration.shipRadius * 1.2 { anchored = false }
                else { ship.velocity += delta / distance * (c.configuration.ropePull * c.configuration.ropeWallPull * dt) }
            }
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
        if route.anchor != nil && !anchored { return -.infinity }
        let progress = (ship.lapProgress - c.car.lapProgress) * c.track.totalLength / horizon
        return progress - cost
    }
}
