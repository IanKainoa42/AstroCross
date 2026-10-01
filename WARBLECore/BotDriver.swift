import Foundation
import simd

enum BotManeuver: Int, CaseIterable, Sendable {
    case cleanLine, passLeft, passRight, bermLeft, bermRight, rut, wallSwing, laser, shipLasso
}
struct BotContext {
    let track: TrackGeometry
    let configuration: TrackConfiguration
    let state: TrackState
    let carIndex: Int
    let weaponCooldownTicks: Int
    let ropeChargeTicks: Int
    var car: CarState { state.cars[carIndex] }
    var traffic: [CarState] { state.cars.enumerated().filter { $0.offset != carIndex && !$0.element.wrecked }.map(\.element) }
    func steering(offset: Double? = nil, pace: Double? = nil, car: CarState? = nil) -> PlayerInput {
        TrackEngine.paceCommand(track: track, car: car ?? self.car, configuration: configuration,
            pace: pace ?? configuration.rivalPace, traffic: traffic, tick: state.tick, targetOffset: offset)
    }
}
struct BotDecision { var input: PlayerInput; var maneuver: BotManeuver; var cancelCharge = false }

/// State is local to the authoritative engine, never a guest prediction or wire payload.
struct BotDriver: Sendable {
    let preferences: BotPreferences
    private(set) var route: BotRoute?
    private var nextPlan: UInt64 = 0
    private var committedUntil: UInt64 = 0
    private var weapons = BotWeaponPlan()
    private(set) var assistance = 0.0
    private var lastImpact = -Double.infinity
    private var referenceSpeed = 0.0
    private var lastConfiguration: TrackConfiguration?
    init(seed: Int) { preferences = BotPreferences(seed: seed) }
    mutating func reset() { self = BotDriver(seed: preferences.seed) }
    mutating func noteImpact(at seconds: Double) { lastImpact = seconds; assistance = 0 }

    mutating func decide(_ c: BotContext) -> BotDecision {
        guard !c.car.wrecked, c.car.finishSeconds == nil, c.state.phase != .countdown else {
            reset()
            return BotDecision(input: .idle(tick: c.state.tick), maneuver: .cleanLine)
        }
        let dt = c.configuration.stepDuration
        guard dt > 0, dt.isFinite, c.car.position.x.isFinite, c.car.position.y.isFinite else {
            return BotDecision(input: .idle(tick: c.state.tick), maneuver: .cleanLine)
        }
        if lastConfiguration != c.configuration {
            route = nil
            nextPlan = c.state.tick
            committedUntil = c.state.tick
            lastConfiguration = c.configuration
        }
        if nextPlan == 0 { nextPlan = c.state.tick + UInt64(preferences.seed % 11) }
        let blocked = route.map { !BotRoutePlanner.immediateClear($0, context: c) } ?? false
        if blocked { route = nil }
        if c.state.tick >= nextPlan {
            let candidates = BotRoutePlanner.candidates(c)
            let candidate = BotRoutePlanner.choose(candidates, preferences: preferences)
            if let old = route, !candidates.contains(where: {
                $0.maneuver == old.maneuver && $0.utility.isFinite
                    && abs($0.normalizedOffset - old.normalizedOffset) < 0.05
            }) { route = nil }
            if c.state.tick >= committedUntil || blocked || route == nil {
                route = candidate
                committedUntil = c.state.tick + UInt64(max(1, (0.35 / dt).rounded()))
            }
            nextPlan = c.state.tick + UInt64(max(1, (0.20 / dt).rounded()))
        }
        let active = c.state.cars.filter { !$0.wrecked && $0.finishSeconds == nil }
        let mean = active.reduce(0.0) { sum, car in
            sum + max(0, simd_dot(car.velocity, c.track.samples[car.sampleIndex].tangent))
        } / Double(max(1, active.count))
        referenceSpeed += (mean - referenceSpeed) * (1 - exp(-dt / 0.75))
        let gap = BotCatchUp.gap(context: c, referenceSpeed: referenceSpeed)
        let request = BotCatchUp.request(gapSeconds: gap, secondsSinceImpact: c.state.elapsed - lastImpact)
        if request == 0 || !c.configuration.botCatchUpEnabled { assistance = 0 }
        else { assistance += (request - assistance) * (1 - exp(-dt / 0.75)) }
        let offset = route.flatMap { $0.maneuver == .cleanLine || $0.maneuver == .wallSwing ? nil : $0.normalizedOffset }
        let input = c.steering(offset: offset, pace: c.configuration.rivalPace * (1 + assistance))
        let armed = c.state.elapsed < max(2.0, c.configuration.weaponsColdSeconds)
            ? input : weapons.apply(to: input, route: route, context: c)
        return BotDecision(input: BotTraffic.avoid(armed, context: c), maneuver: weapons.maneuver ?? route?.maneuver ?? .cleanLine,
            cancelCharge: weapons.cancelCharge)
    }
}
