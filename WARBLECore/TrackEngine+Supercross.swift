import Foundation
import simd

extension TrackEngine {
    /// Gravity on a Supercross jump. One figure for the whole flight (Ian
    /// 2026-12-30: "It should fly more like a projectile and less like a
    /// missile"): steering and gas move where a ship comes down
    /// (`airSteered`), never how long it is up. Sized so a 45 degree lip met at
    /// two thirds of race top speed
    /// throws a ship about as high as a berm's quarter pipe does. "Jump
    /// float" stretches it as it does a berm jump.
    public static func supercrossGravity(_ configuration: TrackConfiguration, thrusting: Bool = false) -> Double {
        let v = max(0.5, raceTop(configuration))
        return 0.5 * v * v * 1.4 / max(0.5, configuration.airHang)
    }

    /// How hard a roller's climb slows a ship and its back side drives it,
    /// and the share of race top speed the drive can carry it to.
    static let rollClimb = 0.1, rollDrive = 0.75, rollCeiling = 1.15

    /// Minimum upward speed off a mound lip to break contact with the tarmac.
    static func supercrossLaunchFloor(_ configuration: TrackConfiguration) -> Double {
        // A jump is a jump or it is nothing: under this a ship rolls over the
        // crest. Lower, every roller threw it a tenth of a hull high over and
        // over (Ian: "too much bouncing off the floor").
        0.25 * max(0.5, raceTop(configuration))
    }

    /// Steps 3D Supercross vertical mound physics for one ship. Pure and
    /// stateless with respect to non-wired fields so host and predicting guest
    /// produce bit-identical launches, arcs, and landings across reconciles.
    static func stepSupercross(
        _ car: inout CarState,
        previous ship: CarState,
        index: Int,
        placement: TrackGeometry.Placement,
        track: TrackGeometry,
        configuration: TrackConfiguration,
        phase: RacePhase,
        overVoid: Bool = false,
        events: inout [TrackEvent]
    ) {
        let dt = configuration.stepDuration
        if var callout = car.jumpCallout {
            callout.timer -= dt
            car.jumpCallout = callout.timer > 0 ? callout : nil
        }
        guard track.hasSupercrossMounds, !car.wrecked else {
            car.jumpAir = nil
            return
        }
        // Berm quarter-pipe flights own the vertical axis while active.
        if car.bermAirborne != nil {
            car.jumpAir = nil
            return
        }

        let r = configuration.shipRadius
        let total = max(track.totalLength, 1e-6)
        let currArc = placement.progress * total
        let ground = track.moundSample(atArcLength: currArc)
        let groundH = ground.height * r
        let groundSlope = ground.slope * r

        // Airborne: one ballistic arc, whatever the pads do.
        if var air = car.jumpAir {
            let g = supercrossGravity(configuration, thrusting: car.thrusting)
            air.height += (air.verticalSpeed - 0.5 * g * dt) * dt
            air.verticalSpeed -= g * dt
            air.peak = max(air.peak, air.height)

            if overVoid {
                // Out past a bare edge there is no road to come down on, and
                // no mound either: level with the road, it is over the side.
                car.jumpAir = air.height <= 0 && air.verticalSpeed <= 0 ? nil : air
                car.railContact = false
                return
            }
            if air.height <= groundH && air.verticalSpeed <= 0 {
                car.jumpAir = nil
                resolveSupercrossLanding(
                    &car,
                    air: air,
                    index: index,
                    currArc: currArc,
                    groundH: groundH,
                    groundSlope: groundSlope,
                    onPlateau: ground.onPlateau,
                    owner: ground.owner,
                    placement: placement,
                    track: track,
                    configuration: configuration,
                    events: &events
                )
            } else {
                car.jumpAir = air
                car.railContact = false
            }
            return
        }

        // Grounded on or off mounds.
        guard phase == .racing else { return }

        let vAlong = simd_dot(car.velocity, placement.tangent)
        guard vAlong > 0.08 else { return }

        // Stateless lip detection: sample the mound profile a short window
        // behind `currArc` so launch depends only on track + current position
        // (zero hidden state, 100% guest prediction parity).
        let back1 = track.moundSample(atArcLength: currArc - 0.03)
        let back2 = track.moundSample(atArcLength: currArc - 0.07)
        let back3 = track.moundSample(atArcLength: currArc - 0.11)
        let peakSlopeBehind = max(back1.slope * r, max(back2.slope * r, back3.slope * r))
        let maxHeightBehind = max(groundH, max(back1.height * r, back2.height * r))

        // Liftoff: right as we crest a takeoff lip where the slope falls off
        // sharply from the ramp just behind us.
        let crested = peakSlopeBehind > 0.16 && groundSlope < peakSlopeBehind * 0.65 && maxHeightBehind > 0.35 * r
        if crested {
            let vz = vAlong * peakSlopeBehind
            let floor = supercrossLaunchFloor(configuration)
            if vz > floor {
                let g = supercrossGravity(configuration, thrusting: car.thrusting)
                let nextH = maxHeightBehind + vz * dt - 0.5 * g * dt * dt
                if nextH > groundH + 1e-4 {
                    let owner = back1.owner >= 0 ? back1.owner : (back2.owner >= 0 ? back2.owner : ground.owner)
                    let crest = owner >= 0 && track.moundCrests.indices.contains(owner) ? track.moundCrests[owner] : nil
                    car.jumpAir = JumpAirborne(
                        height: nextH,
                        verticalSpeed: vz - g * dt,
                        peak: nextH,
                        takeoffSection: crest?.section ?? -1,
                        takeoffMound: crest?.mound ?? -1,
                        takeoffArc: currArc
                    )
                    car.railContact = false
                    return
                }
            }
        }

        // Subtle slope feel while rolling over mounds: light climb resistance
        // going up, matching momentum carry rolling down.
        // A roller pays (Ian 2026-12-30: "long rolling jumps, more like
        // motocross. And I wanted it to add to the speed"): the climb costs a
        // little, the back side gives three times as much, up to `rollCeiling`.
        if abs(groundSlope) > 0.08 {
            let top = raceTop(configuration)
            var pull = -groundSlope * (groundSlope > 0 ? rollClimb : rollDrive) * top * dt
            if pull > 0 { pull = max(0, min(pull, top * rollCeiling - vAlong)) }
            let nextAlong = vAlong + pull
            if nextAlong > 0.15 {
                car.velocity += placement.tangent * pull
            }
        }
    }

