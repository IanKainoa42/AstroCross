import Foundation
import simd

extension TrackEngine {
    /// Crash Out: the ship's rail hits this tick, each scored against the
    /// limit; one over it blows the ship up where it hit. A kicker's launch
    /// (angle 0) drove into nothing and never counts.
    mutating func scoreRailHits(of index: Int, in tickEvents: [TrackEvent], events: inout [TrackEvent]) {
        let hits = Self.railHits(of: state.cars[index], index: index, in: tickEvents, configuration: configuration, phase: state.phase)
        events += hits.impacts
        if let position = hits.wreckAt { wreck(index, at: position, events: &events) }
    }

    /// Crash Out's rail rule, pure, so a guest predicting its own ship
    /// (`stepShip`) wrecks where the host will: the gauge each hit scores,
    /// and where the first one over the limit blew the ship up.
    static func railHits(
        of ship: CarState,
        index: Int,
        in tickEvents: [TrackEvent],
        configuration: TrackConfiguration,
        phase: RacePhase
    ) -> (impacts: [TrackEvent], wreckAt: SIMD2<Double>?) {
        guard crashOutLive(configuration, phase: phase), ship.finishSeconds == nil else { return ([], nil) }
        var impacts: [TrackEvent] = []
        for event in tickEvents {
            guard case let .railStrike(car, position, _, angle, speed) = event, car == index, angle > 0 else { continue }
            // Only the head-on part of a hit counts: a glance, however fast,
            // scores nothing.
            let limit = configuration.crashOutWallSpeed * (ship.stunSeconds > 0 ? configuration.stunCrashScale : 1)
            let share = speed * configuration.headOn(angle) / limit
            if share >= impactShareFloor { impacts.append(.impact(car: index, share: share)) }
            if share > 1 { return (impacts, position) }
        }
        return (impacts, nil)
    }

    /// The ship as a wreck leaves it: stopped dead, nothing lit.
    static func wrecked(_ ship: CarState) -> CarState {
        var car = ship
        car.wrecked = true
        car.velocity = .zero
        car.spin = 0
        car.thrusting = false
        car.retroing = false
        car.ropeCharge = 0
        car.railContact = false
        return car
    }

    /// That ship is out: stopped where it blew up, ranked by how far it got.
    /// The pilot's race is over with it.
    mutating func wreck(_ index: Int, at position: SIMD2<Double>, events: inout [TrackEvent]) {
        let crashVelocity = state.cars[index].velocity
        state.cars[index] = Self.wrecked(state.cars[index])
        state.ropes.removeAll { rope in
            if rope.owner == index { return true }
            if case .car(let target) = rope.target, target == index { return true }
            return false
        }
        let place = state.place(of: index)
        events.append(.carWrecked(car: index, position: position, velocity: crashVelocity, place: place))
        if index == 0, state.phase == .racing {
            state.phase = .finished
            events.append(.raceFinished(place: place))
        }
    }

    /// Rails, then laps. The per-ship work is `Self.settle`, pure; this
    /// applies what that tick did to the things every ship shares -- the flag
    /// it took -- before the next ship on the grid is settled against them.
    /// Rails stay as authored and the tarmac is not carved (wire v75).
    mutating func settle(car index: Int, events: inout [TrackEvent]) {
        guard !state.cars[index].wrecked else { return }
        let settled = Self.settle(
            state.cars[index],
            index: index,
            track: track,
            configuration: configuration,
            deformation: state.deformation,
            rutMap: state.rutMap,
            phase: state.phase,
            lapsToWin: state.lapsToWin,
            elapsed: state.elapsed
        )
        events += settled.events
        if settled.finished {
            state.finishOrder.append(index)
            let place = state.finishOrder.count
            events.append(.carFinished(car: index, place: place))
            if index == 0 {
                state.phase = .finished
                events.append(.raceFinished(place: place))
            }
        }
        state.cars[index] = settled.car
        scoreRailHits(of: index, in: settled.events, events: &events)
    }

