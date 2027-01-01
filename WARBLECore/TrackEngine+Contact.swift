import Foundation
import simd

extension TrackEngine {
    // MARK: Hitbox

    /// A hull's hitbox is a capsule along its nose (Ian 2026-12-29: "if we
    /// stretch the hull and change its shape it should effect the hitbox"):
    /// `hullWidth` of the ship's radius thick, `hullLength` of it from the
    /// middle to either end. Both 1 is the old circle, bit for bit. Every
    /// hull shares it; rails, edges and teeth still meet the circle.
    static func hullEnds(_ car: CarState, at position: SIMD2<Double>? = nil, configuration: TrackConfiguration) -> (SIMD2<Double>, SIMD2<Double>) {
        let middle = position ?? car.position
        let half = max(0, configuration.hullLength - configuration.hullWidth) * configuration.shipRadius
        let nose = SIMD2(cos(car.heading), sin(car.heading)) * half
        return (middle - nose, middle + nose)
    }

    /// How far the hull reaches from its middle toward something whose
    /// face points along `normal`: its thickness side on, its length nose
    /// on. What a rail, an edge or an island keeps the middle away by.
    static func hullReach(_ car: CarState, toward normal: SIMD2<Double>, configuration: TrackConfiguration) -> Double {
        let nose = SIMD2(cos(car.heading), sin(car.heading))
        let stretch = configuration.hullLength - configuration.hullWidth
        return configuration.shipRadius * (configuration.hullWidth + stretch * abs(simd_dot(nose, normal)))
    }

    /// From the nearest point of one hull's spine to the nearest of the
    /// other's, and how far apart those may be before the hulls touch.
    static func hullGap(_ a: CarState, _ b: CarState, configuration: TrackConfiguration) -> (delta: SIMD2<Double>, reach: Double, armA: SIMD2<Double>, armB: SIMD2<Double>) {
        let long = configuration.bumpLength ?? configuration.hullLength, wide = configuration.bumpWidth ?? configuration.hullWidth
        let reach = configuration.shipRadius * wide * 2
        guard long > wide else { return (b.position - a.position, reach, .zero, .zero) }
        func ends(_ car: CarState) -> (SIMD2<Double>, SIMD2<Double>) {
            let nose = SIMD2(cos(car.heading), sin(car.heading)) * ((long - wide) * configuration.shipRadius)
            return (car.position - nose, car.position + nose)
        }
        let (a0, a1) = ends(a), (b0, b1) = ends(b)
        let (onA, onB) = nearest(a0, a1, b0, b1)
        return (onB - onA, reach, onA - a.position, onB - b.position)
    }

    /// Which way the touch lies from a hull's middle: where along it the
    /// other ship met it, so a knock on the tail's side turns it. `out` is
    /// the way out of the hull there.
    static func touchPoint(_ arm: SIMD2<Double>, out: SIMD2<Double>, configuration: TrackConfiguration) -> SIMD2<Double> {
        guard arm != .zero, let wide = configuration.bumpWidth else { return out }
        return simd_normalize(arm + out * (wide * configuration.shipRadius))
    }

    /// The nearest points of two line pieces to each other.
    static func nearest(_ p1: SIMD2<Double>, _ q1: SIMD2<Double>, _ p2: SIMD2<Double>, _ q2: SIMD2<Double>) -> (SIMD2<Double>, SIMD2<Double>) {
        let d1 = q1 - p1, d2 = q2 - p2, r = p1 - p2
        let a = simd_length_squared(d1), e = simd_length_squared(d2), f = simd_dot(d2, r)
        var s = 0.0, t = 0.0
        if a <= 1e-12, e <= 1e-12 { return (p1, p2) }
        if a <= 1e-12 {
            t = min(1, max(0, f / e))
        } else {
            let c = simd_dot(d1, r)
            if e <= 1e-12 {
                s = min(1, max(0, -c / a))
            } else {
                let b = simd_dot(d1, d2), denom = a * e - b * b
                s = denom > 1e-12 ? min(1, max(0, (b * f - c * e) / denom)) : 0.5
                t = (b * s + f) / e
                if t < 0 { t = 0; s = min(1, max(0, -c / a)) } else if t > 1 { t = 1; s = min(1, max(0, (b - c) / a)) }
            }
        }
        return (p1 + d1 * s, p2 + d2 * t)
    }

