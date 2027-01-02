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

    /// An open edge's rim, per second at the edge itself: how fast it soaks
    /// speed toward the edge, and how fast it drags all speed.
    static let rimClimb = 4.0, rimDrag = 1.5

    /// A bare edge: with the bumpers off a ship can go over it. Only what
    /// stands there to be used holds a ship in: a berm, a jump (ride-line
    /// cutouts too) and a bunker's teeth. Hairpin walls and bridge decks are
    /// bare like any other (Ian 2026-12-30: "I don't like how some parts have
    /// rails that keep you up and some don't, besides the berms ... and the
    /// jumps"), and so is a berm's last sliver, too thin to see. A guard rail
    /// laid in the builder holds too.
    public static func edgeIsOpen(_ side: RailSide, at index: Int, jump: TrackGeometry.JumpZone? = nil, track: TrackGeometry) -> Bool {
        track.berm(side, at: index) < 0.1
            && (jump ?? track.jumpZone(side, at: index)) == .clear
            && (side == .left ? track.toothLeft : track.toothRight)[index] == 0
            && !(side == .left ? track.guardLeft : track.guardRight)[index]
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
        car.jumpAir = nil
        car.jumpCallout = nil
        car.engineHeat = 0
        car.engineStalled = false
        car.engineStallSeconds = 0
        car.shift = ShiftState()
        return car
    }

    /// The ship as going over an open edge leaves it: out like a wreck, but
    /// adrift at the speed and turn it left with.
    static func fallen(_ ship: CarState) -> CarState {
        var car = wrecked(ship)
        car.adrift = ship.velocity
        car.spin = ship.spin
        return car
    }

    /// Whether a point is out past the road's edge: where a ship that fell
    /// was called out, and nowhere a wreck against a rail can be.
    public static func pastEdge(_ position: SIMD2<Double>, track: TrackGeometry, forkBranch: Int = 0) -> Bool {
        if forkBranch > 0, let road = track.forks.first?.road { return pastEdge(position, track: road) }
        let placement = track.placement(of: position, near: nil, forkBranch: forkBranch)
        let i = placement.sampleIndex
        return abs(placement.offset) > (placement.offset > 0 ? track.leftWidth[i] : track.rightWidth[i])
    }

    /// That ship is out: stopped where it blew up, ranked by how far it got.
    /// The pilot's race is over with it.
    /// `fell`: it went over an open edge. Nothing blows up; it drifts off at
    /// the speed and turn it left with (Ian 2026-12-28).
    mutating func wreck(_ index: Int, at position: SIMD2<Double>, fell: Bool = false, events: inout [TrackEvent]) {
        let crashVelocity = state.cars[index].velocity
        if !state.cars[index].wrecked, let touch = lastTouch[index], !state.cars[touch.by].wrecked,
           Double(Int(state.tick) - touch.tick) * configuration.stepDuration <= Self.killSeconds {
            if kills.count < state.cars.count { kills += Array(repeating: 0, count: state.cars.count - kills.count) }
            kills[touch.by] += 1
        }
        state.cars[index] = fell ? Self.fallen(state.cars[index]) : Self.wrecked(state.cars[index])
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

    /// Carries every ship that went over the edge on through the void:
    /// nothing out there slows it or turns it. The board calls this on its
    /// own frame time, not with the ticks, so the drift keeps one rate
    /// while the rest of the field is fast-forwarded to the flag and after.
    public mutating func driftFallen(_ seconds: Double) {
        for index in state.cars.indices {
            guard let drift = state.cars[index].adrift else { continue }
            state.cars[index].position += drift * seconds
            state.cars[index].heading += state.cars[index].spin * seconds
            state.cars[index].voidSeconds += seconds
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
            elapsed: state.elapsed,
            // Bots only bounce off teeth: they do not plan round them, and
            // a bite that wrecked them emptied the field on Warpular.
            teeth: index < humanSeats,
            // A bot keeps its bumpers until somebody has just touched it:
            // bots scrape rails all lap and would empty the field alone.
            edges: index < humanSeats || lastTouch[index].map { Double(Int(state.tick) - $0.tick) * configuration.stepDuration <= Self.killSeconds } ?? false
        )
        if index == 0 { lastTakeoff = settled.takeoff }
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
        if settled.fell {
            wreck(index, at: settled.car.position, fell: true, events: &events)
            return
        }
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
        var takeoff: RailSide?
        var bend: RailBend?
        var wear: RutWear?
        /// Took the flag this tick: the host seats it in the finish order.
        var finished = false
        /// Went over an open edge (`TrackConfiguration.openEdges`): out.
        var fell = false
        /// The field after this ship's contacts, when `stepShip` was asked
        /// to predict them; empty otherwise.
        var field: [CarState] = []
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
        elapsed: Double,
        teeth: Bool = true,
        edges: Bool = true
    ) -> SettledShip {
        // On road 2 of a Y it settles on that road's own lap.
        if let fork = track.forks.first, let road = fork.road {
            var chosen = ship
            takeRoad(&chosen, fork: fork, road: road, track: track)
            if let aboard = aboard(chosen, track: track) {
                var settled = settleOn(aboard.car, index: index, track: road, configuration: configuration, deformation: RailDeformation(sampleCount: 0),
                                       phase: phase, lapsToWin: lapsToWin, elapsed: elapsed, teeth: teeth, edges: edges)
                settled.car = ashore(settled.car, before: chosen, track: track, road: road, fork: fork)
                settled.bend = nil
                settled.wear = nil
                return settled
            }
            return settleOn(chosen, index: index, track: track, configuration: configuration, deformation: deformation,
                            phase: phase, lapsToWin: lapsToWin, elapsed: elapsed, teeth: teeth, edges: edges)
        }
        return settleOn(ship, index: index, track: track, configuration: configuration, deformation: deformation,
                        phase: phase, lapsToWin: lapsToWin, elapsed: elapsed, teeth: teeth, edges: edges)
    }

    private static func settleOn(
        _ ship: CarState,
        index: Int,
        track: TrackGeometry,
        configuration: TrackConfiguration,
        deformation: RailDeformation,
        phase: RacePhase,
        lapsToWin: Int,
        elapsed: Double,
        teeth: Bool,
        edges: Bool
    ) -> SettledShip {
        var car = ship
        var events: [TrackEvent] = []
        var finished = false
        var fell = false
        // Since sim 98 a rail contact never adds speed by itself (the old cap
        // sat a fifth over terminal speed, far under race speed, so it did
        // just that and cancelled Berm drive too); Berm drive and Rut drive
        // pay on top, up to a fifth over the ship's own full-burn top speed
        // (burnTopSpeed).
        var bermCap = car.speed
        updateForkBranch(&car, track: track)
        let wasFlying = car.bermAirborne != nil
        if car.landingSeconds > 0 { car.landingSeconds = max(0, car.landingSeconds - configuration.stepDuration) }
        if var air = car.bermAirborne {
            // How high this jump goes, from what it has now.
            let fall = airGravity(configuration) * lipRise
            let peak = max(0, air.height) + air.verticalSpeed * air.verticalSpeed / (2 * fall)
            let down = stepBermAirborne(&car, air: &air, track: track, configuration: configuration)
            car.bermAirborne = down ? nil : air
            // Come down past the end of the berm and there is only flat road
            // to land on: a square hit, which Crash Out scores as a wreck.
            let came = track.placement(of: car.position, near: car.sampleIndex, forkBranch: car.forkBranch).sampleIndex
            let height = peak / configuration.shipRadius
            if down, height > missedJumpHeight, !bermAhead(air.side, from: came, forward: simd_dot(car.velocity, track.samples[came].tangent) >= 0, track: track, configuration: configuration) || toothed(air.side, at: came, track: track) {
                // Not a wreck by itself (Ian 2026-12-28): hull, by how high
                // it went and how square to its travel it came down, and a
                // rattle. A little one costs next to nothing, a standard
                // overshoot 60%, a big one 75%, and from higher still it is
                // what a fall onto flat ground would be: the whole hull.
                let share = hardLanding(height)
                let smooth = car.speed > 1e-6 ? max(0, simd_dot(SIMD2(cos(car.heading), sin(car.heading)), car.velocity) / car.speed) : 1
                let hurt = share * (1 - hardLandingSmooth * smooth)
                if configuration.damagePerHit > 0 { car.damage = min(1, car.damage + hurt) }
                let rattle = min(1, hurt)
                car.stunSeconds = max(car.stunSeconds, hardLandingStun * rattle)
                car.spin += air.side.sign * hardLandingSpin * rattle
                car.velocity *= 1 - hardLandingScrub * rattle
                events.append(.railStrike(car: index, position: car.position, severity: rattle, angle: 1,
                                          impactSpeed: 0.9 * rattle * configuration.crashOutWallSpeed * configuration.stunCrashScale))
            }
            bermCap = max(bermCap, car.speed)
        }
        var placement = track.placement(of: car.position, near: car.sampleIndex, forkBranch: car.forkBranch)
        // In the air a ship may swing out past a bare edge and steer back
        // (Ian 2027-01-01): it is only out if it comes down out there. Nothing
        // pulls one back from outside by a berm or a rail it flew round.
        let edgesOff = edges && configuration.openEdges && phase == .racing && car.lapProgress >= 0
        let overVoid = edgesOff && car.jumpAir != nil && {
            let side: RailSide = placement.offset >= 0 ? .left : .right
            let edge = track.halfWidth(side, at: placement, deformation: deformation)
            let out = edge + Self.hullReach(car, toward: placement.normal, configuration: configuration)
            return abs(placement.offset) > (Self.edgeIsOpen(side, at: placement.sampleIndex, track: track) ? edge : out)
        }()
        stepSupercross(
            &car,
            previous: ship,
            index: index,
            placement: placement,
            track: track,
            configuration: configuration,
            phase: phase,
            overVoid: overVoid,
            events: &events
        )
        bermCap = max(bermCap, car.speed)
        let sxFlying = car.jumpAir != nil
        let side: RailSide = placement.offset >= 0 ? .left : .right
        let width = track.halfWidth(side, at: placement, deformation: deformation)
        // The hull is longer than it is wide: side on it runs closer to a
        // rail than nose on.
        let hullReach = Self.hullReach(car, toward: placement.normal, configuration: configuration)
        let limit = width - hullReach
        let across = width + track.halfWidth(side == .left ? .right : .left, at: placement, deformation: deformation) - 2 * hullReach
        let bowled = bowlFace(side: side, index: placement.sampleIndex, width: width, limit: limit, reach: across, track: track, configuration: configuration) != nil
        let jump = track.jumpZone(side, at: placement.sampleIndex)
        // A wide face reaches past the centreline (bermBowlWidth over 1):
        // the face a ship rides is whichever side's reaches it highest.
        if !wasFlying, !sxFlying, jump == .clear,
           let riding = ridingBowl(offset: placement.offset, index: placement.sampleIndex, track: track, configuration: configuration, width: { track.halfWidth($0, at: placement, deformation: deformation) }) {
            _ = bowl(&car, side: riding.side, placement: placement, width: riding.width, limit: riding.limit, reach: riding.reach, track: track, configuration: configuration)
        }
        let lipSkim = car.bermAirborne != nil
        // On something green: a spine's flat top, a berm's lip or its rail.
        let onSpine = !lipSkim && !sxFlying && spine(&car, placement: placement, track: track, configuration: configuration)
        let lipGap = lipSkim || sxFlying || onSpine ? nil : lipLock(car, placement: placement, side: side, limit: limit, track: track, configuration: configuration)
        // The bowl hands back on the way down what it took on the way up:
        // the berm's cap must not take that back.
        bermCap = max(bermCap, car.speed)
        if !lipSkim {
        // A berm in a rhythm pocket is where a throw comes down.
        let pocketed = bowled && throwsAhead(side: side, index: placement.sampleIndex, track: track)
        if pocketed {
            softLanding(&car, side: side, placement: placement, limit: limit, pocketed: true, track: track, configuration: configuration, deformation: deformation)
        } else if !bowled, !(teeth && configuration.toothBite > 0 && (side == .left ? track.toothLeft : track.toothRight)[placement.sampleIndex] > 0) {
            // Nothing pads a tooth.
            cushion(&car, side: side, placement: placement, limit: limit, track: track, configuration: configuration, deformation: deformation)
            softLanding(&car, side: side, placement: placement, limit: limit, track: track, configuration: configuration, deformation: deformation)
        }
        // Edge bumpers off (Ian 2026-12-28): a bare edge -- no berm, teeth,
        // jump or hairpin wall -- holds nothing back. A ship slides over it
        // and is out once its whole hull is past.
        let openEdge = edgesOff && Self.edgeIsOpen(side, at: placement.sampleIndex, jump: jump, track: track)
        // The last hull's width before an open edge is a raised rough strip
        // (Ian 2026-12-28: "some resistance instead of just slipping off"):
        // it soaks speed toward the edge like a climb and drags a little.
        if openEdge, !sxFlying, configuration.edgeRim > 0 {
            let strip = configuration.shipRadius * 2
            let share = min(1, max(0, (abs(placement.offset) - (width - strip)) / strip)) * configuration.edgeRim
            if share > 0 {
                let outward = placement.normal * side.sign
                let into = simd_dot(car.velocity, outward)
                let dt = configuration.stepDuration
                if into > 0 { car.velocity -= outward * (into * min(1, Self.rimClimb * dt * share)) }
                car.velocity *= 1 - min(1, Self.rimDrag * dt * share)
            }
        }
        if overVoid || openEdge, abs(placement.offset) > limit {
            car.railContact = false
            if !sxFlying, abs(placement.offset) > width + hullReach { fell = true }
        } else if abs(placement.offset) > limit {
            let b = track.berm(side, at: placement.sampleIndex)
            let outward = track.railOutward(side, at: placement, deformation: deformation)
            car.position = placement.closest + placement.normal * (side.sign * limit)
            let into = simd_dot(car.velocity, outward)
            if into > 0 {
                strike(
                    car: &car,
                    index: index,
                    side: side,
                    placement: placement,
                    width: width,
                    outward: outward,
                    into: into,
                    bowled: bowled,
                    track: track,
                    configuration: configuration,
                    events: &events
                )
                // A rail face turned back against the run is a tooth: the
                // penalty for cutting in is a hard shove back off that wall.
                if jump == .clear, !track.inHairpin[placement.sampleIndex], simd_dot(outward, placement.tangent) < -0.5 {
                    car.velocity -= placement.normal * (side.sign * configuration.toothShove * into * (1 - b))
                }
                // Bunker teeth hit hard and sharp (Ian 2026-12-27: "a harder,
                // sharper head-on collision ... not padded"): any face of one
                // counts as square on, at the speed the ship really met it,
                // costs hull like a nose-first hit and throws the ship back.
                if teeth, configuration.toothBite > 0, jump == .clear, into > Self.strikeThreshold,
                   (side == .left ? track.toothLeft : track.toothRight)[placement.sampleIndex] > 0.25 * configuration.shipRadius {
                    car.damage = min(1, car.damage + max(0, into - Self.damageThreshold) * configuration.damagePerHit * Self.impactWeight(into) * configuration.toothBite)
                    car.velocity -= outward * (into * Self.toothBounce)
                    events.append(.railStrike(
                        car: index,
                        position: placement.closest + placement.normal * (side.sign * width),
                        severity: min(1, into / 1.2),
                        angle: 1,
                        impactSpeed: into
                    ))
                }
            }
            if b > 0, car.speed > bermCap { car.velocity *= bermCap / car.speed }
            // A plain rail scrapes. A berm carries.
            if jump == .clear {
                car.velocity *= 1 - min(1, configuration.railScrape * (1 - b) * configuration.stepDuration)
                alignAlongRail(&car, outward: outward, berm: b, configuration: configuration)
            }
            car.railContact = true
            placement = track.placement(of: car.position, near: placement.sampleIndex, forkBranch: car.forkBranch)
        } else {
            car.railContact = false
        }
        }
        // Off the end of a rail a ship just slides on (Ian 2026-12-27: "it
        // should be a smooth transition from off the back of the rail").
        car.grind.spine = onSpine
        car.grind.active = onSpine || lipGap != nil
        car.grind.balanced = car.grind.active
        if !onSpine { car.grind.tilt = lipGap.map { -side.sign * 0.6 * $0 } ?? 0 }
        if car.grind.active, car.speed > 1e-6 {
            let top = raceTop(configuration)
            let cap = top * (onSpine ? TrackGrind.spineCeiling : TrackGrind.lipCeiling)
            let push = 1.1 * top * (onSpine ? TrackGrind.spineSpeed : TrackGrind.lipSpeed) * configuration.stepDuration
            // The current runs along the rail: it never moves a ship across it.
            let along = simd_dot(car.velocity, placement.tangent)
            if abs(along) < cap { car.velocity += placement.tangent * ((along < 0 ? -1 : 1) * min(push, cap - abs(along))) }
            bermCap = max(bermCap, car.speed)
        }
        if lipSkim {
            car.railContact = false
            // A flight hangs out over its own lip for as long as it is up.
            if car.bermAirborne?.side != side, abs(placement.offset) > limit {
                let outward = placement.normal * side.sign
                car.velocity -= outward * max(0, simd_dot(car.velocity, outward))
                car.position = placement.closest + outward * limit
                placement = track.placement(of: car.position, near: placement.sampleIndex, forkBranch: car.forkBranch)
            }
        }
        if car.strikeCooldown > 0 { car.strikeCooldown -= 1 }

        // Islands are solid: round one, or bounce off it (soaring high off a Supercross jump clears them).
        let clearsIslands = (car.jumpAir?.height ?? 0) > 2.2 * configuration.shipRadius
        for block in track.blocks where !clearsIslands && track.sameLevel(placement.sampleIndex, block.sampleIndex) {
            var gap = track.samples[placement.sampleIndex].arcLength - track.samples[block.sampleIndex].arcLength
            gap -= track.totalLength * (gap / track.totalLength).rounded()
            guard abs(gap) < block.reach + configuration.shipRadius + 0.1 else { continue }
            let closest = block.closest(to: car.position)
            let away = car.position - closest
            let distance = simd_length(away)
            let normal = distance > 1e-9 ? away / distance : -placement.tangent
            let reach = block.radius + Self.hullReach(car, toward: normal, configuration: configuration)
            guard distance < reach else { continue }
            car.position = closest + normal * reach
            let into = -simd_dot(car.velocity, normal)
            guard into > 0 else { continue }
            let speed = max(simd_length(car.velocity), 1e-9)
            let angle = into / speed
            let headOn = configuration.headOn(angle)
            let before = car.velocity
            car.velocity = Self.islandBounce(car.velocity, normal: normal, configuration: configuration)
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
            placement = track.placement(of: car.position, near: placement.sampleIndex, forkBranch: car.forkBranch)
        }

        // The jump bristles (landing brushes and the forward exit pad) repel
        // a hull near the strip, away from the rail and up to 18 degrees
        // forward, whether it is arriving or riding out. Restored from before
        // build 173 (Ian, 2026-12-23: the bristles "shouldnt slow me down but
        // help facilitate forward"). The push only ever adds velocity.
        if let lean = jump.lean, phase == .racing, !car.wrecked, car.lapProgress >= 0 {
            let gap = limit - side.sign * placement.offset
            let load = 1 - TrackGeometry.smoothstep(0, configuration.shipRadius * 0.85, gap)
            let angle = lean * .pi / 10
            let direction = placement.tangent * sin(angle) - placement.normal * (side.sign * cos(angle))
            let push = configuration.availableThrust(at: car.speed) * (0.12 + jump.drive * (0.88 + 2 * configuration.bermPocketReturn))
            car.velocity += direction * (load * push * configuration.stepDuration)
            bermCap = max(bermCap, car.speed)
        }

        // Release at loss of face contact. Use the last touching segment,
        // even when a fast tick crosses the end of the ramp. The small
        // clearance filters roundoff along a straight rail segment.
        var takeoff: RailSide?
        if track.jumpZone(side, at: ship.sampleIndex) == .pad,
           ship.railOffset * side.sign > 0, !car.railContact,
           simd_dot(car.velocity, placement.tangent) > 0,
           -side.sign * simd_dot(car.velocity, placement.normal) > 0.01 * car.speed {
            let lip = configuration.shipRadius * 1.5
            let leftPad = track.jumpZone(side, at: placement.sampleIndex) != .pad
            let before = track.previousRailGap(of: ship, side: side, deformation: deformation)
            let after = track.halfWidth(side, at: placement, deformation: deformation) - side.sign * placement.offset
            // The builder's preview starts at the takeoff. The restored
            // bristles can lift a hull a hair off the face and let it settle
            // back, so loss of contact alone marked a takeoff at the bottom
            // and the preview stopped at the next touch. Mark the lip
            // release instead, where the throw happens.
            if before < lip, after >= lip || leftPad {
                takeoff = side
            }
            // Leaving the lip, as before build 173: the tick the ship comes
            // half a hull off the rail it rode, or the tick the pad ends
            // under a ship still within half a hull and moving off it. The
            // restored bristles lift a near pass off the face before it
            // touches, so a release only at loss of contact missed it and
            // the pass left the jump without its throw.
            if before < lip, after >= lip || leftPad,
               let toss = track.toss(at: ship.sampleIndex), toss.side == side, !toss.ride,
                   let heading = Self.tossHeading(toss, travel: car.velocity, tangent: placement.tangent, normal: placement.normal) {
                    // Never turn a shallow aim back into the face and fire
                    // again. The tangent is the minimum clearance direction.
                    let outward = track.railOutward(side, at: placement, deformation: deformation)
                    let direction = simd_dot(heading, outward) > 0 ? simd_normalize(car.velocity) : heading
                    let gain = Self.tossBoost * toss.strength * (2 * configuration.bermPocketReturn)
                    car.velocity = direction * car.speed * (1 + gain)
                    bermCap = max(bermCap, car.speed)
                }
        }
        car.sampleIndex = placement.sampleIndex
        car.railOffset = placement.offset

        if !lipSkim, !car.grind.active, car.landingSeconds <= 0, let pull = railPull(car, placement: placement, track: track, configuration: configuration, deformation: deformation) {
            let speed = car.speed
            car.velocity += pull
            let kept = simd_length(car.velocity)
            if kept > 1e-9 { car.velocity *= speed / kept }
        }

        // Where the ship sits across the road, for the inside line.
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
        // A bowl (`bowl`) already pulls a ship down its face; the old bank
        // pull only stands in where the bowl is off.
        let bankStrength = hill.height > 0 || bowled ? 0 : -wallSide.sign * bank * heightOnFace * 1.8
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
            // Painted slopes and pads retain their strength relative to
            // the engine. Dedicated bank and hairpin forces stay separate.
            var paintedPull = slopePull + alongPull + padPull
            if configuration.glideEnabled {
                paintedPull *= configuration.availableThrust(at: car.speed) / TrackConfiguration.classicThrust
            }
            let totalPull = paintedPull + bankPull + hillPull + bankTurnPull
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

        // A time warp bunker is a sticky pocket: inside it a ship's speed
        // bleeds toward a crawl and its spin is soaked, however hard it
        // burns -- bots and guests alike, so it rides the same on every board.
        let warp = track.warp(at: placement.sampleIndex, offset: placement.offset)
        if warp > 0, !car.wrecked {
            Self.warpDrag(&car, warp: warp, configuration: configuration)
        }

        // The inside (cyan) berm is a cut down its line: see `rut`.
        if !lipSkim, !car.grind.active, let lane = track.insideLane(near: placement.offset, at: placement.sampleIndex) {
            rut(&car, lane: lane, placement: placement, track: track, configuration: configuration)
        } else {
            car.inRut = false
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
            // The start line is the pit: every lap flown mends the hull.
            if car.lapsCompleted < lapsToWin, car.finishSeconds == nil, configuration.lapRepair > 0 {
                car.damage = max(0, car.damage - configuration.lapRepair)
            }
            // Lap top-up: the line adds a tenth of a tank.
            if configuration.limitedFuel, configuration.fuelLapTopUp {
                car.fuel = min(1, car.fuel + configuration.fuelLapTopUpAmount)
            }
        }
        if car.finishSeconds == nil, car.lapsCompleted >= lapsToWin {
            car.finishSeconds = elapsed
            finished = true
        }
        if !lipSkim, track.berm(side, at: placement.sampleIndex) > 0, car.speed > bermCap {
            car.velocity *= bermCap / car.speed
        }
        selfRepair(&car, configuration: configuration)
        if phase == .racing, !fell { unstick(&car, track: track, configuration: configuration) }
        return SettledShip(car: car, events: events, takeoff: takeoff, finished: finished, fell: fell)
    }

    /// How far a burning ship must get, in radii, to count as moving.
    static let stuckReach = 1.0
    /// Faster than this and still going nowhere is jammed, gas or no gas.
    static let jammedSpeed = 0.5

    /// Nothing holds a ship for good (Ian 2026-12-29: "make sure a ship
    /// can't get stuck anywhere"). One that has burned for `unstickSeconds`
    /// and is still within a radius of where it began is set down on clear
    /// road beside it, nose along the lap, at rest. Off the gas the count
    /// does not run, so a pilot may sit still.
    static func unstick(_ car: inout CarState, track: TrackGeometry, configuration: TrackConfiguration) {
        guard configuration.unstickSeconds > 0, !car.wrecked, car.finishSeconds == nil, car.bermAirborne == nil, car.jumpAir == nil else { return }
        let r = configuration.shipRadius
        if simd_distance(car.position, car.stuckFrom) > stuckReach * r {
            car.stuckFrom = car.position
            car.stuckSeconds = 0
            return
        }
        // A braking bot wedged in an old fork's closing bend (b243).
        guard car.thrusting || car.speed > jammedSpeed else { return }
        car.stuckSeconds += configuration.stepDuration
        guard car.stuckSeconds >= configuration.unstickSeconds else { return }
        let i = car.sampleIndex, sample = track.samples[i]
        let left = track.leftWidth[i] - r * 1.2, right = track.rightWidth[i] - r * 1.2
        let spots = [0, 0.5 * left, -0.5 * right, 0.85 * left, -0.85 * right].map { sample.point + sample.normal * $0 }
        let clear = spots.first { spot in
            !track.blocks.contains { track.sameLevel(i, $0.sampleIndex) && simd_distance($0.closest(to: spot), spot) < $0.radius + r * 2.2 }
        }
        car.position = clear ?? spots[0]
        car.heading = atan2(sample.tangent.y, sample.tangent.x)
        car.velocity = .zero
        car.spin = 0
        car.stuckFrom = car.position
        car.stuckSeconds = 0
    }

    /// A hull that has gone `selfRepairDelay` seconds without a scratch
    /// knits back `selfRepairRate` a second. Any new damage (a hit, a rope
    /// snap) restarts the wait. Shared by the host's `settle` and a guest's
    /// `stepShip`, so both fly the same hull.
    static func selfRepair(_ car: inout CarState, configuration: TrackConfiguration) {
        if car.damage > car.damageSeen + 1e-9 { car.calmSeconds = 0 } else { car.calmSeconds += configuration.stepDuration }
        if configuration.selfRepairRate > 0, car.damage > 0, car.finishSeconds == nil,
           car.calmSeconds >= configuration.selfRepairDelay {
            car.damage = max(0, car.damage - configuration.selfRepairRate * configuration.stepDuration)
        }
        car.damageSeen = car.damage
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

    /// Where an outside berm's bowl lies across the road at a sample: its
    /// steepness, where its foot is (distance from the centreline) and how
    /// deep the face is from foot to lip. Nil where there is no bowl:
    /// no berm, hairpins (their hill), bank turns, rhythm pockets, or a
    /// slope of nothing.
    /// slope, foot (offset from the centre on this side where the face
    /// starts; negative is past the centreline), depth, berm, and the stock
    /// depth (bermBowlStockWidth of the half width) the lip's push is sized on.
    typealias BowlFace = (slope: Double, foot: Double, depth: Double, berm: Double, stock: Double, deck: Double)

    /// The widest flat top deck, in ship radii of ship-centre travel in
    /// from the rail's limit (`limit` = rail - shipRadius): at Hold 150%
    /// the deck is half a ship diameter (one ship radius) wide.
    /// Hold 100% is two thirds of that.
    public static let bermDeckMaxRadii = 1.0
    /// The Hold slider's top (`1.5` = the old widest half-ship deck).
    public static let bermDeckMaxHold = 4.5
    /// Maximum apex above the lip, measured in ship radii.
    public static let bermLipAirCap = 2.5

    /// A berm's flat top deck width at a sample, in track units of
    /// ship-centre travel in from `limit`: 0 at Hold 0; Hold 1.5 unchanged
    /// from before; higher values reach farther across for two-level decks.
    public static func bermDeckWidth(side: RailSide, index: Int, track: TrackGeometry, configuration: TrackConfiguration) -> Double {
        let hold = min(bermDeckMaxHold, track.bermDeck(side, at: index))
        let legacy = min(legacyDeckHold, hold) / legacyDeckHold
        let base = legacy * bermDeckMaxRadii * configuration.shipRadius
        guard hold > legacyDeckHold else { return base }
        let width = track.halfWidth(side, index: index)
        let across = max(configuration.shipRadius, width * 2 - 2 * configuration.shipRadius)
        let extra = (hold - legacyDeckHold) / (bermDeckMaxHold - legacyDeckHold)
        return min(width, base + extra * max(0, across - base))
    }

    private static let legacyDeckHold = TrackQuarterPipePhysics.legacyDeckHold

    static func bowlFace(
        side: RailSide,
        index: Int,
        width: Double,
        limit: Double,
        reach: Double? = nil,
        track: TrackGeometry,
        configuration: TrackConfiguration
    ) -> BowlFace? {
        let b = track.berm(side, at: index)
        guard b > 0, configuration.bermBowlSlope > 0,
              !track.inHairpin[index], track.hairpinHill[index] == 0, track.bankTurn[index] == 0,
              track.toss(at: index) == nil else { return nil }
        let slope = configuration.bermBowlSlope * track.bermSlopeScale(side, at: index)
        guard slope > 0 else { return nil }
        let share = min(TrackConfiguration.bermBowlWidthMax, max(0.2, track.bermBowlWidth(side, at: index) ?? configuration.bermBowlWidth))
        // Teeth on the far rail do not notch this face: it reaches as far
        // as it would with that rail smooth, and the teeth stand in it.
        let bite = configuration.toothBite > 0 ? (side == .left ? track.toothRight[index] : track.toothLeft[index]) : 0
        let reach = reach.map { $0 + bite }
        // Past the centreline it may reach as far as the other rail's limit.
        let across = limit + (side == .left ? track.rightWidth[index] : track.leftWidth[index]) - configuration.shipRadius + bite
        // A flared berm's face grows out of the rail toward its middle.
        var depth = max(configuration.shipRadius, min(max(limit, reach ?? across), share * width * track.bermForm(side, at: index)))
        let stock = max(configuration.shipRadius, min(limit, TrackConfiguration.bermBowlStockWidth * width))
        // A flat top deck (Hold) lies in from the rail's limit: the curved
        // face keeps its depth and shifts in by the deck's width, never
        // past where it could already reach, so it ends at the deck's
        // inner edge, `limit - deck`.
        let deck = min(bermDeckWidth(side: side, index: index, track: track, configuration: configuration), max(0, limit))
        var foot = limit - depth
        if deck > 0 {
            // Shift the curve in by the deck, but never past where the
            // face could already reach; then it runs from its foot up to
            // the deck's inner edge.
            let floor = limit - max(limit, reach ?? across)
            foot = max(floor, foot - deck)
            depth = max(1e-6, (limit - deck) - foot)
        }
        return (slope, foot, depth, min(1, b), stock, deck)
    }

    /// A cross section of the static climb. Work per unit mass is a
    /// height field whose derivative is exactly the uphill resistance.
    /// Rebound, pump and impact damping depend on the moving ship.
    public struct BowlProfile: Sendable {
        public let foot: Double
        public let depth: Double
        public let lipPull: Double
        public let exponent: Double
        public let visibleFoot: Double
        /// The flat top deck's width in from the rail's limit (0: none).
        public let deck: Double

        fileprivate static func pull(lip: Double, height: Double, exponent: Double) -> Double {
            lip * pow(height, exponent)
        }

        /// Sample a point on the face, interpolating between rail samples.
        public func surface(toward next: BowlProfile, fraction: Double, height: Double) -> (pull: Double, work: Double) {
            let h = min(1, max(0, height))
            let lip = lipPull + (next.lipPull - lipPull) * fraction
            let span = depth + (next.depth - depth) * fraction
            let force = Self.pull(lip: lip, height: h, exponent: exponent)
            return (force, force * span * h / (exponent + 1))
        }

        public func climbWork(at height: Double) -> Double {
            surface(toward: self, fraction: 0, height: height).work
        }
    }

    public static func bowlProfile(side: RailSide, index: Int, track: TrackGeometry,
                                   configuration: TrackConfiguration, deformation: RailDeformation? = nil) -> BowlProfile? {
        let other: RailSide = side == .left ? .right : .left
        let width = track.halfWidth(side, index: index, deformation: deformation)
        let opposite = track.halfWidth(other, index: index, deformation: deformation)
        let radius = configuration.shipRadius
        let reach = width + opposite - 2 * radius
        guard let face = bowlFace(side: side, index: index, width: width, limit: width - radius,
                                  reach: reach, track: track, configuration: configuration) else { return nil }
        var start = face.foot
        // Solve for equal fractional heights where two bowls meet.
        // ridingBowl picks the higher side, regardless of paint order.
        if let back = bowlFace(side: other, index: index, width: opposite, limit: opposite - radius,
                               reach: reach, track: track, configuration: configuration) {
            let split = width - radius - reach * face.depth / (face.depth + back.depth)
            start = max(start, split)
        }
        if track.jumpZone(other, at: index) != .clear { start = max(0, start) }
        return BowlProfile(foot: face.foot, depth: face.depth, lipPull: lipPull(face, configuration: configuration),
                           exponent: curve(configuration), visibleFoot: start, deck: face.deck)
    }

    /// The face a ship at this offset rides: of the two sides' faces that
    /// reach it, the one it is highest up. Nil: on neither.
    static func ridingBowl(
        offset: Double,
        index: Int,
        track: TrackGeometry,
        configuration: TrackConfiguration,
        width: (RailSide) -> Double
    ) -> (side: RailSide, width: Double, limit: Double, reach: Double, height: Double, onDeck: Bool)? {
        var best: (side: RailSide, width: Double, limit: Double, reach: Double, height: Double, onDeck: Bool)?
        for side in [RailSide.left, .right] {
            let here = width(side)
            let limit = here - configuration.shipRadius
            let reach = here + width(side == .left ? .right : .left) - 2 * configuration.shipRadius
            guard let face = bowlFace(side: side, index: index, width: here, limit: limit, reach: reach, track: track, configuration: configuration) else { continue }
            var height = (side.sign * offset - face.foot) / face.depth
            // On the flat deck the ship rides the top, level.
            let onDeck = face.deck > 0 && side.sign * offset >= limit - face.deck
            if onDeck { height = max(height, 1) }
            guard height > 0 else { continue }
            if best == nil || height > best!.height { best = (side, here, limit, reach, min(1, height), onDeck) }
        }
        return best
    }

    /// How far up its bowl a ship rides, 0 at the foot to 1 at the lip, for
    /// the renderer to lift the hull with.
    public static func bowlHeight(of car: CarState, track: TrackGeometry, configuration: TrackConfiguration) -> Double {
        return bowlSurface(of: car, track: track, configuration: configuration)?.height ?? 0
    }

    /// Use the actual face even when a wide bowl crosses the centreline.
    public static func bowlSurface(of car: CarState, track: TrackGeometry, configuration: TrackConfiguration) -> (height: Double, side: RailSide)? {
        let index = min(max(0, car.sampleIndex), track.samples.count - 1)
        let face = ridingBowl(offset: car.railOffset, index: index, track: track, configuration: configuration,
                              width: { $0 == .left ? track.leftWidth[index] : track.rightWidth[index] })
        return face.map { ($0.height, $0.side) }
    }

    /// The face's exponent: 1 is an even parabola, higher bunches the push
    /// up near the rail.
    static func curve(_ configuration: TrackConfiguration) -> Double {
        configuration.bermBowlCurve.isFinite ? min(max(configuration.bermBowlCurve, 1), 8) : 3
    }

    /// The push down the face at the lip. The work from foot to lip is
    /// slope x bowlSpeed^2 whatever the curve: a ship driving square at
    /// the face needs sqrt(2 x slope) x bowlSpeed to top it.
    /// (Since sim 98 that is at the stock depth: the push at the lip stays
    /// put and a wider face takes depth/stock times the climb.)
    static func lipPull(_ face: BowlFace, configuration: TrackConfiguration) -> Double {
        if configuration.glideEnabled {
            // A stock glide bowl takes 60% of top speed across the face
            // to crest, regardless of width. The height power below keeps
            // the foot gentle and concentrates the turn near the lip.
            let crest = 0.8 * configuration.terminalSpeed * configuration.bermBowlSpeed / TrackTuningSnapshot.defaultBermBowlSpeed
            return (curve(configuration) + 1) * face.slope / 3 * face.berm * crest * crest / (2 * face.depth)
        }
        let speed = bowlSpeed(configuration)
        return (curve(configuration) + 1) * face.slope * face.berm * speed * speed / face.stock
    }

    /// The speed the bowl is sized for: the tuning's berm speed, never under terminal.
    static func bowlSpeed(_ configuration: TrackConfiguration) -> Double {
        let design = configuration.bermBowlSpeed.isFinite ? configuration.bermBowlSpeed : 1.2
        return max(0.2, configuration.terminalSpeed, design)
    }

    // A wall holds a ship riding it -- a berm up to `bermHold`, a plain
    // rail harder, up to `railHold` -- drawing the hull back onto itself
    // without costing it speed. The outside wall of a bend already holds
    // a ship by the turn alone, so the hold only makes up what the turn
    // does not: whatever the corner, a burn aimed off the wall harder
    // than the hold peels the ship away.
    private static func railPull(_ car: CarState, placement: TrackGeometry.Placement, track: TrackGeometry,
                                 configuration: TrackConfiguration, deformation: RailDeformation) -> SIMD2<Double>? {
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
            let reseat = min(Self.reseatSpeed, abs(along) * 0.08)
            if abs(along) > 0.12, hold > 0, approach < reseat, car.speed > 1e-9 {
                return toward * min(reseat - approach, hold * grip * configuration.stepDuration)
            }
        }
        return nil
    }

    /// Available lip assistance, before speed and approach angle are known.
    public static func bermAssist(side: RailSide, index: Int, track: TrackGeometry, configuration: TrackConfiguration) -> Double {
        guard track.jumpZone(side, at: index) == .clear, !track.rideOpens(side, at: index) else { return 0 }
        return max(0, configuration.bermHold * track.berm(side, at: index) * track.bermHoldScale(side, at: index))
    }

    /// Test the displayed pose against the same pull as settle. Mere contact
    /// (or a corner pinning the ship by itself) is not active assistance.
    public static func bermPullActive(_ car: CarState, track: TrackGeometry, configuration: TrackConfiguration,
                                      deformation: RailDeformation) -> Bool {
        let side: RailSide = car.railOffset >= 0 ? .left : .right
        guard !car.wrecked, track.samples.indices.contains(car.sampleIndex),
              bermAssist(side: side, index: car.sampleIndex, track: track, configuration: configuration) > 0,
              wallGrip(car, track: track, configuration: configuration, deformation: deformation) > 0 else { return false }
        let placement = track.placement(of: car.position, near: car.sampleIndex, forkBranch: car.forkBranch)
        return railPull(car, placement: placement, track: track, configuration: configuration, deformation: deformation) != nil
    }

    /// Fraction of the climb where the cushion begins, shared with the painted ribs.
    public static func squishStart(_ configuration: TrackConfiguration) -> Double {
        1 - min(1, max(0.05, configuration.bermSquishZone))
    }

    /// How deep in the soft top of the face a ship is, 0...squish.
    static func squishDepth(height: Double, berm: Double, configuration: TrackConfiguration) -> Double {
        let squish = max(0, min(1, configuration.bermSquish.isFinite ? configuration.bermSquish : 0)) * berm
        guard squish > 0 else { return 0 }
        return squish * TrackGeometry.smoothstep(squishStart(configuration), 1, height)
    }

    /// How squashed a ship is in the soft top of its bowl, 0...1, for the
    /// renderer: deeper in the soft zone and driving harder into it, more.
    public static func bowlSquish(of car: CarState, track: TrackGeometry, configuration: TrackConfiguration, deformation: RailDeformation? = nil) -> Double {
        _ = car
        _ = track
        _ = configuration
        _ = deformation
        return 0
    }

    /// An outside berm's bowl: a smooth face rising over the last
    /// `bermBowlWidth` of the half width before the rail, gentle low down
    /// and steep near the rail (the pull down the face grows as
    /// height^`bermBowlCurve`; the top of it is soft, see `bermSquish`). Nothing scrubs: the pull only ever points back down the
    /// face, so a ship climbing it slows the way a skater climbing a bowl
    /// does and gets every bit back on the drop. Sized off terminal speed:
    /// a ship driving square at the face at terminal speed needs
    /// sqrt(2 x slope) x terminal to top it. The face also turns the ship's
    /// nose with the way it bends the travel (a banked turn), so holding
    /// the burn doesn't just swing the travel back at the wall: the nose
    /// is carried round, and a steer away from the berm takes over at once.
    /// True when it is on here.
    /// True when this berm is a rhythm pocket's: within bermPocketReach of
    /// one of its pins on this side, along the lap either way. The pocket's
    /// own shape decides, never whether its lip throws, so a pilot riding
    /// into a pocket meets the same berm with or without a toss.
    static func throwsAhead(side: RailSide, index: Int, track: TrackGeometry) -> Bool {
        guard !track.rhythmPockets.isEmpty, track.totalLength > 0 else { return false }
        let here = track.samples[index].arcLength
        for pocket in track.rhythmPockets where pocket.side == side {
            var gap = here - track.samples[pocket.sampleIndex].arcLength
            gap -= track.totalLength * (gap / track.totalLength).rounded()
            if abs(gap) <= TrackConfiguration.bermPocketReach { return true }
        }
        return false
    }

    /// A ship all the way up a berm rides its lip rail for as long as the
    /// pilot likes (Ian 2026-12-26: "you should be able to lock in if you get
    /// all the way up"). How far short of the edge it sits, 0...1 of the
    /// lock's reach; nil when it is not up there. Any lower and the face has it.
    static let lipReach = 0.35
    static func lipLock(_ car: CarState, placement: TrackGeometry.Placement, side: RailSide, limit: Double,
                        track: TrackGeometry, configuration: TrackConfiguration) -> Double? {
        let i = placement.sampleIndex
        guard !car.wrecked, car.landingSeconds <= 0, track.berm(side, at: i) >= 0.5, track.jumpZone(side, at: i) == .clear,
              configuration.bermBowlSlope > 0, !track.inHairpin[i], !throwsAhead(side: side, index: i, track: track) else { return nil }
        let gap = (limit - side.sign * placement.offset) / (lipReach * configuration.shipRadius)
        // Forward only: a rail is never ground against the lap.
        guard gap < 1, simd_dot(car.velocity, placement.tangent) > 0.7 * car.speed else { return nil }
        return max(0, gap)
    }

    static func bowl(
        _ car: inout CarState,
        side: RailSide,
        placement: TrackGeometry.Placement,
        width: Double,
        limit: Double,
        reach: Double? = nil,
        track: TrackGeometry,
        configuration: TrackConfiguration
    ) -> Bool {
        guard !car.wrecked,
              let face = bowlFace(side: side, index: placement.sampleIndex, width: width, limit: limit, reach: reach, track: track, configuration: configuration)
        else { return false }
        // On the flat top deck the face is level: no pull down, no squish,
        // so a ship that crests the curve rides flat into the corner
        // against the rail. The curve meets the deck at full lip grade.
        let wallShare = TrackQuarterPipePhysics.verticalWallShare(slopeScale: face.slope / max(configuration.bermBowlSlope, 1e-9), curveExponent: curve(configuration))
        let height = TrackQuarterPipePhysics.normalizedHeight(offset: placement.offset, sideSign: side.sign, foot: face.foot, depth: face.depth, wallShare: wallShare)
        let onDeck = face.deck > 0 && side.sign * placement.offset >= limit - face.deck
        let lip = lipPull(face, configuration: configuration)
        let down = placement.normal * -side.sign
        // Over the top (Ian 2026-12-26: "it should depend on the speed you have
        // at the lip"): the speed up the face at the edge is the whole jump.
        // Too little of it and the ship locks onto the lip rail instead
        // (`lipLock`). A rhythm pocket throws its ships itself.
        let railward = side.sign * placement.offset
        let pocketed = throwsAhead(side: side, index: placement.sampleIndex, track: track)
        if car.bermAirborne == nil, !pocketed, railward >= limit - 0.02 * configuration.shipRadius, track.berm(side, at: placement.sampleIndex) >= 0.5,
           !toothed(side, at: placement.sampleIndex, track: track), !track.rideOpens(side, at: placement.sampleIndex) {
            let outward = -simd_dot(car.velocity, down)
            if outward > jumpFloor * jumpPace(configuration) * configuration.shipRadius {
                let gravity = airGravity(configuration)
                // The wire carries heights up to one unit.
                let speed = min(outward, (2 * gravity * 0.95 / lipRise).squareRoot())
                car.bermAirborne = BermAirborne(side: side, height: max(0, railward - limit) * lipRise, verticalSpeed: speed * lipRise, faceIndex: placement.sampleIndex)
                return true
            }
        }
        // All the way up: the ship slides along the lip rail. Nothing holds
        // it there (Ian 2026-12-27: "Grind should just slide you. It should
        // never lock you in"): steer or thrust away and it comes off.
        // The face still pulls at the lip (Ian 2026-12-27: "the rail shouldn't be
        // hard to get off. It should be hard to stay on"): through a bend
        // nothing else turns a ship off the rail, and it sat pinned there.
        // Only the pull: the nose and the speed along the rail are the pilot's.
        if lipLock(car, placement: placement, side: side, limit: limit, track: track, configuration: configuration) != nil {
            let share = simd_dot(car.velocity, down) > 0 ? configuration.bermBowlReturn : 1
            car.velocity += down * (TrackQuarterPipePhysics.facePull(lip: lip, height: 1, exponent: curve(configuration), wallShare: wallShare) * share * configuration.stepDuration)
            return true
        }
        // Only the flat deck is level: still climbing the transition under a
        // Hold deck needs the face pull (Ian 2026-12-24: "can't quarter pipe").
        if onDeck, height >= 1 - 1e-6 { return true }
        guard height > 0 else { return true }
        // A ship already coming back down gets only the rebound's share of
        // the push (bermBowlReturn): the drop must not hand back more than
        // the climb took.
        let descending = simd_dot(car.velocity, down) > 0
        // A rhythm pocket's berm hands back its own share (bermPocketReturn,
        // 0.5 like build 160; 1 is build 159's pump into the jump).
        let pocket = throwsAhead(side: side, index: placement.sampleIndex, track: track)
        let rebound = !descending ? 1 : pocket ? configuration.bermPocketReturn : configuration.bermBowlReturn
        let pull = TrackQuarterPipePhysics.facePull(lip: lip, height: min(1 + wallShare, height), exponent: curve(configuration), wallShare: wallShare) * rebound
        let before = car.velocity
        let push = pull * configuration.stepDuration
        // Berm pump (bermPump, since sim 98; corners, not rhythm pockets):
        // on the way down that share of the work the face hands back goes
        // along the road instead of across it. It is paid per bit of height
        // lost (push x speed down the face), never per tick, so it is the
        // same whichever way and however long a ship rides the face, and it
        // is bounded by the climb: at most pump x rebound of what it took.
        let pump = descending && !pocket ? max(0, min(1, configuration.bermPump.isFinite ? configuration.bermPump : 0)) : 0
        car.velocity += down * (push * (1 - pump))
        let along = simd_dot(before, placement.tangent)
        if pump > 0, abs(along) > 0.05 {
            let work = pump * push * simd_dot(before, down)
            let pumped = (along * along + 2 * work).squareRoot()
            car.velocity += placement.tangent * ((along >= 0 ? pumped : -pumped) - along)
        }
        let speed = simd_length(before)
        if speed > 0.05 {
            let turned = atan2(car.velocity.y, car.velocity.x) - atan2(before.y, before.x)
            let swing = atan2(sin(turned), cos(turned))
            let most = configuration.bermBowlNoseCarry * height * configuration.stepDuration
            car.heading += max(-most, min(most, swing * 0.85))
        }
        // After the nose: the soak moves the travel, never the pilot's nose.
        // Drop soak (bermBowlCarve, 20 since sim 98; not in a rhythm
        // pocket): travel coming back down a corner's face loses that share
        // of its drop; nothing is turned along the berm. Build 160 turned the drop along the
        // berm with the speed kept, so every tick high on the face handed
        // the push down it to the ship as forward speed: up to +4.6 out of
        // one coasting berm, a different amount each berm, and a pilot
        // steering off the face was laid flat along it instead (Ian
        // 2026-12-15: "the speed changes are all random"). The bowl only
        // ever moves the ship across the road; its speed along it is the
        // pilot's.
        let falling = simd_dot(car.velocity, down)
        if car.landingSeconds > 0 {
            // Speed a landing gave back is the pilot's: nothing soaks it.
        } else if falling > 0, pocket {
            // A rhythm pocket keeps build 160's carve: the drop is turned
            // along the berm, speed kept, so a ship riding the pocket stays
            // on it to the lip and is thrown (without it most leave the
            // face early and miss the lip, as on build 159).
            let tangent = placement.tangent
            let along = simd_dot(car.velocity, tangent)
            let speedNow = simd_length(car.velocity)
            let keep = falling * (1 - min(1, TrackConfiguration.bermPocketCarve * height * configuration.stepDuration))
            let alongSpeed = (max(0, speedNow * speedNow - keep * keep)).squareRoot()
            car.velocity = tangent * (along >= 0 ? alongSpeed : -alongSpeed) + down * keep
        } else if configuration.bermBowlCarve > 0, falling > 0 {
            let keep = falling * (1 - min(1, configuration.bermBowlCarve * height * configuration.stepDuration))
            car.velocity -= down * (falling - keep)
        }
        // The face bites harder than the floor (Ian 2026-12-27: "right now you
        // can't bank off those turns"): travel is turned onto the nose, speed
        // kept, harder the higher up the face.
        let pace = simd_length(car.velocity)
        if configuration.bermFaceGrip > 0, pace > 0.05, !pocket, !car.grind.active {
            let travel = atan2(car.velocity.y, car.velocity.x)
            let slip = atan2(sin(car.heading - travel), cos(car.heading - travel))
            if abs(slip) < .pi / 2 {
                let swing = min(abs(slip), configuration.bermFaceGrip * min(1, height) * configuration.stepDuration)
                let turned = travel + (slip > 0 ? swing : -swing)
                car.velocity = SIMD2(cos(turned), sin(turned)) * pace
            }
        }
        return true
    }

    /// The inside (cyan) berm's rut. A groove `0.35` of the half width to
    /// either side of the line, deepest at the line and easing to nothing at
    /// its edges, so a ship sinks in from any angle -- crossing in from the
    /// side too -- instead of meeting a step. Inside it a damped spring
    /// settles the ship onto the line, and whatever it had across the rut
    /// turns into speed along it: the rut never takes speed, so you can pin
    /// it all the way through. The nose is drawn along the rut, and the rut
    /// adds a little drive on the line. Pointing the nose out of the groove,
    /// or moving out of it fast, lets go cleanly: that is popping out.
    /// How fast a full-strength time warp bunker bleeds off the speed
    /// above its crawl, per second.
    public static let warpBleed = 7.0
    /// The crawl a full-strength warp drags a ship down to, a share of
    /// terminal speed; weaker warps let more through.
    public static let warpCrawl = 0.22

    /// A time warp bunker's drag, `warp` 0...1 deep in it.
    static func warpDrag(_ car: inout CarState, warp: Double, configuration: TrackConfiguration) {
        let dt = configuration.stepDuration
        let strength = min(1, max(0, warp))
        let speed = car.speed
        let crawl = max(0.05, configuration.terminalSpeed) * (1 - (1 - warpCrawl) * strength)
        if speed > crawl, speed > 1e-9 {
            let kept = speed - (speed - crawl) * min(1, warpBleed * strength * dt)
            car.velocity *= kept / speed
        }
        car.spin *= 1 - min(1, 4 * strength * dt)
    }

    /// Where on the hull a cut grabs, ahead of its middle, in ship radii.
    static let rutGrab = 1.15
    /// How near the line the nose has to come to be caught, in ship radii.
    /// Not the cut's own width: a racing ship steps over that in a tick.
    static let rutCatch = 0.5
    /// How far a full bend swings the tail out (radians), and how fast.
    static let rutSlide = 0.49, rutSwing = 3.7
    /// The speed it adds, as a share of full-burn top speed a second, and how
    /// far past that top speed it may carry a ship.
    static let rutSpeed = 0.65, rutCeiling = 1.08
    /// A clean slide (nose where the cut wants it) may carry this far past top speed.
    static let rutCleanCeiling = 1.18
    /// How far the nose may sit off the cut's own lean before it pops out (radians).
    static let rutLoose = 0.5

    /// The inside (cyan) berm: a thin cut in the road that takes the ship by
    /// the nose and lets the tail slide out (Ian 2026-12-26: "when it grabs
    /// the nose, it should let the tail slide out"). The nose stays exactly on
    /// the line, the hull swings behind it toward the outside of the bend, and
    /// no speed is lost. Steering the nose well off the line pops it out.
    static func rut(
        _ car: inout CarState,
        lane: (lane: Int, strength: Double, offset: Double),
        placement: TrackGeometry.Placement,
        track: TrackGeometry,
        configuration: TrackConfiguration
    ) {
        let caught = car.inRut
        car.inRut = false
        guard !car.wrecked, car.speed > 1e-6, configuration.insideBermHold > 0 else { return }
        let dt = configuration.stepDuration, radius = configuration.shipRadius, i = placement.sampleIndex
        var line = track.insideBermDirection(lane: lane.lane, at: i)
        // Ridden either way: the cut runs the way the ship does.
        let way = simd_dot(car.velocity, line) < 0 ? -1.0 : 1.0
        line *= way
        func turned(_ angle: Double) -> Double { atan2(sin(angle), cos(angle)) }
        let runs = atan2(line.y, line.x)
        var lean = turned(car.heading - runs)
        let bend = track.curvature[i] * way
        let slide = (bend < 0 ? -1 : 1) * rutSlide * min(1.3, abs(bend) / 0.8)
        let nose = SIMD2(cos(car.heading), sin(car.heading))
        // The road is a curve: read the nose's place abreast of the ship.
        let across = placement.offset + simd_dot(nose, placement.normal) * rutGrab * radius - lane.offset
        if caught {
            // Easy to leave (Ian 2026-12-28: "the ruts grab too hard"): a nose
            // well off the line, or travel going across it, pops the ship out.
            guard abs(lean - slide) < rutLoose, abs(across) < 2 * radius,
                  abs(simd_dot(car.velocity, placement.normal) - simd_dot(line, placement.normal) * car.speed) < 0.3 * car.speed else { return }
        } else {
            let step = simd_dot(car.velocity, placement.normal) * dt
            let crossed = across * (across - step) <= 0
            guard abs(lean) < 0.6, crossed || abs(across) < rutCatch * radius,
                  simd_dot(car.velocity, line) > 0.7 * car.speed else { return }
        }
        car.inRut = true
        // Hands off, the tail finds its slide. A pilot steering turns the hull
        // about its nose.
        if abs(car.steerInput) < 0.1 {
            let rate = rutSwing * max(0, configuration.insideBermSteer) / 7
            lean += (slide - lean) * min(1, rate * dt)
            car.heading = turned(runs + lean)
        }
        let held = SIMD2(cos(car.heading), sin(car.heading))
        let off = placement.offset + simd_dot(held, placement.normal) * rutGrab * radius - lane.offset
        car.position -= placement.normal * (off * min(1, 18 * dt))
        // Everything it had goes along the cut, and a little more.
        // The cleaner the slide (nose where the cut wants it), the more it
        // pays: a sloppy ride gets the old lift, a clean one the full boost.
        let clean = max(0, 1 - abs(lean - slide) / rutLoose)
        let speed = car.speed, cap = raceTop(configuration) * (rutCeiling + (rutCleanCeiling - rutCeiling) * clean)
        let gain = 1.1 * rutSpeed * (0.6 + clean) * raceTop(configuration) * max(0, configuration.insideBermDrive) / 0.22 * dt
        // Travel is eased onto the cut, not snapped: momentum across it is
        // what pops a ship out.
        let aimed = line * speed
        let eased = car.velocity + (aimed - car.velocity) * min(1, 12 * dt)
        let going = simd_length(eased)
        car.velocity = going > 1e-9 ? eased / going * max(speed, min(cap, speed + gain)) : aimed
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

    /// How far off a jump's wall a thrown ship starts to settle, in ship
    /// radii, the drop it still touches down with, and the most its drop is
    /// slowed (units a second, a second): a harder one still lands hard.
    static let landingDepth = 4.0
    static let landingTouch = 0.12
    static let landingBrake = 9.0
    /// The share of its speed a ship crosses the road with to count as
    /// coming down, not taking off, on a pocket's launch side.
    static let landingCross = 0.2

    /// A thrown ship settles onto the wall it lands on (Ian 2026-12-26, on the
    /// jump pads: "a lot is jagged"). The throw off the lip was never the
    /// jolt; the far wall was, turning the ship 20 to 50 degrees in one tick.
    /// The drop is now slowed evenly over the last of the gap and what a
    /// glance loses goes on along the wall, as a berm's cushion does.
    static func softLanding(
        _ car: inout CarState,
        side: RailSide,
        placement: TrackGeometry.Placement,
        limit: Double,
        pocketed: Bool = false,
        track: TrackGeometry,
        configuration: TrackConfiguration,
        deformation: RailDeformation
    ) {
        // A pocket's launch side is also where most throws come down. A ship
        // taking off runs along the road and needs the wall to throw it; one
        // coming down is crossing the road. A ride line's cutout always throws.
        let zone = track.jumpZone(side, at: placement.sampleIndex)
        guard !car.wrecked, pocketed || zone != .clear, !track.rideOpens(side, at: placement.sampleIndex) else { return }
        if pocketed || zone == .pad, simd_dot(car.velocity, placement.normal) * side.sign < landingCross * car.speed { return }
        let gap = limit - abs(placement.offset), radius = configuration.shipRadius
        guard gap > 0.02 * radius, gap < landingDepth * radius, simd_dot(car.velocity, placement.tangent) > 0 else { return }
        let outward = track.railOutward(side, at: placement, deformation: deformation)
        let into = simd_dot(car.velocity, outward), speed = car.speed
        guard into > landingTouch, speed > 1e-9 else { return }
        let brake = min(landingBrake, (into * into - landingTouch * landingTouch) / (2 * gap))
        let left = max(landingTouch, into - brake * configuration.stepDuration)
        let along = car.velocity - outward * into, alongSpeed = simd_length(along)
        guard alongSpeed > 1e-9 else { car.velocity = outward * left; return }
        let kept = (speed * speed - left * left).squareRoot()
        car.velocity = outward * left + along / alongSpeed * (alongSpeed + (kept - alongSpeed) * alongSpeed / speed)
    }

    /// A ship meeting an island's surface (normal pointing out of it): the
    /// part along the surface is kept as a rail keeps it (headOnSpeedKept
    /// nose-first), the part into it bounces back by the rail restitution,
    /// less the impact soak (Ian, 2026-12-15: "the islands should also be
    /// squishier"): a hard square hit soaks up to impactSoak of it, never all.
    public static func islandBounce(_ velocity: SIMD2<Double>, normal: SIMD2<Double>, configuration: TrackConfiguration) -> SIMD2<Double> {
        let into = -simd_dot(velocity, normal)
        guard into > 0 else { return velocity }
        let speed = max(simd_length(velocity), 1e-9)
        let angle = into / speed
        let headOn = configuration.headOn(angle)
        let restitution = (configuration.glanceRestitution
            + (configuration.headOnRestitution - configuration.glanceRestitution) * headOn)
            * (1 - impactSoak(into: into, sine: angle, configuration: configuration))
        let kept = 1 + (configuration.headOnSpeedKept - 1) * headOn
        let across = velocity + normal * into
        return across * kept + normal * (into * restitution)
    }

    /// The share of a hit's speed into the wall that is soaked, 0 up to
    /// impactSoak: smoothstep from impactSoft to impactHard on the speed
    /// in, times smoothstep(0.1, 0.9) on how square it is (the sine of the
    /// hit's angle). Never all of it: impactSoak is held under 0.9.
    public static func impactSoak(into: Double, sine: Double, configuration: TrackConfiguration) -> Double {
        let most = configuration.impactSoak.isFinite ? max(0, min(0.9, configuration.impactSoak)) : 0
        guard most > 0, into > 0 else { return 0 }
        let soft = configuration.impactSoft.isFinite ? max(0, configuration.impactSoft) : 0.6
        let hard = max(soft + 0.05, configuration.impactHard.isFinite ? configuration.impactHard : 3)
        return most * TrackGeometry.smoothstep(soft, hard, into) * TrackGeometry.smoothstep(0.1, 0.9, sine)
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
        bowled: Bool = false,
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
        let kicker = track.jumpZone(side, at: placement.sampleIndex) == .clear ? TrackGeometry.smoothstep(0.02, 0.1, ramp) * (1 - TrackGeometry.smoothstep(0.4, 0.6, ramp)) : 0
        restitution = max(restitution, configuration.kickerBounce * kicker * (1 - b))
        // Impact soak: a hard, square hit soaks part of what it drove in.
        let soak = impactSoak(into: into, sine: angle, configuration: configuration)
        restitution *= 1 - soak
        // A jump face absorbs the normal component instead of bouncing
        // the hull off at first contact. The tangent carries it up until
        // the wall rolls away. Keep normal impact damage on hard entries.
        if forward && track.jumpZone(side, at: placement.sampleIndex) == .pad {
            restitution = 0
        }
        let grab = configuration.bermGrab * holdScale * (1 - squish * 0.75)
        restitution *= 1 - b * grab
        // Squish is dirt-berm spring back onto the track (-outward), independent
        // of hold: stuffing into a squishy berm pushes you cleanly back into the
        // lane instead of gluing you to the rail.
        // Topping a bowl's lip is no wall: nothing bounces back off it, and
        // the speed that carried the ship up goes on along the berm.
        if bowled { restitution *= 1 - min(1, b) }
        var kept = 1 + (configuration.headOnSpeedKept - 1) * headOn
        let normalPart = outward * into
        if bowled {
            let alongSpeed = simd_length(car.velocity - normalPart)
            if alongSpeed > 1e-6 {
                let carried = (alongSpeed * alongSpeed + into * into * configuration.bermBowlLipCarry * min(1, b)).squareRoot()
                kept = max(kept, carried / alongSpeed)
            }
        }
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
            // A jump face soaks a hard square hit like any wall: the throw
            // back across is what is left of it.
            var newVel = (placement.tangent * currentFwdSpeed * driveBoost) + (crossDir * launchSpeed * kicker * (1 - soak))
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
        // A ship riding a berm's lip rail is on it, not hitting it.
        let riding = b > 0.5 && (car.railContact || car.grind.active)
        if into > Self.strikeThreshold, !riding, !car.railContact || car.strikeCooldown == 0 {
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

    /// A berm's lip stands at 45 degrees (55 until sim 135, Ian 2026-12-27:
    /// "lower the berm angle 10 degrees"): what a flight rises for each unit it
    /// goes out over the edge.
    public static let lipRise = 1.0
    /// How much harder a tooth throws a ship back than a plain rail's bounce,
    /// as a share of the speed it came in with.
    static let toothBounce = 0.5
    /// A berm thinner than this has run out: no lip, no rail, nothing to land on.
    public static let bermEnd = 0.35
    /// Whether a flight coming down there has a berm to land on: one under
    /// it, or the next one's way in just ahead (Ian 2026-12-27: "you should be
    /// able to jump from berm to berm, even if they're not connected").
    static let landingLook = 5.0
    static func bermAhead(_ side: RailSide, from index: Int, forward: Bool, track: TrackGeometry, configuration: TrackConfiguration) -> Bool {
        let count = track.samples.count, reach = landingLook * configuration.shipRadius
        var i = index, gone = 0.0
        while gone <= reach {
            if track.berm(side, at: i) >= bermEnd { return true }
            let next = ((i + (forward ? 1 : -1)) % count + count) % count
            var step = abs(track.samples[next].arcLength - track.samples[i].arcLength)
            if step > track.totalLength / 2 { step = track.totalLength - step }
            gone += max(step, 1e-6)
            i = next
        }
        return false
    }
    /// Whether that rail carries bunker teeth there: no jump leaves from
    /// teeth, and one that comes down on them has missed its landing. Only
    /// teeth that were really laid count: a berm on the same rail takes its
    /// teeth away (Genesis piece 19), and a landing there was a hit on nothing.
    static func toothed(_ side: RailSide, at index: Int, track: TrackGeometry) -> Bool {
        let along = track.samples[index].arcLength
        for (piece, span) in zip(track.blueprint.pieces, track.pieceSpans) where span.contains(along) {
            guard case let .teeth(on, spacing, _) = piece.warble, on == side else { continue }
            let laid = side == .left ? track.toothLeft : track.toothRight
            return track.samples.indices.contains { laid[$0] != 0 && span.contains(track.samples[$0].arcLength) && abs(track.samples[$0].arcLength - along) <= spacing }
        }
        return false
    }
    /// The smallest jump, in ship radii of height, that can miss its landing.
    static let missedJumpHeight = 0.6
    /// Hull a missed landing costs by how high the jump went, in radii:
    /// a standard overshoot 60%, a big one 75%, and past that it climbs to
    /// more than a whole hull.
    static let hardLandingCurve: [(height: Double, hull: Double)] = [(0.6, 0), (1.5, 0.6), (3, 0.75), (5, 1.25)]
    static func hardLanding(_ height: Double) -> Double {
        guard let last = hardLandingCurve.last, height < last.height else { return hardLandingCurve.last?.hull ?? 0 }
        for (low, high) in zip(hardLandingCurve, hardLandingCurve.dropFirst()) where height < high.height {
            return low.hull + (high.hull - low.hull) * max(0, (height - low.height) / (high.height - low.height))
        }
        return 0
    }
    /// The share a nose-first landing saves, and the rattle: seconds
    /// without steering, the swing, the speed lost.
    static let hardLandingSmooth = 0.2
    static let hardLandingStun = 1.0
    static let hardLandingSpin = 8.0
    static let hardLandingScrub = 0.35
    /// The slowest climb over the edge that is a jump and not a landing on the
    /// lip rail, in ship radii a second at Float's pace. A third of top
    /// speed still left at the edge: a jump is meant (Ian 2026-12-26: "I'm
    /// trying to ride high underneath the rail, but I just take off").
    static let jumpFloor = 6.0
    /// How fast a ship really races. Classic never gets near its full-burn top
    /// speed: a lap's median is about two thirds of it.
    static func raceTop(_ configuration: TrackConfiguration) -> Double {
        configuration.burnTopSpeed * (configuration.glideEnabled ? 1 : 0.7)
    }

    /// Faster flight modes keep the same shape of jump: everything about it is
    /// measured against the ship's own top speed (Float's, 1.2, is 1).
    static func jumpPace(_ configuration: TrackConfiguration) -> Double {
        raceTop(configuration) / 1.2
    }

    /// The pull back along the lip's line, as seen from above. "Jump float"
    /// stretches the hang: 2 is stock.
    public static func airGravity(_ configuration: TrackConfiguration) -> Double {
        22 * configuration.shipRadius * jumpPace(configuration) * 2 / max(0.5, configuration.airHang)
    }

    /// The most a landing may leave a ship with, over its own top speed.
    static let landingCeiling = 1.05
    /// How long what a landing gave back is safe from the face's soak.
    static let landingGrace = 0.35

    /// One tick of a jump (Ian 2026-12-26: "as if they were driving on an
    /// invisible extension of that jump"). The ship runs up a straight line
    /// carried on from the lip and back down it, following the bend of the
    /// berm, and nothing but its speed at the lip and gravity says how far.
    /// The nose is the pilot's. True once it is back at the lip, with its
    /// takeoff speed handed back along the nose.
    @discardableResult
    static func stepBermAirborne(
        _ car: inout CarState,
        air: inout BermAirborne,
        track: TrackGeometry,
        configuration: TrackConfiguration
    ) -> Bool {
        let dt = configuration.stepDuration, gravity = airGravity(configuration) * lipRise
        // Speed at the lip, before this tick: what the flight started with.
        let took = max(0, air.verticalSpeed * air.verticalSpeed + 2 * gravity * max(0, air.height)).squareRoot() / lipRise
        air.height += (air.verticalSpeed - 0.5 * gravity * dt) * dt
        air.verticalSpeed -= gravity * dt
        let landed = air.height <= 0 && air.verticalSpeed < 0
        air.height = max(0, air.height)

        let placement = track.placement(of: car.position, near: car.sampleIndex, forkBranch: car.forkBranch)
        let outward = placement.normal * air.side.sign
        let along = simd_dot(car.velocity, placement.tangent)
        let lip = track.halfWidth(air.side, at: placement) - configuration.shipRadius
        car.position = placement.closest + outward * (lip + air.height / lipRise)
        guard landed else {
            car.velocity = placement.tangent * along + outward * (air.verticalSpeed / lipRise)
            return false
        }
        var velocity = placement.tangent * along + SIMD2(cos(car.heading), sin(car.heading)) * took
        // Never back off the outside of the berm.
        velocity -= outward * max(0, simd_dot(velocity, outward))
        let speed = simd_length(velocity), most = max(car.speed, raceTop(configuration) * landingCeiling)
        car.velocity = speed > most ? velocity * (most / speed) : velocity
        car.landingSeconds = landingGrace
        return true
    }

    static func updateForkBranch(_ car: inout CarState, track: TrackGeometry) {
        guard let fork = track.forks.first, fork.road == nil else { return }
        // On the side road where it is a road of its own, it stays on it:
        // the main road may pass under or beside it there.
        if car.forkBranch > 0 {
            let own = track.placement(of: car.position, near: car.sampleIndex, forkBranch: 1)
            if let arc = track.forkArc(atSample: own.sampleIndex), fork.apart(at: arc) { return }
        }
        // Read where it is along the main road itself: its own lap figure
        // stops at the join while it is still counted on the side road.
        let main = track.placement(of: car.position, near: car.sampleIndex)
        let here = main.progress * track.totalLength
        var span = fork.joinArc - fork.splitArc
        if span < 0 { span += track.totalLength }
        var into = here - fork.splitArc
        if into < 0 { into += track.totalLength }
        // Off the span there is one road.
        guard into <= span else {
            car.forkBranch = 0
            return
        }
        // Where the two roads lie over each other a ship is on whichever it
        // has more room on, so neither road's edge stands across the other's
        // mouth. The side road wears the main road's widths, sample for sample.
        let side = track.placement(of: car.position, near: main.sampleIndex, forkBranch: 1)
        let mainRoom = track.halfWidth(main.offset >= 0 ? .left : .right, at: main) - abs(main.offset)
        let sideRoom = track.halfWidth(side.offset >= 0 ? .left : .right, at: side) - simd_distance(side.closest, car.position)
        if car.forkBranch == 0 {
            // Only by a mouth: where the side road bridges over, a ship on
            // the main road is under it, not on it.
            let sideArc = track.forkArc(atSample: side.sampleIndex) ?? 0
            if sideRoom > mainRoom + 0.02, sideRoom > 0, !fork.apart(at: sideArc) { car.forkBranch = 1 }
        } else if mainRoom > sideRoom + 0.02, mainRoom > 0 {
            car.forkBranch = 0
        }
    }

    /// A spine: slopes that push a ship off, up to a thin bar it slides on like
    /// a box (Ian 2026-12-26: "it should slide the direction that you enter").
    /// Nothing holds it there. True while it is on the bar; it may hang
    /// `spineHang` radii past the edge before it drops.
    static let spineHang = 0.55
    static let spinePush = 0.7
    /// How much of the speed into a spine's bar comes back off it.
    static let spineBounce = 0.3
    static func spine(_ car: inout CarState, placement: TrackGeometry.Placement, track: TrackGeometry, configuration: TrackConfiguration) -> Bool {
        let index = placement.sampleIndex
        guard !car.wrecked, track.spineFace.indices.contains(index), track.spineFace[index] > 0.01 else { return false }
        let gap = placement.offset - track.spineOffset[index], lateral = abs(gap)
        let top = track.spineGrind[index], reach = max(top, track.spineReach[index])
        guard lateral < reach else { return false }
        let face = min(1, track.spineFace[index])
        let side = gap >= 0 ? 1.0 : -1.0
        let onBar = lateral < top + (car.grind.spine ? spineHang * configuration.shipRadius : 0)
        if face > 0.25, onBar, simd_dot(car.velocity, placement.tangent) > 0.5 * car.speed {
            car.grind.tilt = max(-1, min(1, gap / max(top, 1e-9))) * 0.6
            return true
        }
        // The bar is a wall from the side (Ian 2026-12-28: "you shouldn't be
        // able to drive over the centre spine"): the only way on is along
        // it, from an end. A ship that comes off it is put on a slope.
        if face > 0.5, lateral < top + configuration.shipRadius * 0.5 {
            let inward = -side * simd_dot(car.velocity, placement.normal)
            if inward > 0 { car.velocity += placement.normal * (side * inward * (1 + spineBounce)) }
            car.position += placement.normal * (side * (top + configuration.shipRadius * 0.5 - lateral))
        }
        let steep = min(1, 0.35 + (reach - lateral) / max(reach - top, 1e-9))
        let push = spinePush * 14 * configuration.shipRadius * jumpPace(configuration) * face * steep
        car.velocity += placement.normal * (side * push * configuration.stepDuration)
        return false
    }
}
