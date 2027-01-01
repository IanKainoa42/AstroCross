import Foundation
import simd

extension TrackEngine {
    mutating func integrate(car index: Int, control: PlayerInput) {
        state.cars[index].steerInput = control.torque
        let car = state.cars[index]
        let grip = Self.slip(car, track: track, configuration: configuration, deformation: state.deformation)
        var flown = Self.fly(car, control: control, configuration: configuration, wallGrip: grip)
        flown = Self.tossLandingAssist(flown, track: track, configuration: configuration)
        state.cars[index] = flown
    }

    static func wallGrip(
        _ car: CarState,
        track: TrackGeometry,
        configuration: TrackConfiguration,
        deformation: RailDeformation
    ) -> Double {
        guard car.strikeCooldown == 0 else { return 0 }
        let side: RailSide = car.railOffset >= 0 ? .left : .right
        // A rail a ride line opened never holds a ship: ride it or leave it.
        guard track.jumpZone(side, at: car.sampleIndex) == .clear, !track.rideOpens(side, at: car.sampleIndex) else { return 0 }
        let limit = track.halfWidth(side, index: car.sampleIndex, deformation: deformation)
            - hullReach(car, toward: track.samples[car.sampleIndex].normal, configuration: configuration)
        let gap = limit - abs(car.railOffset)
        let grip = 1 - TrackGeometry.smoothstep(0, configuration.shipRadius, gap)
        let b = track.berm(side, at: car.sampleIndex)
        if b > 0 {
            let holdScale = min(1, max(0, track.bermHoldScale(side, at: car.sampleIndex)))
            return grip * (1 - b + b * holdScale)
        }
        return grip
    }

    /// Where a ship sits on a hairpin's outside hill: `down` the way it
    /// pushes (+1 toward the left rail), `height` 0 at mid-lane to 1 at the
    /// outer rail, faded at the bowl's ends. Zero on the inside half.
    static func hillHeight(offset: Double, index: Int, track: TrackGeometry) -> (down: Double, height: Double) {
        let hill = track.hairpinHill[index]
        guard hill != 0, hill * offset < 0 else { return (0, 0) }
        let half = max(1e-6, offset >= 0 ? track.leftWidth[index] : track.rightWidth[index])
        let down: Double = hill > 0 ? 1 : -1
        return (down, abs(hill) * TrackGeometry.smoothstep(0.05, 0.85, abs(offset) / half))
    }

    /// Where a ship sits on a bank turn's outside bank, as `hillHeight`.
    static func bankHeight(offset: Double, index: Int, track: TrackGeometry) -> (down: Double, height: Double) {
        let bank = track.bankTurn[index]
        guard bank != 0, bank * offset < 0 else { return (0, 0) }
        let half = max(1e-6, offset >= 0 ? track.leftWidth[index] : track.rightWidth[index])
        let down: Double = bank > 0 ? 1 : -1
        return (down, abs(bank) * TrackGeometry.smoothstep(0.05, 0.85, abs(offset) / half))
    }

    /// The grip `fly` takes away: a wall's, or a hairpin hill's -- the hill
    /// is slick, so a ship on it slides wherever it is pointed (Ian,
    /// 2026-10-29: "make that side super slippery to encourage you to turn in").
    static func slip(_ car: CarState, track: TrackGeometry, configuration: TrackConfiguration, deformation: RailDeformation) -> Double {
        // On a spine's bar turning only points the nose.
        if car.grind.spine { return 1 }
        if let aboard = aboard(car, track: track) {
            return slip(aboard.car, track: aboard.road, configuration: configuration, deformation: RailDeformation(sampleCount: 0))
        }
        return max(wallGrip(car, track: track, configuration: configuration, deformation: deformation),
            hillHeight(offset: car.railOffset, index: car.sampleIndex, track: track).height)
    }

    static let reseatSpeed = 0.08