    /// Where a ship's jump comes down if its pads stay as they are: the jump
    /// it is on, or the one it is about to take. Nil with neither.
    public struct JumpLanding: Equatable, Sendable {
        public var position: SIMD2<Double>
        public var sampleIndex: Int
        public var offset: Double
        /// Off the road: with the bumpers off there, the ship goes over.
        public var out: Bool
        /// Game seconds until it touches down.
        public var seconds: Double
    }

    /// How far ahead of a lip its landing is worked out, and the longest look.
    static let landingLead = 1.6, landingTicks = 420

    /// Flown with the race's own `fly` and `stepSupercross`, so the mark and
    /// the landing cannot disagree.
    public static func jumpLanding(_ ship: CarState, track: TrackGeometry, configuration: TrackConfiguration) -> JumpLanding? {
        guard track.hasSupercrossMounds, !ship.wrecked, ship.bermAirborne == nil else { return nil }
        if ship.jumpAir == nil {
            let here = track.placement(of: ship.position, near: ship.sampleIndex).progress * track.totalLength
            guard track.moundCrests.contains(where: { crest in
                var ahead = crest.arcLength - here
                if ahead < 0 { ahead += track.totalLength }
                return ahead < landingLead
            }) else { return nil }
        }
        var car = ship, none: [TrackEvent] = [], flew = ship.jumpAir != nil
        car.spin = 0
        for tick in 1 ... landingTicks {
            car = fly(car, control: PlayerInput(tick: 0, torque: 0, thrust: ship.thrusting, gear: ship.gear), configuration: configuration)
            let placement = track.placement(of: car.position, near: car.sampleIndex)
            car.sampleIndex = placement.sampleIndex
            let side: RailSide = placement.offset >= 0 ? .left : .right
            let width = side == .left ? track.leftWidth[placement.sampleIndex] : track.rightWidth[placement.sampleIndex]
            var past = abs(placement.offset) > width
            let reach = hullReach(car, toward: placement.normal, configuration: configuration)
            if past, !(configuration.openEdges && edgeIsOpen(side, at: placement.sampleIndex, track: track)),
               !configuration.openEdges || car.jumpAir == nil || abs(placement.offset) <= width + reach {
                // Something stands on this edge: it slides along it. (Flown
                // round, from outside, it pulls nobody back: `settleOn`.)
                let outward = placement.normal * side.sign
                car.position = placement.closest + outward * (width - configuration.shipRadius)
                car.velocity -= outward * max(0, simd_dot(car.velocity, outward))
                past = false
            }
            if past, car.jumpAir == nil { return nil }
            stepSupercross(&car, previous: car, index: 0, placement: placement, track: track, configuration: configuration, phase: .racing,
                           overVoid: past, events: &none)
            if car.jumpAir != nil {
                flew = true
            } else if flew {
                return JumpLanding(position: car.position, sampleIndex: placement.sampleIndex, offset: placement.offset,
                                   out: past, seconds: Double(tick) * configuration.stepDuration)
            }
        }
        return nil
    }