    /// A dent one ship's tick would put in a rail.
    struct RailBend: Equatable, Sendable {
        var side: RailSide
        var sampleIndex: Int
        var amount: Double
    }

    /// The wear one ship's tick would carve into the tarmac.
    struct RutWear: Equatable, Sendable {
        var sampleIndex: Int
        var normalizedOffset: Double
        var amount: Double
        /// Half the groove's width, in rut-map bins at this spot.
        var radius: Double
    }

    /// One ship after its tick against the rails, and what that tick would
    /// have done to the shared track. Nothing shared is written here: the
    /// host applies these in grid order, and a guest predicting its own
    /// ship (`ShipPredictor`) presses them into its own copy of the track
    /// until the host's copy catches up.
    struct SettledShip: Sendable {
        var car: CarState
        var events: [TrackEvent] = []
        var bend: RailBend?
        var wear: RutWear?
        /// Took the flag this tick: the host seats it in the finish order.
        var finished = false
    }

    /// One ship's tick against the rails, then its laps: a pure function of
    /// the ship, the track and the shared state as it stands, so the host
    /// and a predicting guest fly a ship by the very same arithmetic.
    static func settle(
        _ ship: CarState,
        index: Int,
        track: TrackGeometry,
        configuration: TrackConfiguration,
        deformation: RailDeformation,
        rutMap _: TrackRutMap,
        phase: RacePhase,
        lapsToWin: Int,
        elapsed: Double
    ) -> SettledShip {
        var car = ship
        var events: [TrackEvent] = []
        var finished = false
        // A berm's drive stops at a fifth over terminal speed, but a berm
        // never brakes: a ship that came in faster than that keeps what it
        // brought. With little drag a full burn runs far past terminal speed.
        var bermCap = max(configuration.terminalSpeed * (1 + configuration.bermSpeedCap), car.speed)
        var placement = track.placement(of: car.position, near: car.sampleIndex)
        let side: RailSide = placement.offset >= 0 ? .left : .right
        let width = track.halfWidth(side, at: placement, deformation: deformation)
        let limit = width - configuration.shipRadius
        cushion(&car, side: side, placement: placement, limit: limit, track: track, configuration: configuration, deformation: deformation)
        if abs(placement.offset) > limit {
            let b = track.berm(side, at: placement.sampleIndex)
            let squish = track.bermSquish(side, at: placement.sampleIndex)
            let outward = track.railOutward(side, at: placement, deformation: deformation)
            car.position = placement.closest + placement.normal * (side.sign * limit)
            var into = simd_dot(car.velocity, outward)
            // Spring is the squish, not the hold: a soft berm still throws
            // you back out even when its wall pull is capped or zero.
            if b > 0, squish > 0, into > 0 {
                let spring = min(into, squish * configuration.bermSpring)
                car.velocity += outward * spring
                into = max(0, into - spring)
            }
            if into > 0 {
                strike(
                    car: &car,
                    index: index,
                    side: side,
                    placement: placement,
                    width: width,
                    outward: outward,
                    into: into,
                    track: track,
                    configuration: configuration,
                    events: &events
                )
                // A rail face turned back against the run is a tooth: the
                // penalty for cutting in is a hard shove back off that wall.
                if !track.inHairpin[placement.sampleIndex], simd_dot(outward, placement.tangent) < -0.5 {
                    car.velocity -= placement.normal * (side.sign * configuration.toothShove * into * (1 - b))
                }
            }
            if b > 0, car.speed > bermCap { car.velocity *= bermCap / car.speed }
            // A plain rail scrapes. A berm carries.
            car.velocity *= 1 - min(1, configuration.railScrape * (1 - b) * configuration.stepDuration)
            alignAlongRail(&car, outward: outward, berm: b, configuration: configuration)
            car.railContact = true
            placement = track.placement(of: car.position, near: placement.sampleIndex)
        } else {
            car.railContact = false
        }
        if car.strikeCooldown > 0 { car.strikeCooldown -= 1 }

        // Islands are solid: round one, or bounce off it.
        for block in track.blocks where track.sameLevel(placement.sampleIndex, block.sampleIndex) {
            var gap = track.samples[placement.sampleIndex].arcLength - track.samples[block.sampleIndex].arcLength
            gap -= track.totalLength * (gap / track.totalLength).rounded()
            guard abs(gap) < block.reach + configuration.shipRadius + 0.1 else { continue }
            let closest = block.closest(to: car.position)
            let away = car.position - closest
            let distance = simd_length(away)
            let reach = block.radius + configuration.shipRadius
            guard distance < reach else { continue }
            let normal = distance > 1e-9 ? away / distance : -placement.tangent
            car.position = closest + normal * reach
            let into = -simd_dot(car.velocity, normal)
            guard into > 0 else { continue }
            let speed = max(simd_length(car.velocity), 1e-9)
            let angle = into / speed
            let headOn = configuration.headOn(angle)
            let restitution = configuration.glanceRestitution
                + (configuration.headOnRestitution - configuration.glanceRestitution) * headOn
            let kept = 1 + (configuration.headOnSpeedKept - 1) * headOn
            let across = car.velocity + normal * into
            let before = car.velocity
            car.velocity = across * kept + normal * (into * restitution)
            // A bounce that turns the travel round leaves the nose where it was:
            // no counter-burn off it. A berm ride bends it a little a tick and keeps it.
            if simd_dot(before, car.velocity) < 0 { car.counterBurnArmed = false }
            let damageFactor = TrackGeometry.smoothstep(Self.headOnDamageLow, Self.headOnDamageHigh, angle)
            car.damage = min(1, car.damage + max(0, into - Self.damageThreshold) * configuration.damagePerHit * damageFactor * Self.impactWeight(into))
            if into > Self.strikeThreshold, car.strikeCooldown == 0 {
                events.append(.railStrike(
                    car: index,
                    position: closest + normal * block.radius,
                    severity: min(1, into / 1.2) * (0.3 + 0.7 * headOn),
                    angle: angle,
                    impactSpeed: into
                ))
                car.strikeCooldown = 10
            }
            placement = track.placement(of: car.position, near: placement.sampleIndex)
        }

        // Leaving a rhythm pocket's berm throws the ship off its lip, at
        // the lip's pitch, as hard as the rhythm's toss asks, and a little
        // faster (`tossBoost`). Nothing
        // here reads the pilot, so bots and guests are thrown the same.
        // Leaving is the tick the ship comes half a hull off the rail it rode.
        // Only a ship moving off it counts: a rail that falls away into the
        // pocket under a ship flying straight has not been left.
        if let toss = track.toss(at: placement.sampleIndex), toss.side.sign * placement.offset > 0,
           -toss.side.sign * simd_dot(car.velocity, placement.normal) > 0.05 * car.speed,
           track.halfWidth(toss.side, index: ship.sampleIndex, deformation: deformation) - toss.side.sign * ship.railOffset
               < configuration.shipRadius * 1.5,
           (toss.ride
               // A cutout's exit peels so gently that the snapped reading
               // above and the interpolated one can step past the line
               // between them; read it the same way both ticks.
               ? track.halfWidth(toss.side, index: placement.sampleIndex, deformation: deformation)
               : track.halfWidth(toss.side, at: placement, deformation: deformation)) - toss.side.sign * placement.offset
               >= configuration.shipRadius * 1.5 {
            let speed = car.speed
            if (track.ride(at: placement.sampleIndex)?.hold ?? 0) > Self.rideTakesTheThrow {
                // A ride line flies the throw itself: keep the boost, not the redirect.
                car.velocity *= 1 + Self.tossBoost * toss.strength
                bermCap = max(bermCap, car.speed)
            } else if speed > 1e-6, let heading = Self.tossHeading(toss, travel: car.velocity, tangent: placement.tangent, normal: placement.normal) {
                car.velocity = heading * speed * (1 + Self.tossBoost * toss.strength)
                // Still over the berm it left: its cap must not take the boost back.
                bermCap = max(bermCap, car.speed)
            }
        }
        car.sampleIndex = placement.sampleIndex
        car.railOffset = placement.offset

        // A wall can tug a ship riding it -- a berm only up to its clamped
        // hold (min(hold, squish, holdCap), so it never really holds and
        // never more than it squishes), a plain rail harder, up to
        // `railHold` -- drawing the hull back onto itself without costing it
        // speed. The outside wall of a bend already holds a ship by the
        // turn alone, so the hold only makes up what the turn does not:
        // whatever the corner, a burn aimed off the wall harder than the
        // hold peels the ship away. A berm authored 100% hold / 0% squish
        // has no tug at all.
        let grip = wallGrip(car, track: track, configuration: configuration, deformation: deformation)
        if grip > 0 {
            let wallSide: RailSide = placement.offset >= 0 ? .left : .right
            let toward = placement.normal * wallSide.sign
            let b = track.berm(wallSide, at: placement.sampleIndex)
            let bermHoldScale = track.bermHoldScale(wallSide, at: placement.sampleIndex)
            let along = simd_dot(car.velocity, placement.tangent)
            let bend = max(0, -track.curvature[placement.sampleIndex] * wallSide.sign)
            let onHill = hillHeight(offset: placement.offset, index: placement.sampleIndex, track: track).height
            let hold = max(0, configuration.bermHold * b * bermHoldScale + configuration.railHold * (1 - b) - along * along * bend) * (1 - onHill)
            let approach = simd_dot(car.velocity, toward)
            let speed = car.speed
            if approach < Self.reseatSpeed, speed > 1e-9 {
                car.velocity += toward * min(Self.reseatSpeed - approach, hold * grip * configuration.stepDuration)
                let kept = simd_length(car.velocity)
                if kept > 1e-9 { car.velocity *= speed / kept }
            }
        }

        // Where the ship sits across the road, for the inside line.
        let halfWidth = max(1e-6, placement.offset >= 0 ? track.leftWidth[placement.sampleIndex] : track.rightWidth[placement.sampleIndex])
        let normU = max(-1.0, min(1.0, placement.offset / halfWidth))
        let dt = configuration.stepDuration

        // A gravity slope tips the road one way -- toward a rail, down the
        // road, back up it, anything between -- and everything on it slides
        // that way, pilot input or not: bots and guests alike. Not on the
        // grid, though: a ship feels no slope until it first crosses the
        // line, so a slope painted behind the start can't drag the back rows
        // off the launch -- the run to the line is a clean holeshot for all.
        let slope = track.slope(at: placement.sampleIndex)
        let slopeAlong = track.slopeAlong(at: placement.sampleIndex)
        let padPull = track.padPull(at: placement.sampleIndex, offset: placement.offset)
        // The bowl banks toward the inside of the corner, so gravity on the
        // bank guides a rider down toward the low line. This is strongest
        // high on the face and near the outside rail; the middle remains a
        // fast, comparatively flat line for riders who cut underneath.
        let wallSide: RailSide = placement.offset >= 0 ? .left : .right
        let bank = track.bermBank[placement.sampleIndex]
        let bankHalfWidth = max(1e-6, wallSide == .left ? track.leftWidth[placement.sampleIndex] : track.rightWidth[placement.sampleIndex])
        let heightOnFace = TrackGeometry.smoothstep(0.25, 0.95, abs(placement.offset) / bankHalfWidth)
        // A hairpin's outside half is a hill instead: one way only, down
        // toward the inside, steeper the higher a ship climbs.
        let hill = Self.hillHeight(offset: placement.offset, index: placement.sampleIndex, track: track)
        let bankStrength = hill.height > 0 ? 0 : -wallSide.sign * bank * heightOnFace * 1.8
        let bankPull = placement.normal * bankStrength
        let hillPull = placement.normal * (hill.down * hill.height * configuration.hairpinHillPull)
        // A bank turn's bank shoves the hull down toward the exit and spins
        // the nose up it, so a ship leaves pointed out and sliding in.
        let bankTurn = Self.bankHeight(offset: placement.offset, index: placement.sampleIndex, track: track)
        let bankTurnPull = placement.normal * (bankTurn.down * bankTurn.height * configuration.bankTurnPull)
        if slope != 0 || slopeAlong != 0 || padPull != .zero || bankPull != .zero || hillPull != .zero || bankTurnPull != .zero,
           !car.wrecked, car.lapProgress >= 0, phase == .racing || phase == .finished {
            let slopePull = placement.normal * slope
            let alongPull = placement.tangent * slopeAlong
            let totalPull = slopePull + alongPull + padPull + bankPull + hillPull + bankTurnPull
            car.velocity += totalPull * (configuration.slopePull * dt)
            if bankTurn.height > 0 {
                let nose = SIMD2(cos(car.heading), sin(car.heading))
                let up = -placement.normal * bankTurn.down
                let across = nose.x * up.y - nose.y * up.x
                car.spin += across * bankTurn.height * configuration.bankTurnSpin * dt
            }
            // A hairpin's hill is a quarter pipe: the climb it soaks comes
            // straight back as speed along the road, so a ship that rides
            // up it hot is thrown out of the bowl hot instead of stalling on
            // the wall (Ian 2026-12-03). Speed is kept, not added.
            if hill.height > 0 {
                let up = -placement.normal * hill.down
                let climb = simd_dot(car.velocity, up)
                if climb > 0 {
                    let before = simd_length_squared(car.velocity)
                    car.velocity -= up * (climb * min(1, configuration.hairpinHillDamp * hill.height * dt))
                    let along = simd_dot(car.velocity, placement.tangent)
                    let onward: SIMD2<Double> = along >= 0 ? placement.tangent : -placement.tangent
                    let carried = abs(along)
                    let lost = max(0, before - simd_length_squared(car.velocity)) * configuration.hairpinHillReturn
                    car.velocity += onward * (sqrt(carried * carried + lost) - carried)
                }
            }
            // A bank turn's bank soaks the climb, so a ship burning up it
            // slows instead of slamming the outer rail.
            if bankTurn.height > 0 {
                let up = -placement.normal * bankTurn.down
                let climb = simd_dot(car.velocity, up)
                if climb > 0 { car.velocity -= up * (climb * min(1, configuration.hairpinHillDamp * bankTurn.height * dt)) }
            }
        }

        // Center Berm Ridge: provides banking grip and drive along the inside line of corners
        // A painted one on a straight holds the middle of the road instead
        // of a corner's inside line.
        // A drawn line runs wherever it was drawn across the road: the
        // window is measured from the line, and it holds along the line.
        // Two running side by side: the one nearest the ship holds it.
        let lane = track.insideLane(near: placement.offset, at: placement.sampleIndex)
        let cb = lane?.strength ?? 0
        let lineOffset = lane?.offset ?? 0
        let drawn = lineOffset != 0
        let lineU = drawn ? max(-1.0, min(1.0, (placement.offset - lineOffset) / halfWidth)) : normU
        if cb > 0.05, !car.railContact, abs(lineU) < 0.35 {
            let curv = track.curvature[placement.sampleIndex]
            let bent = !drawn && abs(curv) > 0.08
            let isInsideLine = bent
                ? (curv > 0 && normU <= 0.08) || (curv < 0 && normU >= -0.08)
                : abs(lineU) <= 0.08
            do {
                if isInsideLine {
                    let outwardVelocity = bent ? simd_dot(car.velocity, placement.normal) * (curv > 0 ? 1.0 : -1.0) : 0
                    if outwardVelocity > 0 {
                        car.velocity -= placement.normal * (outwardVelocity * (curv > 0 ? 1.0 : -1.0) * min(1.0, cb * configuration.insideBermHold * dt))
                    }
                    let travel = atan2(car.velocity.y, car.velocity.x)
                    let lineDirection = drawn ? track.insideBermDirection(lane: lane?.lane ?? 0, at: placement.sampleIndex) : placement.tangent
                    let trackDir = atan2(lineDirection.y, lineDirection.x)
                    var error = trackDir - travel
                    error = atan2(sin(error), cos(error))
                    if abs(error) < .pi / 2 {
                        let correction = error * min(1.0, cb * configuration.insideBermSteer * dt)
                        let newTravel = travel + correction
                        let spd = simd_length(car.velocity)
                        car.velocity = SIMD2(cos(newTravel), sin(newTravel)) * spd
                    }
                    let cap = configuration.terminalSpeed * (1 + configuration.bermSpeedCap)
                    if car.speed < cap {
                        let boost = configuration.insideBermDrive * cb * configuration.thrustAcceleration * dt * 0.85
                        let newSpeed = min(cap, car.speed + boost)
                        if car.speed > 1e-6 {
                            car.velocity *= newSpeed / car.speed
                        }
                    }
                }
            }
        }

        // A ride line steers travel onto itself and along it, softly: the
        // travel turns toward the line's own direction plus a lean back
        // toward it, a share of the error a tick. Speed is never touched,
        // and a ship flying more than square off the line is let be.
        if let ride = track.ride(at: placement.sampleIndex), !car.wrecked,
           phase == .racing || phase == .finished, car.speed > 1e-6 {
            let toward = (ride.offset - placement.offset) * Self.rideSpring
            let wanted = ride.direction + placement.normal * toward
            let travel = atan2(car.velocity.y, car.velocity.x)
            var error = atan2(wanted.y, wanted.x) - travel
            error = atan2(sin(error), cos(error))
            if abs(error) < .pi / 2 {
                let turned = travel + error * min(1, ride.hold * Self.rideSteer * dt)
                car.velocity = SIMD2(cos(turned), sin(turned)) * car.speed
            }
        }

        // Laps off the distance actually flown, wrapped short, so drifting
        // back over the line unwinds progress instead of banking a lap.
        var delta = placement.progress - car.lastProgress
        if delta > 0.5 { delta -= 1 }
        if delta < -0.5 { delta += 1 }
        let wasBeforeLine = car.lapProgress < 0
        car.lapProgress += delta
        car.lastProgress = placement.progress
        if wasBeforeLine, car.lapProgress >= 0 {
            car.lapClock = 0
        }
        while car.lapProgress >= Double(car.lapsCompleted + 1) {
            car.lapsCompleted += 1
            let lapTime = car.lapClock
            // Laps the autopilot flies after the flag are not the pilot's.
            if car.finishSeconds == nil, car.bestLapSeconds.map({ lapTime < $0 }) ?? true {
                car.bestLapSeconds = lapTime
            }
            events.append(.lapCompleted(car: index, lap: car.lapsCompleted, seconds: lapTime))
            car.lapClock = 0
        }
        if car.finishSeconds == nil, car.lapsCompleted >= lapsToWin {
            car.finishSeconds = elapsed
            finished = true
        }
        if track.berm(side, at: placement.sampleIndex) > 0, car.speed > bermCap {
            car.velocity *= bermCap / car.speed
        }
        return SettledShip(car: car, events: events, finished: finished)
    }