    /// Gentle mid-air nudge toward the next pocket's landing line.
    static func tossLandingAssist(_ ship: CarState, track: TrackGeometry, configuration: TrackConfiguration) -> CarState {
        var car = ship
        guard configuration.tossLandingAssist > 0, !car.wrecked, car.speed > 0.12 else { return car }
        if let aboard = aboard(car, track: track) {
            let flown = tossLandingAssist(aboard.car, track: aboard.road, configuration: configuration)
            car.velocity = flown.velocity
            car.heading = flown.heading
            return car
        }
        let placement = track.placement(of: car.position, near: car.sampleIndex, forkBranch: car.forkBranch)
        let left = track.halfWidth(.left, at: placement) - placement.offset - configuration.shipRadius
        let right = track.halfWidth(.right, at: placement) + placement.offset - configuration.shipRadius
        guard left > 0.04, right > 0.04 else { return car }
        // Thrown off a lip with a curve to fly: ride it.
        if !track.tossCurveList.isEmpty, configuration.tossCurveYaw > 0, configuration.tossCurveReach > 0 {
            let reach = configuration.tossCurveReach
            var best: (curve: TossCurve, distance: Double)?
            for curve in track.tossCurveList {
                guard car.position.x > curve.low.x - reach, car.position.x < curve.high.x + reach,
                      car.position.y > curve.low.y - reach, car.position.y < curve.high.y + reach else { continue }
                let distance = curve.nearest(to: car.position).distance
                if distance < reach, distance < (best?.distance ?? .infinity) { best = (curve, distance) }
            }
            if let best, let guided = guideThrow(car, along: best.curve, configuration: configuration) { return guided }
        }
        let reach = configuration.tossLandingAssistReach
        let count = track.samples.count
        for step in 0 ..< 28 {
            let idx = (placement.sampleIndex + step) % count
            // A ride cutout is a boost, not a guided landing.
            guard let toss = track.toss[idx], !toss.ride, toss.landing != idx else { continue }
            let target = landingTarget(
                on: track,
                pocket: TrackGeometry.RhythmPocket(rhythm: 0, pocket: 0, side: toss.landingSide, sampleIndex: toss.landing),
                side: toss.landingSide,
                configuration: configuration
            )
            let delta = target.point - car.position
            let dist = simd_length(delta)
            guard dist < reach, dist > 1e-6 else { continue }
            let dt = configuration.stepDuration
            let pull = configuration.tossLandingAssist * (1 - dist / reach)
            car.velocity += (delta / dist) * pull * dt
            var off = atan2(target.tangent.y, target.tangent.x) - car.heading
            off = atan2(sin(off), cos(off))
            car.heading += off * min(1, configuration.tossLandingYaw * dt)
            break
        }
        return car
    }

    /// Steers a thrown ship along its jump's curve: its travel turns onto
    /// the curve's tangent, bent back toward the line by how far it has
    /// strayed, at constant speed -- so a throw is a smooth arc from lip to
    /// lip, not a straight coast. Nil when the ship isn't flying this curve
    /// (off it, going the wrong way, or past its end).
    static func guideThrow(_ ship: CarState, along curve: TossCurve, configuration: TrackConfiguration) -> CarState? {
        let near = curve.nearest(to: ship.position)
        guard configuration.tossCurveYaw > 0, configuration.tossCurveReach > 0,
              near.distance < configuration.tossCurveReach, near.index < curve.landingIndex - 1 else { return nil }
        let speed = ship.speed
        guard speed > 1e-6, simd_dot(ship.velocity / speed, near.tangent) > 0.6 else { return nil }
        let dt = configuration.stepDuration
        var car = ship
        // Look a little ahead so the ship leads into the bend.
        let ahead = min(curve.landingIndex, near.index + 2)
        let line = curve.tangents[ahead]
        let off = near.point - car.position
        let want = TossCurve.unit(line + off * configuration.tossCurvePull * 0.25, fallback: line)
        let travel = atan2(car.velocity.y, car.velocity.x)
        var turn = atan2(want.y, want.x) - travel
        turn = atan2(sin(turn), cos(turn))
        // The lip's strength is how firmly it commits the ship to the arc.
        let thrown = travel + turn * min(1, configuration.tossCurveYaw * max(0.25, curve.strength) * dt)
        car.velocity = SIMD2(cos(thrown), sin(thrown)) * speed
        var yaw = thrown - car.heading
        yaw = atan2(sin(yaw), cos(yaw))
        car.heading += yaw * min(1, configuration.tossLandingYaw * dt)
        return car
    }

