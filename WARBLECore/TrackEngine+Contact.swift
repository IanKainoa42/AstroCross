import Foundation
import simd

extension TrackEngine {
    // MARK: Contact

    mutating func resolveShipContacts(events: inout [TrackEvent]) {
        let reach = configuration.shipRadius * 2
        let count = state.cars.count
        var pair: UInt64 = 0
        for a in 0 ..< count {
            for b in (a + 1) ..< count {
                let bit: UInt64 = 1 << pair
                pair += 1
                let delta = state.cars[b].position - state.cars[a].position
                let distance = simd_length(delta)
                // One on a bridge and one underneath pass straight through,
                // and so does anything through a wreck.
                guard distance < reach, !state.cars[a].wrecked, !state.cars[b].wrecked,
                      track.sameLevel(state.cars[a].sampleIndex, state.cars[b].sampleIndex) else {
                    state.touchingPairs &= ~bit
                    continue
                }
                let normal = distance > 1e-9 ? delta / distance : SIMD2(cos(state.cars[a].heading), sin(state.cars[a].heading))
                let overlap = reach - distance
                state.cars[a].position -= normal * (overlap / 2)
                state.cars[b].position += normal * (overlap / 2)
                
                let relativeVelocity = state.cars[a].velocity - state.cars[b].velocity
                let closing = simd_dot(relativeVelocity, normal)
                let effectiveCrashSpeed = ShipContactSeverity.speed(relativeVelocity: relativeVelocity, normal: normal)
                
                if crashOutLive, state.touchingPairs & bit == 0,
                   case let share = effectiveCrashSpeed / shipCrashLimit(a, b), share >= Self.impactShareFloor {
                    for car in [a, b] where state.cars[car].finishSeconds == nil {
                        events.append(.impact(car: car, share: share))
                    }
                }
                if crashesOut(a, b, closing: effectiveCrashSpeed) {
                    let at = state.cars[a].position + normal * configuration.shipRadius
                    for car in [a, b] { wreck(car, at: at, events: &events) }
                    state.touchingPairs &= ~bit
                    continue
                }
                if closing > 0 {
                    // Equal masses: each takes half the exchange.
                    let impulse = closing * (1 + configuration.shipRestitution) / 2
                    state.cars[a].velocity -= normal * impulse
                    state.cars[b].velocity += normal * impulse
                    let tangent = SIMD2(-normal.y, normal.x)
                    let slip = simd_dot(relativeVelocity, tangent)
                    let spinKick = slip * configuration.shipContactSpin
                    state.cars[a].spin += spinKick
                    state.cars[b].spin -= spinKick
                    
                    let hurt = max(0, effectiveCrashSpeed - Self.contactDamageThreshold) * configuration.damagePerHit * 0.8
                    let (rearA, rearB) = Self.rammerShares(a: state.cars[a].velocity, b: state.cars[b].velocity, normal: normal,
                                                           penalty: configuration.rammerPenalty)
                    state.cars[a].damage = min(1, state.cars[a].damage + hurt * rearA)
                    state.cars[b].damage = min(1, state.cars[b].damage + hurt * rearB)
                    if closing > 0.15, state.touchingPairs & bit == 0 {
                        events.append(.shipContact(
                            first: a,
                            second: b,
                            position: state.cars[a].position + normal * configuration.shipRadius,
                            severity: min(1, closing)
                        ))
                    }
                }
                state.touchingPairs |= bit
            }
        }
    }

    /// Who drove into whom: each ship's share of the closing speed (its own
    /// velocity toward the other) tilts the pair's hurt toward it. A pure
    /// rear-ender takes `1 + penalty` of the hurt and the ship it hit
    /// `1 - penalty`; a head-on splits it evenly. The total never changes.
    static func rammerShares(a: SIMD2<Double>, b: SIMD2<Double>, normal: SIMD2<Double>, penalty: Double) -> (Double, Double) {
        let intoB = max(0, simd_dot(a, normal))
        let intoA = max(0, -simd_dot(b, normal))
        guard intoA + intoB > 1e-9 else { return (1, 1) }
        let tilt = penalty * (intoB - intoA) / (intoA + intoB)
        return (1 + tilt, 1 - tilt)
    }

    /// A touch this far under the limit is not worth a gauge, or a reliable
    /// message to every guest.
    static let impactShareFloor = 0.2

    var crashOutLive: Bool { Self.crashOutLive(configuration, phase: state.phase) }

    static func crashOutLive(_ configuration: TrackConfiguration, phase: RacePhase) -> Bool {
        configuration.crashOutEnabled && phase != .countdown
    }

    /// A hull worn to nothing wrecks, when the race says so.
    static func wornOut(_ car: CarState, configuration: TrackConfiguration) -> Bool {
        configuration.wreckAtFullDamage && car.damage >= 0.999 && !car.wrecked && car.finishSeconds == nil
    }

    /// A stunned ship cannot brace: either one stunned lowers the limit.
    func shipCrashLimit(_ a: Int, _ b: Int) -> Double {
        configuration.crashOutClosingSpeed
            * (state.cars[a].stunSeconds > 0 || state.cars[b].stunSeconds > 0 ? configuration.stunCrashScale : 1)
    }

    /// Crash Out: both still racing, and they met too hard -- head-on,
    /// T-bone or rear-end alike.
    func crashesOut(_ a: Int, _ b: Int, closing: Double) -> Bool {
        crashOutLive
            && closing > shipCrashLimit(a, b)
            && state.cars[a].finishSeconds == nil && state.cars[b].finishSeconds == nil
    }

}