    /// A ship on a rail has its nose drawn along it, the way it is heading,
    /// so a rail carries a glancing ship round with it instead of only
    /// scrubbing speed. A nose pointed more than square into the rail, or
    /// back against the run, is left to the pilot.
    static func alignAlongRail(_ car: inout CarState, outward: SIMD2<Double>, berm: Double, configuration: TrackConfiguration) {
        var along = SIMD2(-outward.y, outward.x)
        if simd_dot(along, car.velocity) < 0 { along = -along }
        var error = atan2(along.y, along.x) - car.heading
        error = atan2(sin(error), cos(error))
        guard abs(error) < .pi / 2 else { return }
        car.heading += error * min(1, configuration.railAlignRate * (1 - min(1, berm)) * configuration.stepDuration)
    }

    /// A ship moving into a rail. How square it hits decides everything: a
    /// glance settles onto the rail, barely bouncing, and costs no hull —
    /// rails are there to be ridden. A nose-first hit is thrown back out and
    /// hurts the hull. A kicker's ramp throws the ship off at any angle.
    ///
    /// A berm's cushion (`bermCushionDepth`, `bermCushionRate`): speed into
    /// the rail is caught before contact. A glance keeps its speed, turned
    /// along the road; a square hit is simply soaked up.
    static func cushion(
        _ car: inout CarState,
        side: RailSide,
        placement: TrackGeometry.Placement,
        limit: Double,
        track: TrackGeometry,
        configuration: TrackConfiguration,
        deformation: RailDeformation
    ) {
        let depth = configuration.bermCushionDepth
        guard depth > 0, !track.inHairpin[placement.sampleIndex] else { return }
        let b = track.berm(side, at: placement.sampleIndex)
        let gap = limit - abs(placement.offset)
        guard b > 0, gap < depth else { return }
        let outward = track.railOutward(side, at: placement, deformation: deformation)
        // A kicker ramp or tooth face ahead is left to `strike`: a rhythm
        // section must still throw, and a cushion would swallow the kick.
        let forward = simd_dot(car.velocity, placement.tangent) >= 0
        guard -simd_dot(outward, placement.tangent) * (forward ? 1 : -1) < 0.02 else { return }
        let into = simd_dot(car.velocity, outward)
        let speed = car.speed
        guard into > 0, speed > 1e-9 else { return }
        let sunk = 1 - max(0, gap) / depth
        let caught = into * min(1, configuration.bermCushionRate * b * sunk * configuration.stepDuration)
        let along = car.velocity - outward * into
        let alongSpeed = simd_length(along)
        var velocity = outward * (into - caught)
        if alongSpeed > 1e-9 {
            // Energy kept on a glance, soaked on a square hit.
            let kept = (speed * speed - (into - caught) * (into - caught)).squareRoot()
            velocity += along / alongSpeed * (alongSpeed + (kept - alongSpeed) * alongSpeed / speed)
        }
        car.velocity = velocity
    }