    /// Steering in the air (Ian 2027-01-01: "you should be able to control
    /// like your left, right, forward, and back. You just shouldn't be able to
    /// affect how long you're in the air for"). Travel swings after the nose at
    /// `airSwing` radians a second when they are square to each other; the gas
    /// pushes along the nose by `airPush` of race top speed a second, and off
    /// the gas it falls back by `airBrake`, never under `airFloor`. The height
    /// of a jump reads none of this. Measured on a 1.4 s jump: a 50 ms tap
    /// moves the landing 0.4 across, a 200 ms one 1.2 (a road is 0.9 to 1.2
    /// wide); gas against none moves it 1.5 along.
    static let airSwing = 0.5, airPush = 0.25, airBrake = 0.5, airFloor = 0.35

    static func airSteered(_ velocity: SIMD2<Double>, nose: SIMD2<Double>, burning: Bool, steering: Bool, configuration: TrackConfiguration) -> SIMD2<Double> {
        let dt = configuration.stepDuration, top = raceTop(configuration)
        var speed = simd_length(velocity)
        guard steering, speed > 1e-6 else { return velocity }
        var travel = velocity / speed
        let across = travel.x * nose.y - travel.y * nose.x
        let swing = airSwing * across * dt
        travel = SIMD2(travel.x * cos(swing) - travel.y * sin(swing), travel.x * sin(swing) + travel.y * cos(swing))
        if burning {
            let most = max(speed, top * rollCeiling)
            let pushed = travel * speed + nose * (airPush * top * dt)
            speed = simd_length(pushed)
            return speed > most ? pushed * (most / speed) : pushed
        }
        let least = min(speed, top * airFloor)
        return travel * max(least, speed - airBrake * top * dt)
    }