    // MARK: Contact

    mutating func resolveShipContacts(events: inout [TrackEvent]) {
        let count = state.cars.count
        var pair: UInt64 = 0
        for a in 0 ..< count {
            for b in (a + 1) ..< count {
                let bit: UInt64 = 1 << pair
                pair += 1
                let (delta, reach, armA, armB) = Self.hullGap(state.cars[a], state.cars[b], configuration: configuration)
                let distance = simd_length(delta)
                // One on a bridge and one underneath pass straight through,
                // and so does anything through a wreck.
                guard distance < reach, !state.cars[a].wrecked, !state.cars[b].wrecked,
                      track.sameFloor(state.cars[a].sampleIndex, branch: state.cars[a].forkBranch, state.cars[b].sampleIndex, branch: state.cars[b].forkBranch) else {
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
                    var first = state.cars[a], second = state.cars[b]
                    Self.shipContactPush(&first, &second, normal: normal, relativeVelocity: relativeVelocity,
                                         closing: closing, armA: armA, armB: armB, configuration: configuration)
                    state.cars[a] = first
                    state.cars[b] = second
                    touch(a, by: b)
                    touch(b, by: a)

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

    /// Two ships touching and closing: the push, the paint drag and the
    /// spin each takes. The host's contact and a predicting guest's (its own
    /// ship against the field as it last heard it) share this, so a guest
    /// leaning on a rival moves the way the host will move it.
    static func shipContactPush(
        _ a: inout CarState,
        _ b: inout CarState,
        normal: SIMD2<Double>,
        relativeVelocity: SIMD2<Double>,
        closing: Double,
        armA: SIMD2<Double> = .zero,
        armB: SIMD2<Double> = .zero,
        configuration: TrackConfiguration
    ) {
        // Heavy ships (Ian 2026-12-07). How hard the touch is,
        // against terminal speed and the ships' weight: a lean
        // below `shipSpinSoft`, a full knock by `shipSpinHard`.
        let weight = max(0.4, configuration.shipWeight)
        let terminal = max(0.2, configuration.terminalSpeed) * weight
        let before = (a.velocity, b.velocity)
        defer {
            // A ship that has just been shot is dead weight (Ian 2026-12-28:
            // "the person that gets trampled gets also pushed forward by the
            // people behind him so nothing really happened"): a touch never
            // adds to a stunned ship's speed along its own travel, and
            // whoever ran into it loses what it would have handed over.
            if configuration.stunAnchor > 0 {
                Self.anchor(&a, was: before.0, pusher: &b, share: configuration.stunAnchor)
                Self.anchor(&b, was: before.1, pusher: &a, share: configuration.stunAnchor)
            }
        }
        let hard = TrackGeometry.smoothstep(configuration.shipSpinSoft * terminal, configuration.shipSpinHard * terminal, closing)
        // A lean passes the push across a little a tick, so the
        // one leaning moves the other gradually; a knock passes
        // it all at once and bounces. Equal masses either way:
        // each takes half, so momentum is kept.
        let leanShare = min(1, configuration.shipLeanRate / weight * configuration.stepDuration)
        let share = leanShare + (1 - leanShare) * hard
        let impulse = closing * (1 + configuration.shipRestitution * hard) / 2 * share
        if configuration.shipBrace > 0 || configuration.shipLeanBounce > 0 {
            // Whoever is burning into the other is the heavier of the two.
            func mass(_ car: CarState, toward: SIMD2<Double>) -> Double {
                guard car.thrusting else { return 1 }
                let into = max(0, cos(car.heading) * toward.x + sin(car.heading) * toward.y)
                return 1 + configuration.shipBrace * into.squareRoot()
            }
            let ma = mass(a, toward: normal), mb = mass(b, toward: -normal)
            let whole = closing * (1 + configuration.shipRestitution * hard + configuration.shipLeanBounce * (1 - hard)) * share
            a.velocity -= normal * (whole * mb / (ma + mb))
            b.velocity += normal * (whole * ma / (ma + mb))
        } else {
            a.velocity -= normal * impulse
            b.velocity += normal * impulse
        }
        // Trading paint: sliding along each other drags the two
        // together a little, without any spin.
        let tangent = SIMD2(-normal.y, normal.x)
        let slip = simd_dot(relativeVelocity, tangent)
        let drag = slip * min(0.5, configuration.shipPaintDrag / weight * configuration.stepDuration) / 2
        a.velocity -= tangent * drag
        b.velocity += tangent * drag
        // Spin by where the knock lands along each hull: off a
        // corner it turns the ship, dead on the side or square on
        // nose or tail it only pushes. Only a hard knock spins,
        // or a rear-corner one from a little lower.
        let rearSoft = configuration.shipRearSpinSoft * terminal
        let rearHard = configuration.shipRearSpinHard * terminal
        func spun(_ car: inout CarState, toward: SIMD2<Double>, push: SIMD2<Double>) {
            let nose = SIMD2(cos(car.heading), sin(car.heading))
            let lengthwise = simd_dot(toward, nose)
            let sideways = nose.x * toward.y - nose.y * toward.x
            let lever = 2 * lengthwise * abs(sideways)
            let rear = lengthwise < 0 ? TrackGeometry.smoothstep(rearSoft, rearHard, closing) : 0
            let spinShare = max(hard, rear)
            guard spinShare > 0 else { return }
            let torque = nose.x * push.y - nose.y * push.x
            let kick = configuration.shipContactSpin / weight * lever * (torque / terminal) * spinShare
            car.spin += max(-configuration.shipContactSpin, min(configuration.shipContactSpin, kick))
        }
        spun(&a, toward: touchPoint(armA, out: normal, configuration: configuration), push: -normal * impulse)
        spun(&b, toward: touchPoint(armB, out: -normal, configuration: configuration), push: normal * impulse)
    }

    static func anchor(_ car: inout CarState, was: SIMD2<Double>, pusher: inout CarState, share: Double) {
        guard car.stunSeconds > 0 else { return }
        let going = simd_length(was)
        guard going > 1e-6 else { return }
        let along = was / going
        let gain = simd_dot(car.velocity - was, along) * min(1, share)
        guard gain > 0 else { return }
        car.velocity -= along * gain
        pusher.velocity -= along * gain
    }

    /// A guest's own ship (car zero) against the field as it predicts it:
    /// pushed apart and leaned on exactly as the host's contact would, the
    /// rival moved too so a lean is not paid twice. Crash Out, damage and
    /// the touch's events stay the host's to call.
    static func predictShipContacts(_ car: inout CarState, field: inout [CarState], track: TrackGeometry, configuration: TrackConfiguration) {
        guard !car.wrecked, field.count > 1 else { return }
        for other in field.indices.dropFirst() {
            let (delta, reach, armA, armB) = hullGap(car, field[other], configuration: configuration)
            let distance = simd_length(delta)
            guard distance < reach, !field[other].wrecked,
                  track.sameFloor(car.sampleIndex, branch: car.forkBranch, field[other].sampleIndex, branch: field[other].forkBranch) else { continue }
            let normal = distance > 1e-9 ? delta / distance : SIMD2(cos(car.heading), sin(car.heading))
            let overlap = reach - distance
            car.position -= normal * (overlap / 2)
            field[other].position += normal * (overlap / 2)
            let relativeVelocity = car.velocity - field[other].velocity
            let closing = simd_dot(relativeVelocity, normal)
            guard closing > 0 else { continue }
            shipContactPush(&car, &field[other], normal: normal, relativeVelocity: relativeVelocity,
                            closing: closing, armA: armA, armB: armB, configuration: configuration)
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