    /// The reflection: the velocity is split into the part into the rail
    /// (`normalPart`, along `outward`) and the part along it. The along part
    /// is kept -- all of it for a glance, `headOnSpeedKept` of it nose-first
    /// -- and the into part is thrown back out scaled by the restitution.
    static func strike(
        car: inout CarState,
        index: Int,
        side: RailSide,
        placement: TrackGeometry.Placement,
        width: Double,
        outward: SIMD2<Double>,
        into: Double,
        track: TrackGeometry,
        configuration: TrackConfiguration,
        events: inout [TrackEvent]
    ) {
        let b = track.berm(side, at: placement.sampleIndex)
        let holdScale = track.bermHoldScale(side, at: placement.sampleIndex)
        let squish = track.bermSquish(side, at: placement.sampleIndex)
        let speed = max(simd_length(car.velocity), 1e-9)
        let angle = into / speed
        let headOn = configuration.headOn(angle)
        var restitution = configuration.glanceRestitution
            + (configuration.headOnRestitution - configuration.glanceRestitution) * headOn
        // A kicker's ramp throws the ship off however gently it is taken:
        // that is the rhythm section. A tooth's face is steeper still and
        // is left to the head-on bounce and the tooth shove.
        let forward = simd_dot(car.velocity, placement.tangent) >= 0
        let ramp = -simd_dot(outward, placement.tangent) * (forward ? 1 : -1)
        let kicker = TrackGeometry.smoothstep(0.02, 0.1, ramp) * (1 - TrackGeometry.smoothstep(0.4, 0.6, ramp))
        restitution = max(restitution, configuration.kickerBounce * kicker * (1 - b))
        let grab = configuration.bermGrab * holdScale * (1 - squish * 0.75)
        restitution *= 1 - b * grab
        let kept = 1 + (configuration.headOnSpeedKept - 1) * headOn
            + (track.inHairpin[placement.sampleIndex] ? 0 : b * configuration.bermDrive * (1 - headOn))
        let normalPart = outward * into
        let before = car.velocity
        car.velocity = (car.velocity - normalPart) * kept - normalPart * restitution
        // A bounce that turns the travel round leaves the nose where it was:
        // no counter-burn off it. A berm ride bends it a little a tick and keeps it.
        if simd_dot(before, car.velocity) < 0 { car.counterBurnArmed = false }

        if forward && kicker > 0.05 && b < 0.5 {
            // Motocross rhythm section kicker: throws the ship smoothly across to the opposite rail
            let crossDir = -outward // Points inward across the track towards the opposite rail
            let currentFwdSpeed = max(0.2, simd_dot(car.velocity, placement.tangent))
            let launchSpeed = max(0.52, speed * configuration.kickerLaunch)
            let driveBoost = 1.0 + configuration.kickerDrive * kicker
            var newVel = (placement.tangent * currentFwdSpeed * driveBoost) + (crossDir * launchSpeed * kicker)
            // Like a berm, a kicker never brakes a ship that came in faster.
            let cap = max(configuration.terminalSpeed * (1 + configuration.bermSpeedCap * 1.5), speed)
            let newSpd = simd_length(newVel)
            if newSpd > cap { newVel *= cap / newSpd }
            car.velocity = newVel

            // Smoothly curve the heading along the launch trajectory
            let targetHeading = atan2(newVel.y, newVel.x)
            var hDiff = targetHeading - car.heading
            hDiff = atan2(sin(hDiff), cos(hDiff))
            car.heading += hDiff * min(1.0, 0.85 * kicker)

            // Break rail contact so the ship flies across cleanly
            car.railContact = false

            if car.strikeCooldown == 0 {
                events.append(.railStrike(
                    car: index,
                    position: placement.closest + placement.normal * (side.sign * width),
                    severity: 0.25 * kicker,
                    // A kicker throws the ship off the rail; nothing drove
                    // into it. Reporting no incidence keeps it outside the
                    // strike band, which is right -- taking a kicker is
                    // using the track, not crashing into it.
                    angle: 0,
                    impactSpeed: launchSpeed
                ))
                car.strikeCooldown = 8
            }
        }

        // Only a genuinely nose-first hit costs hull. Anything oblique enough
        // to still be called a glance dents the rail (below) but is free.
        let damageFactor = TrackGeometry.smoothstep(Self.headOnDamageLow, Self.headOnDamageHigh, angle)
        car.damage = min(1, car.damage + max(0, into - Self.damageThreshold) * configuration.damagePerHit * damageFactor * Self.impactWeight(into))

        // One report per contact, plus one per fresh kick while grinding
        // along a rail, so a rhythm section sounds like rhythm.
        if into > Self.strikeThreshold, !car.railContact || car.strikeCooldown == 0 {
            events.append(.railStrike(
                car: index,
                position: placement.closest + placement.normal * (side.sign * width),
                severity: min(1, into / 1.2) * (0.3 + 0.7 * headOn),
                angle: angle,
                impactSpeed: into
            ))
            car.strikeCooldown = 10
        }
    }
}