    static func fly(_ ship: CarState, control: PlayerInput, configuration: TrackConfiguration, wallGrip: Double = 0) -> CarState {
        let dt = configuration.stepDuration
        // In the air the nose comes round a little quicker and the edge has
        // less to bite on (Ian 2026-12-26: "a little looser than on the ground").
        let flying = ship.bermAirborne != nil || ship.jumpAir != nil
        let turnRate = configuration.torqueRate * configuration.turnBoost * (flying ? configuration.airTurn : 1)
        let wallGrip = flying ? max(wallGrip, configuration.airSlip) : wallGrip
        var car = ship
        guard !car.wrecked else {
            car.velocity = .zero
            car.spin = 0
            car.thrusting = false
            car.retroing = false
            car.counterBurnHeld = false
            car.carveEdge = 0
            return car
        }
        let power = configuration.power(of: car)
        let steer = configuration.steering(damage: car.damage)
        car.lapClock += dt
        let stunned = car.stunSeconds > 0
        let torque = stunned ? 0 : control.torque
        if stunned {
            car.heading += sin(car.lapClock * 45) * configuration.stunWobble * dt
            car.stunSeconds = max(0, car.stunSeconds - dt)
        }
        car.heading += torque * turnRate * steer * dt
        car.heading += configuration.wobble(damage: car.damage, lapClock: car.lapClock) * dt
        let tumbling = car.boltTumbleSeconds > 0
        if tumbling { car.boltTumbleSeconds = max(0, car.boltTumbleSeconds - dt) }
        if car.spin != 0 {
            car.heading += car.spin * dt
            // A bolt's tumble bleeds off slowly, so the hull keeps rolling
            // for most of the tumble instead of stopping after half a second.
            let decay = tumbling ? configuration.boltTumbleDecay : configuration.spinDecay
            car.spin *= max(0, 1 - decay * dt)
            if abs(car.spin) < 0.01 { car.spin = 0 }
        }
        let nose = SIMD2(cos(car.heading), sin(car.heading))
        let gearNumber = min(Gearbox.high, max(0, control.gear))
        if gearNumber != car.gear {
            let grade = Gearbox.grade(car, to: gearNumber, terminalSpeed: configuration.terminalSpeed * power)
            car.shift.armed = false
            car.shift.limitSeconds = 0
            if grade == .perfect { car.shift.boostSeconds = Gearbox.perfectSeconds }
        }
        car.gear = gearNumber
        let gear = Gearbox.scales(for: gearNumber)
        var acceleration = SIMD2<Double>(0, 0)
        // Over-rev stall: cuts thrust, deals escalating hull damage the longer
        // you stay stalled, and clears once you shift all the way down to 1st.
        if car.engineStalled {
            car.engineStallSeconds += dt
            if configuration.damagePerHit > 0 {
                let rate = Gearbox.stallDamageBase + Gearbox.stallDamageRamp * car.engineStallSeconds
                car.damage = min(1, car.damage + rate * dt)
            }
            if gearNumber == Gearbox.low && car.engineStallSeconds >= Gearbox.minStallSeconds {
                car.engineStalled = false
                car.engineStallSeconds = 0
                car.engineHeat = 0.25
            } else {
                car.engineHeat = max(0.4, car.engineHeat - 0.15 * dt)
            }
        }
        // Limited fuel or stalled engine cuts the burn.
        let stalled = car.engineStalled
        let burning = control.thrust && !stalled && !(configuration.limitedFuel && car.fuel <= 0)
        if configuration.thrustPressure > 0 {
            car.pressure = burning ? max(0, car.pressure - dt / TrackConfiguration.pressureSpendSeconds)
                : min(1, car.pressure + dt / TrackConfiguration.pressureFillSeconds)
        }
        let gearTopSpeed = configuration.terminalSpeed * power * gear.cruise
        if burning {
            let thrust = configuration.availableThrust(at: car.speed) * gear.thrust * power
                * (ship.grind.spine ? TrackGrind.spineThrust : 1) * (1 + configuration.thrustPressure * ship.pressure)
                * (car.shift.boostSeconds > 0 ? 1 + Gearbox.perfectThrust : 1)
            if configuration.glideEnabled {
                // In manual gears (1...4), the forward thrust tapers against
                // this gear's own speed cap; direct drive (0) uses terminalSpeed.
                let taperCap = gearNumber > 0 ? gearTopSpeed : configuration.terminalSpeed
                let fraction = min(1, car.speed / max(0.1, taperCap))
                if fraction > 0.75, car.speed > 0 {
                    let travel = car.velocity / car.speed
                    let forward = max(0, simd_dot(nose, travel))
                    acceleration -= travel * (forward * thrust * (4 * fraction - 3))
                }
            }
            acceleration += nose * thrust
        }
        car.shift.boostSeconds = max(0, car.shift.boostSeconds - dt)
        if gearNumber > 0, burning {
            let revs = Gearbox.rpm(speed: car.speed, terminalSpeed: configuration.terminalSpeed * power, gear: gearNumber, thrusting: false)
            if revs < Gearbox.armRevs { car.shift.armed = true }
            if revs >= Gearbox.redline { car.shift.limitSeconds += dt }
        }
        // Manual gearbox (gears 1...4): engine braking when above the gear's
        // speed cap (stronger in low gear, off in midair so riders can pre-shift
        // before landing), plus over-rev heat & stall in gears 1...3.
        if gearNumber > 0 {
            let speedNow = simd_length(car.velocity)
            if !flying, speedNow > gearTopSpeed {
                let excess = speedNow - gearTopSpeed
                // Downshifting off the gas brakes harder; staying pinned on the
                // limiter holds speed near the gear cap with moderate drag.
                let brakeScale = burning ? 0.55 : 1.0
                acceleration -= (car.velocity / speedNow) * (excess * gear.engineBrake * brakeScale)
            }
            if !stalled {
                let rpm = Gearbox.rpm(
                    speed: speedNow,
                    terminalSpeed: configuration.terminalSpeed * power,
                    gear: gearNumber,
                    thrusting: burning
                )
                // Gears 1...3 overheat when held pinned at redline; 4th is top gear.
                if Gearbox.stalls, gearNumber < Gearbox.high, burning, rpm >= Gearbox.redline {
                    let push = 1.0 + max(0, (rpm - Gearbox.redline) * 2.5)
                    car.engineHeat = min(1, car.engineHeat + (dt / Gearbox.overrevSeconds) * push)
                    if car.engineHeat >= 1 {
                        car.engineStalled = true
                        car.engineStallSeconds = 0
                        if configuration.damagePerHit > 0 {
                            car.damage = min(1, car.damage + Gearbox.blownDamage)
                        }
                    }
                } else if car.engineHeat > 0 {
                    car.engineHeat = max(0, car.engineHeat - Gearbox.coolRate * dt)
                }
            }
        } else if car.engineHeat > 0 {
            car.engineHeat = max(0, car.engineHeat - Gearbox.coolRate * dt)
        }
        // Counter-turn: re-arm on a forward-facing line, measure deliberate
        // steering away from travel, then grant a sustained burst once the
        // nose has been turned through at least 180 degrees.
        let travelling = simd_length(car.velocity)
        if travelling > configuration.counterBurnMinSpeed {
            let along = simd_dot(nose, car.velocity) / travelling
            if along > 0.7, !car.counterBurnArmed {
                car.counterBurnArmed = true
                car.counterTurnRadians = 0
            }
            if car.counterBurnArmed, abs(torque) > 0.001 {
                car.counterTurnRadians += torque * turnRate * steer * dt
            } else if car.counterTurnRadians != 0 {
                // Off the stick the wind-up leaks away, so a flip has to be
                // one deliberate turn, not turn banked from corners ago.
                car.counterTurnRadians *= exp(-dt / max(dt, configuration.counterTurnLeakSeconds))
                if abs(car.counterTurnRadians) < 0.01 { car.counterTurnRadians = 0 }
            }
            if car.counterBurnArmed, abs(car.counterTurnRadians) >= configuration.counterTurnRadians {
                car.counterBurnArmed = false
                car.counterTurnRadians = 0
                // The flip charges the burst; the pilot's next press fires it.
                car.counterBurnHeld = configuration.counterTurnBoostDuration > 0
            }
        }
        // A fresh press (gas down now, up last tick) spends the charge. Gas
        // already held when the flip finishes must be let go and pressed again.
        if car.counterBurnHeld, burning, !ship.thrusting {
            car.counterBurnHeld = false
            car.counterTurnBoostSeconds = configuration.counterTurnBoostDuration
        }
        if car.counterTurnBoostSeconds > 0 {
            // Catches rather than kicks: a light shove for the first instant,
            // then it builds to full over `counterBurnRamp` seconds.
            let elapsed = configuration.counterTurnBoostDuration - car.counterTurnBoostSeconds
            let ramp = min(1, 0.4 + 0.6 * max(0, elapsed) / configuration.counterBurnRamp)
            acceleration += nose * (configuration.counterBurnKick * ramp * power)
            car.counterTurnBoostSeconds = max(0, car.counterTurnBoostSeconds - dt)
        }
        let speed = simd_length(car.velocity)
        if configuration.dragRate > 0 {
            // Drag is the burn's limit, not a brake: off the gas a ship coasts
            // with no loss at all up to full-burn terminal, so lifting to throw
            // a bolt costs nothing (Ian, 2026-10-17: "zero drag" off the gas).
            // Only speed past terminal -- a kicker, a launch, a slope -- still
            // bleeds back while coasting.
            let cruise = configuration.cruiseSpeed * power * gear.cruise
            // Coasting still bleeds only past today's terminal. A taller gear
            // holds its extra speed while the burn is on; lifting does not
            // start dragging until the ship is already past full-burn terminal.
            let limit = burning ? cruise : cruise + configuration.thrustAcceleration * power / configuration.dragRate
            if speed > limit {
                acceleration -= car.velocity / speed * ((speed - limit) * configuration.dragRate)
            }
        }
        if configuration.limitedFuel {
            if burning {
                car.fuel = max(0, car.fuel - configuration.fuelBurnRate * dt)
            } else if configuration.fuelCoastRegen, !control.thrust, simd_length(car.velocity) > 0.05 {
                car.fuel = min(1, car.fuel + configuration.fuelCoastRegenRate * dt)
            }
        } else if car.fuel != 1 {
            car.fuel = 1
        }
        car.velocity += acceleration * dt
        // Limit only engine gains. A faster exit from a kicker or landing stays fast.
        let engineCeiling = gearNumber > 0 ? gearTopSpeed : configuration.terminalSpeed
        if configuration.glideEnabled, car.speed > max(speed, engineCeiling) {
            car.velocity *= max(speed, engineCeiling) / car.speed
        }
        let travelSpeed = simd_length(car.velocity)
        // Thruster-Dependent Grip (Decoupled Rotation): Drift adjustment ONLY bites if thrust is active!
        if configuration.driftGrip > 0, travelSpeed > 0.05, burning {
            let travel = atan2(car.velocity.y, car.velocity.x)
            var slip = car.heading - travel
            slip = atan2(sin(slip), cos(slip))
            if abs(slip) < .pi / 2 {
                let turning = control.torque == 0 ? slip : control.torque
                let allowance = slip * turning >= 0 ? configuration.tailSlip : configuration.noseSlip
                let excess = abs(slip) - allowance
                if excess > 0 {
                    let swing = min(excess, configuration.driftGrip * configuration.driftRate * configuration.grip(damage: car.damage) * gear.grip * dt) * (1 - min(1, wallGrip))
                    let turned = travel + (slip > 0 ? swing : -swing)
                    car.velocity = SIMD2(cos(turned), sin(turned)) * travelSpeed
                }
            }
        }
        // Snowboard-style carving: steering alone controls speed and edge.
        // Pointing along travel glides freely; turning the hull across its path
        // starts a feathery scrub that compounds as the edge packs up, and at
        // forward-angled carve lines bends the travel vector toward the nose.
        let carveSpeed = simd_length(car.velocity)
        if configuration.carveScrub > 0, carveSpeed > 0.05, ship.jumpAir == nil {
            let travelDir = car.velocity / carveSpeed
            let cross = travelDir.x * nose.y - travelDir.y * nose.x
            let along = simd_dot(nose, travelDir)
            let sideways = abs(cross)
            let gripFactor = 1 - min(1, wallGrip)
            let engagement = TrackGeometry.smoothstep(0.18, 0.95, sideways) * gripFactor

            if engagement > 0 {
                let edgeSign = cross >= 0 ? 1.0 : -1.0
                let buildRate = max(0, configuration.carveEdgeBuild)
                let target = edgeSign * engagement
                if car.carveEdge * edgeSign >= 0 {
                    let delta = target - car.carveEdge
                    if abs(target) > abs(car.carveEdge) {
                        if buildRate > 0 {
                            let step = buildRate * engagement * dt
                            car.carveEdge += delta > 0 ? min(delta, step) : max(delta, -step)
                        }
                    } else {
                        let decay = max(1.5, buildRate * 1.5) * dt
                        car.carveEdge += delta > 0 ? min(delta, decay) : max(delta, -decay)
                    }
                } else {
                    let switchRate = (buildRate * 1.5 + 1.8) * dt
                    let delta = target - car.carveEdge
                    car.carveEdge += delta > 0 ? min(delta, switchRate) : max(delta, -switchRate)
                }

                let edge = min(1, abs(car.carveEdge))
                let scrubStrength = configuration.carveScrub * engagement * (0.2 + 0.8 * edge)
                car.velocity *= max(0, 1 - scrubStrength * dt)

                let postScrubSpeed = simd_length(car.velocity)
                if edge > 0.01, postScrubSpeed > 0.05 {
                    let carveForward = TrackGeometry.smoothstep(0.05, 0.55, along)
                    if carveForward > 0 {
                        let travel = atan2(car.velocity.y, car.velocity.x)
                        var slip = car.heading - travel
                        slip = atan2(sin(slip), cos(slip))
                        let maxSwing = configuration.carveScrub * 0.75 * edge * engagement * carveForward * gear.grip * dt
                        let swing = min(abs(slip), maxSwing)
                        let turned = travel + (slip > 0 ? swing : -swing)
                        car.velocity = SIMD2(cos(turned), sin(turned)) * postScrubSpeed
                    }
                }
            } else if car.carveEdge != 0 {
                car.carveEdge *= exp(-dt / 0.35)
                if abs(car.carveEdge) < 0.005 { car.carveEdge = 0 }
            }
        } else if car.carveEdge != 0 {
            car.carveEdge = 0
        }
        // The rolling hull drags: while a bolt's tumble lasts, speed bleeds
        // off in proportion to how fast the hull is still spinning, so the
        // time lost comes from the roll itself, not a hidden timer.
        if tumbling, car.spin != 0, configuration.boltTumbleScrub > 0 {
            let rolling = min(1, abs(car.spin) / max(0.1, configuration.boltTumbleFullSpin))
            car.velocity *= max(0, 1 - configuration.boltTumbleScrub * rolling * dt)
        }
        // Off a Supercross jump only `airSteered` moves a ship: none of the
        // ground's grip, carve or drag.
        if ship.jumpAir != nil { car.velocity = airSteered(ship.velocity, nose: nose, burning: burning, steering: !stunned, configuration: configuration) }
        car.position += car.velocity * dt
        car.thrusting = burning
        car.retroing = false
        return car
    }
}