    /// Scores a Supercross touchdown: clean downsides pump forward speed,
    /// casing an up-face scrubs speed + rattles, tabletops settle softly.
    /// Physics uses only wired state (`verticalSpeed`, position, velocity).
    private static func resolveSupercrossLanding(
        _ car: inout CarState,
        air: JumpAirborne,
        index: Int,
        currArc: Double,
        groundH: Double,
        groundSlope: Double,
        onPlateau: Bool,
        owner: Int,
        placement: TrackGeometry.Placement,
        track: TrackGeometry,
        configuration: TrackConfiguration,
        events: inout [TrackEvent]
    ) {
        let r = configuration.shipRadius
        let top = max(0.5, raceTop(configuration))
        let drop = abs(air.verticalSpeed)
        // Pure kinematic drop height from wired `verticalSpeed` (guest-parity safe).
        let baseG = supercrossGravity(configuration)
        let fallHeight = (drop * drop) / max(1e-6, 2 * baseG)
        let landingCrest = owner >= 0 && track.moundCrests.indices.contains(owner) ? track.moundCrests[owner] : nil

        // Cleared count is visual callout only (never changes physics).
        let cleared: Int
        if air.takeoffSection >= 0, let land = landingCrest, land.section == air.takeoffSection, land.mound >= air.takeoffMound {
            cleared = land.mound - air.takeoffMound
        } else {
            cleared = countClearedCrests(from: air.takeoffArc, to: currArc, track: track)
        }

        // 1. Clean downside landing: pump downward energy into forward speed!
        if groundSlope < -0.10 {
            let match = min(1.0, abs(groundSlope) / 0.50)
            // Coming down a back side always pays something, more from higher.
            let pump = min(0.08 * top, max(0.05 * top, drop * 0.32) * match)
            let along = max(0, simd_dot(car.velocity, placement.tangent))
            let ceiling = max(car.speed, top * rollCeiling)
            let gain = max(0, min(pump, ceiling - along))
            if gain > 0 {
                car.velocity += placement.tangent * gain
            }
            car.landingSeconds = max(car.landingSeconds, 0.48)
            if cleared >= 4 {
                car.jumpCallout = JumpCallout(kind: .monster)
            } else if cleared == 3 {
                car.jumpCallout = JumpCallout(kind: .quad)
            } else if cleared == 2 {
                car.jumpCallout = JumpCallout(kind: .triple)
            } else if cleared == 1 {
                car.jumpCallout = JumpCallout(kind: .double)
            } else if let land = landingCrest, land.plateau > 0.1 {
                car.jumpCallout = JumpCallout(kind: .tabletop)
            } else if fallHeight > 1.2 * r {
                car.jumpCallout = JumpCallout(kind: .clean)
            }
            return
        }

        // 2. Cased onto an up-face: scrub speed + rattle (no unfair instant Crash Out).
        if groundSlope > 0.12 && fallHeight > 0.35 * r {
            let steep = min(1.4, groundSlope / 0.45)
            let severity = min(1.0, (drop / max(0.25, top * 0.65)) * steep)
            // A jump goes with the slide, never against it (Ian 2026-12-30:
            // "The jump should complement the slidey smooth nature of this
            // type of race. It shouldn't be counter"): coming up short costs
            // a little speed and nothing else. No stun, no hull.
            car.velocity *= 1 - 0.08 * severity
            car.jumpCallout = JumpCallout(kind: .cased, timer: 0.95)
            events.append(.railStrike(
                car: index,
                position: car.position,
                severity: 0.45 * severity,
                angle: 0,
                impactSpeed: drop
            ))
            return
        }

        // 3. Tabletop deck: forgiving flat cushion.
        if onPlateau {
            return
        }

        // 4. Flat ground landing (overshoot past a mound or small hop).
        if fallHeight > 1.0 * r {
            let impact = min(1.0, drop / max(0.25, top * 0.85))
            car.velocity *= 1 - 0.03 * impact
            if cleared >= 3 {
                car.jumpCallout = JumpCallout(kind: .quad)
            } else if cleared == 2 {
                car.jumpCallout = JumpCallout(kind: .triple)
            } else if cleared == 1 {
                car.jumpCallout = JumpCallout(kind: .double)
            }
            // No strike: a flat landing is a thud, not a bounce off the floor.
        }
    }

    private static func countClearedCrests(from startArc: Double, to endArc: Double, track: TrackGeometry) -> Int {
        let total = track.totalLength
        guard total > 0 else { return 0 }
        var span = endArc - startArc
        if span < 0 { span += total }
        guard span > 0.15, span < min(total * 0.5, 6.0) else { return 0 }
        var count = 0
        for crest in track.moundCrests {
            var offset = crest.arcLength - startArc
            if offset < 0 { offset += total }
            if offset > 0.15 && offset < span - 0.05 {
                count += 1
            }
        }
        return count
    }
}
