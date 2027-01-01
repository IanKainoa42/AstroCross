import Foundation
import simd

extension TrackEngine {
    struct Trigger: Equatable, Sendable {
        var fireHeld = false
        var ropeHeld = false
        /// The beam is on: switched on by a hold while live, off with the pad.
        var beaming = false
        /// This hold has had its wall whip: the rail is not grabbed again
        /// until the pad comes up.
        var wallSpent = false
        var cooldown = 0
        /// Ticks the targeting laser has been on.
        var aimTicks = 0
        /// This hold of the beam pad began with the laser up and shown: it
        /// switches the beam on.
        var ropeLive = false
        /// Ticks each pad has been up: a finger that rocks off a pad for a
        /// frame has not tapped again.
        var fireUp = 1000, ropeUp = 1000
    }

    public var localTriggerReady: Bool { (triggers.first?.cooldown ?? 0) == 0 }

    mutating func fireWeapons(controls: [PlayerInput], events: inout [TrackEvent]) {
        if triggers.count != state.cars.count {
            triggers = Array(repeating: Trigger(), count: state.cars.count)
        }
        for index in state.cars.indices {
            let pull = Self.pullTrigger(
                &state.cars[index],
                trigger: &triggers[index],
                control: controls[index],
                roped: state.ropes.contains { $0.owner == index },
                held: state.ropes.contains { $0.target == .car(index) },
                weaponsCold: weaponsCold,
                auto: index >= humanSeats,
                configuration: configuration
            )
            switch pull {
            case .none:
                break
            case .release:
                guard let attached = state.ropes.first(where: { $0.owner == index }) else { break }
                state.cars[index] = Self.ropeRelease(state.cars[index], rope: attached, cars: state.cars, configuration: configuration)
                state.ropes.removeAll { $0.owner == index }
                events.append(.ropeSnapped(car: index, target: attached.target))
            case let .counter(zap):
                // Every hold on this ship breaks; a zap floods every holder.
                for rope in state.ropes where rope.target == .car(index) {
                    events.append(.ropeSnapped(car: rope.owner, target: rope.target))
                    events.append(.countered(car: index, holder: rope.owner, zap: zap,
                                             from: state.cars[index].position, to: state.cars[rope.owner].position))
                    touch(rope.owner, by: index)
                    if zap { flood(rope.owner) } else { whip(rope.owner, cutBy: index) }
                    // The holder's beam goes dark for a refire, or a pad
                    // still held would sweep the same ship straight back up.
                    triggers[rope.owner].beaming = false
                    triggers[rope.owner].cooldown = max(triggers[rope.owner].cooldown,
                        Int((configuration.refireSeconds / configuration.stepDuration).rounded()))
                }
                state.ropes.removeAll { $0.target == .car(index) }
            case let .bolt(muzzle, velocity):
                state.bolts.append(Bolt(
                    owner: index,
                    position: muzzle,
                    velocity: velocity,
                    sampleIndex: state.cars[index].sampleIndex,
                    forkBranch: state.cars[index].forkBranch,
                    ticksLeft: Int((configuration.boltSeconds / configuration.stepDuration).rounded())
                ))
                events.append(.boltFired(car: index, position: muzzle))
            case let .rope(muzzle, fresh, walls):
                // A guest's beam sweeps the field its pilot saw, as its bolts do.
                let cast = Self.castRope(from: index, charge: 1, cars: field(seenBy: index),
                                         deformation: state.deformation, track: track, configuration: configuration)
                let caught = Self.beamCatch(cast, walls: walls)
                if let target = caught {
                    state.ropes.append(Rope(owner: index, target: target, ticksLeft: Self.ropeTicks(configuration, target: target)))
                    if case let .car(caught) = target { touch(caught, by: index) }
                    if case .wall = target { triggers[index].wallSpent = true }
                }
                if fresh || caught != nil {
                    events.append(.ropeCast(car: index, target: caught, from: muzzle, to: cast.end))
                }
            }
        }
    }

    /// A sling's snap down the line: the tighter it was, the harder the
    /// holder's nose is thrown round and its hull yanked after the ship.
    private mutating func whip(_ holder: Int, cutBy cutter: Int) {
        let gap = state.cars[cutter].position - state.cars[holder].position
        let length = simd_length(gap)
        guard length > 1e-9 else { return }
        let line = gap / length
        let tight = min(1, length / configuration.ropeRange)
        let nose = SIMD2(cos(state.cars[holder].heading), sin(state.cars[holder].heading))
        let side = nose.x * line.y - nose.y * line.x >= 0 ? 1.0 : -1.0
        state.cars[holder].spin += side * (configuration.whipSpin + configuration.whipTightSpin * tight)
        state.cars[holder].velocity += line * (configuration.whipYank * tight)
        state.cars[holder].stunSeconds = max(state.cars[holder].stunSeconds,
                                             configuration.whipStunSeconds * (0.5 + 0.5 * tight))
    }

    /// What one ship's pads did with its weapons this tick.
    enum TriggerPull: Equatable, Sendable {
        case none
        /// The beam pad came up with something held: let it go.
        case release
        /// Caught on someone's beam, a fresh press fought back: the bolt pad
        /// zaps the holder (`zap`), the beam pad slings this ship free.
        case counter(zap: Bool)
        /// A bolt left the muzzle at this velocity.
        case bolt(muzzle: SIMD2<Double>, velocity: SIMD2<Double>)
        /// The beam is on and holding nothing: sweep the cone from the
        /// muzzle. `fresh` is the tick it switched on.
        /// `walls` is false once this hold has had its wall whip.
        case rope(muzzle: SIMD2<Double>, fresh: Bool, walls: Bool)
    }

    /// How long a catch may live. A rail grab is one whip (`ropeSeconds`).
    /// A ship hold breaks at `shipRopeSeconds` even if the pad is still down.
    static func ropeTicks(_ configuration: TrackConfiguration, target: RopeTarget? = nil) -> Int {
        let seconds = if case .wall = target { configuration.ropeSeconds } else { configuration.shipRopeSeconds }
        return max(1, Int((seconds / configuration.stepDuration).rounded()))
    }

    /// 0 at the end of the safe window, 1 when the hold has run out.
    static func ropeSnapLate(ticksLeft: Int, configuration: TrackConfiguration) -> Double {
        let total = ropeTicks(configuration, target: .car(0))
        let held = Double(total - ticksLeft) * configuration.stepDuration
        let span = configuration.shipRopeSeconds - configuration.ropeSafeSeconds
        guard span > 1e-4 else { return held >= configuration.ropeSafeSeconds ? 1 : 0 }
        return min(1, max(0, (held - configuration.ropeSafeSeconds) / span))
    }

    /// A bolt within 35 degrees of a ship's own nose line has come up its tail.
    static let tailCosine = 0.82

    /// Whether letting this ship hold go right now slings the holder: the
    /// last `ropeSlingWindow` of the safe time, and the tick or two after
    /// it that `ropeBacklash` forgives.
    public static func slingReady(_ rope: Rope, configuration: TrackConfiguration) -> Bool {
        guard configuration.ropeSling > 0, case .car = rope.target else { return false }
        let held = Double(ropeTicks(configuration, target: rope.target) - rope.ticksLeft) * configuration.stepDuration
        return held >= configuration.ropeSafeSeconds - configuration.ropeSlingWindow
            && ropeSnapLate(ticksLeft: rope.ticksLeft, configuration: configuration) <= 0.05
    }

    /// A ship hold let go: slung at the ship it held if the timing was
    /// right, otherwise whatever `ropeBacklash` makes of it.
    static func ropeRelease(_ owner: CarState, rope: Rope, cars: [CarState], configuration: TrackConfiguration) -> CarState {
        guard slingReady(rope, configuration: configuration), case let .car(index) = rope.target, cars.indices.contains(index) else {
            return ropeBacklash(owner, rope: rope, cars: cars, configuration: configuration)
        }
        let gap = cars[index].position - owner.position
        let length = simd_length(gap)
        guard length > 1e-9 else { return owner }
        var owner = owner
        owner.velocity += gap / length * configuration.ropeSling
        return owner
    }

    /// A ship line let go after the safe window, or held until it breaks.
    /// Spins, slows and stuns the holder. A fresh catch, a wall whip, and a
    /// line that simply ran out of slack do not come through here.
    static func ropeBacklash(_ owner: CarState, rope: Rope, cars: [CarState], configuration: TrackConfiguration) -> CarState {
        guard case let .car(index) = rope.target else { return owner }
        let late = ropeSnapLate(ticksLeft: rope.ticksLeft, configuration: configuration)
        // A tick or two past the window is the pad coming up on time.
        guard late > 0.05 else { return owner }
        let nose = SIMD2(cos(owner.heading), sin(owner.heading))
        let point = cars.indices.contains(index) ? cars[index].position : owner.position + nose
        let gap = point - owner.position
        let length = simd_length(gap)
        guard length > 1e-9 else { return owner }
        var owner = owner
        let line = gap / length
        let side = nose.x * line.y - nose.y * line.x >= 0 ? 1.0 : -1.0
        let t = min(1, late)
        owner.spin += side * configuration.ropeSnapSpin * (0.35 + 0.65 * t)
        owner.velocity -= line * (configuration.ropeSnapYank * t)
        owner.stunSeconds = max(owner.stunSeconds, configuration.ropeSnapStun * t)
        owner.damage = min(1, owner.damage + configuration.ropeSnapDamage * t)
        return owner
    }

    /// What a sweeping beam grabs: the cast, less the rail once this hold
    /// has had it.
    static func beamCatch(_ cast: (target: RopeTarget?, end: SIMD2<Double>), walls: Bool) -> RopeTarget? {
        if case .wall = cast.target, !walls { return nil }
        return cast.target
    }

    /// How long a pad must have been up for its next press to be a second
    /// tap, in ticks (a twelfth of a second).
    static let tapGap = 10

    /// One ship's trigger for one tick: the refire delay, the cold start,
    /// and the recoil a shot or a cast costs the shooter. The host runs it
    /// for every car and a predicting guest for its own, so a guest's ship
    /// kicks back the moment it fires instead of a round trip later.
    static func pullTrigger(
        _ car: inout CarState,
        trigger: inout Trigger,
        control: PlayerInput,
        roped: Bool,
        held: Bool = false,
        weaponsCold: Bool,
        auto: Bool = false,
        configuration: TrackConfiguration
    ) -> TriggerPull {
        // A bot taps its beam pad for one tick: the laser shows from that tap
        // and the tap itself lands once it has been seen.
        var control = control
        if auto, configuration.aimLaser, car.aim == 2,
           trigger.aimTicks + 1 >= Int((configuration.aimWarnSeconds / configuration.stepDuration).rounded()) {
            control.rope = true
            trigger.ropeLive = true
        }
        defer {
            trigger.fireHeld = control.fire
            trigger.ropeHeld = control.rope
            trigger.fireUp = control.fire ? 0 : min(1000, trigger.fireUp + 1)
            trigger.ropeUp = control.rope ? 0 : min(1000, trigger.ropeUp + 1)
        }
        if !control.rope {
            trigger.beaming = false
            trigger.wallSpent = false
            trigger.ropeLive = false
        }
        // Letting go of the pad lets go of the catch, even during the
        // refire delay.
        if roped, !control.rope {
            if trigger.cooldown > 0 { trigger.cooldown -= 1 }
            return .release
        }
        let cooling = trigger.cooldown > 0
        if cooling { trigger.cooldown -= 1 }
        // Off the line nothing fires.
        if weaponsCold {
            car.ropeCharge = 0
            trigger.beaming = false
            car.aim = 0
            return .none
        }
        guard car.finishSeconds == nil, !car.wrecked else { car.aim = 0; return .none }
        let nose = SIMD2(cos(car.heading), sin(car.heading))
        let reach = nose * (configuration.shipRadius * max(1, configuration.hullLength) + configuration.boltRadius)
        let muzzle = mount(car, side: car.gunSide, configuration: configuration) + reach
        let emitter = mount(car, side: car.lassoSide, configuration: configuration) + reach
        car.ropeCharge = 0
        let refire = Int((configuration.refireSeconds / configuration.stepDuration).rounded())
        // On the end of a beam a fresh press is the counter, not a shot or
        // a cast: the bolt costs its usual recoil and goes down the line,
        // the beam pad flings the ship along its nose.
        if held, !cooling, control.fire, !trigger.fireHeld {
            guard car.boltAmmo > 0 else { return .none }
            car.boltAmmo -= 1
            car.velocity -= nose * configuration.boltRecoil
            trigger.cooldown = refire
            return .counter(zap: true)
        } else if held, !cooling, control.rope, !trigger.ropeHeld {
            // Nothing left to throw, nothing to fight back with (Ian 2026-12-27).
            guard car.lassoAmmo > 0 else { return .none }
            car.lassoAmmo -= 1
            car.velocity += nose * configuration.slingKick
            trigger.cooldown = refire
            return .counter(zap: false)
        }
        // The targeting laser: a weapon's first tap only lights it, for
        // every board to see; the second fires. A bot's fires by itself once
        // the laser has shown.
        let warn = Int((configuration.aimWarnSeconds / configuration.stepDuration).rounded())
        if car.aim != 0 {
            trigger.aimTicks += 1
            if trigger.aimTicks > Int((configuration.aimHoldSeconds / configuration.stepDuration).rounded()) { car.aim = 0 }
        }
        let shown = trigger.aimTicks >= warn
        let laser = configuration.aimLaser
        let gap = laser ? Self.tapGap : 0
        let firePress = control.fire && !trigger.fireHeld && trigger.fireUp >= gap
        let ropePress = control.rope && !trigger.ropeHeld && trigger.ropeUp >= gap
        if laser, firePress, car.aim != 1, car.boltAmmo > 0, !trigger.beaming {
            car.aim = 1
            trigger.aimTicks = 0
            return .none
        }
        if laser, ropePress, car.aim != 2, car.lassoAmmo > 0, !roped {
            car.aim = 2
            trigger.aimTicks = 0
            return .none
        }
        if car.aim == 2, shown, ropePress { trigger.ropeLive = true }
        if !cooling, laser ? car.aim == 1 && shown && (firePress || auto) : firePress {
            // Five bolts a race: an empty rack does nothing, no recoil, no delay.
            guard car.boltAmmo > 0 else { car.aim = 0; return .none }
            car.aim = 0
            car.boltAmmo -= 1
            let velocity = car.velocity + nose * configuration.boltSpeed
            car.velocity -= nose * configuration.boltRecoil
            trigger.cooldown = refire
            return .bolt(muzzle: muzzle, velocity: velocity)
        } else if !cooling, control.rope, trigger.ropeLive || !laser, !trigger.beaming {
            // A pad held through the refire delay switches on the moment
            // it ends. Switching on is what costs speed; the sweep is free.
            // Five lasso casts a race, charged once when the beam switches on.
            guard car.lassoAmmo > 0 else { car.aim = 0; return .none }
            car.aim = 0
            car.lassoAmmo -= 1
            car.velocity -= nose * configuration.ropeRecoil
            trigger.cooldown = refire
            trigger.beaming = true
            return roped ? .none : .rope(muzzle: emitter, fresh: true, walls: !trigger.wallSpent)
        } else if control.rope, trigger.beaming, !roped {
            return .rope(muzzle: emitter, fresh: false, walls: !trigger.wallSpent)
        }
        return .none
    }

    func castRope(from index: Int, charge: Double) -> (target: RopeTarget?, end: SIMD2<Double>) {
        Self.castRope(from: index, charge: charge, cars: field(seenBy: index),
                      deformation: state.deformation, track: track, configuration: configuration)
    }

    /// Where a rope cast dead ahead from `index` right now would land: a
    /// ship in the catch tube, else the first island or rail within reach, else
    /// nothing. Public so the board can draw the aim before the release.
    public static func castRope(
        from index: Int,
        charge: Double,
        state: TrackState,
        track: TrackGeometry,
        configuration: TrackConfiguration
    ) -> (target: RopeTarget?, end: SIMD2<Double>) {
        castRope(from: index, charge: charge, cars: state.cars, deformation: state.deformation,
                 track: track, configuration: configuration)
    }

    static func castRope(
        from index: Int,
        charge: Double,
        cars: [CarState],
        deformation: RailDeformation,
        track: TrackGeometry,
        configuration: TrackConfiguration
    ) -> (target: RopeTarget?, end: SIMD2<Double>) {
        let car = cars[index]
        let nose = SIMD2(cos(car.heading), sin(car.heading))
        // The beam leaves its mount; the hold still pulls hull to hull.
        let origin = mount(car, side: car.lassoSide, configuration: configuration)
        let maxReach = configuration.ropeRange * charge
        let reach = clearRun(
            from: origin, along: nose, limit: maxReach, near: car.sampleIndex, forkBranch: car.forkBranch,
            track: track, deformation: deformation, stride: configuration.shipRadius
        )
        let catchRadius = configuration.shipRadius * configuration.ropeCatch
        let spread = tan(configuration.beamHalfAngle)
        var caughtCar: (index: Int, along: Double)?
        for other in cars.indices where other != index && !cars[other].wrecked {
            guard track.sameFloor(car.sampleIndex, branch: car.forkBranch, cars[other].sampleIndex, branch: cars[other].forkBranch) else { continue }
            let gap = cars[other].position - origin
            let along = simd_dot(gap, nose)
            guard along > 0, along <= maxReach, along < (caughtCar?.along ?? .infinity) else { continue }
            // A thin tube off the nose, opening into the beam's cone.
            let off = abs(gap.x * nose.y - gap.y * nose.x)
            guard off <= max(catchRadius, along * spread) else { continue }
            // Off the nose line the rail can stand between: the beam needs
            // a clear line to the hull itself.
            // Closer than a held beam lets go at, it would only snap again.
            let length = simd_length(gap)
            guard length > configuration.shipRadius * 2.5 else { continue }
            guard clearRun(from: origin, along: gap / length, limit: length, near: car.sampleIndex, forkBranch: car.forkBranch,
                           track: track, deformation: deformation, stride: configuration.shipRadius) >= length - 0.01
            else { continue }
            caughtCar = (other, along)
        }
        if let caught = caughtCar {
            return (.car(caught.index), cars[caught.index].position)
        } else if reach < maxReach - 0.01, reach > configuration.shipRadius * 1.2 {
            let hit = origin + nose * reach
            return (.wall(hit), hit)
        }
        return (nil, origin + nose * reach)
    }

    /// How far a straight line runs before it leaves the road.
    private func clearRun(from origin: SIMD2<Double>, along direction: SIMD2<Double>, limit: Double, near hint: Int,
                          forkBranch: Int = 0) -> Double {
        Self.clearRun(
            from: origin, along: direction, limit: limit, near: hint, forkBranch: forkBranch,
            track: track, deformation: state.deformation, stride: configuration.shipRadius
        )
    }

    /// Samples either side of the last placement a beam march searches. The
    /// Mac host spent a tenth of its frame in `TrackGeometry.nearest` (build
    /// 81's profile), nearly all of it bots casting the beam every tick.
    static let clearRunWindow = 4

    private static func clearRun(
        from origin: SIMD2<Double>,
        along direction: SIMD2<Double>,
        limit: Double,
        near hint: Int,
        forkBranch: Int = 0,
        track: TrackGeometry,
        deformation: RailDeformation,
        stride: Double
    ) -> Double {
        if forkBranch > 0, let fork = track.forks.first, let road = fork.road {
            return clearRun(from: origin, along: direction, limit: limit, near: fork.roadIndex.indices.contains(hint) ? fork.roadIndex[hint] : 0,
                            track: road, deformation: RailDeformation(sampleCount: 0), stride: stride)
        }
        // A fixed anchor can be a rail or the first island surface.
        // March by distance to the capsule spine so even a narrow island
        // between two rail samples blocks casts and ship holds.
        var limit = limit
        for block in track.blocks where track.sameLevel(hint, block.sampleIndex) {
            var distance = 0.0
            while distance < limit {
                let point = origin + direction * distance
                let clearance = simd_length(point - block.closest(to: point)) - block.radius
                if clearance <= 0.0001 {
                    limit = distance
                    break
                }
                distance += clearance
            }
        }
        var run = 0.0
        var sample = hint
        while run < limit {
            let next = min(limit, run + stride)
            // A stride of a hull radius moves the hint a sample or two, so a
            // narrow window finds it; `placement` widens by itself if not.
            let placement = track.placement(of: origin + direction * next, near: sample,
                                            forkBranch: forkBranch, window: Self.clearRunWindow)
            let side: RailSide = placement.offset >= 0 ? .left : .right
            if abs(placement.offset) > track.halfWidth(side, at: placement, deformation: deformation) { return run }
            sample = placement.sampleIndex
            run = next
        }
        return limit
    }

    /// A holding rope is a line in tension: it hauls its owner forward and
    /// its target back by the same amount, so what one gains the other has
    /// lost. It lets go when time runs out, the pair close up or pull too
    /// far apart, a rail comes between them, or either takes the flag.
    mutating func haulRopes(events: inout [TrackEvent]) {
        state.ropes = state.ropes.compactMap { rope in
            var rope = rope
            let owner = state.cars[rope.owner]
            rope.ticksLeft -= 1
            let active = rope.ticksLeft > 0 && owner.finishSeconds == nil && !owner.wrecked
            
            var target: CarState?
            if case let .car(targetIndex) = rope.target { target = state.cars[targetIndex] }
            guard let pull = Self.ropeHaul(owner: owner, rope: rope, target: target, active: active,
                track: track, configuration: configuration, deformation: state.deformation) else {
                // Running the hold out is a loaded release. Closing up, a
                // rail between the ends, or the flag is just the line going slack.
                if rope.ticksLeft <= 0 {
                    state.cars[rope.owner] = Self.ropeBacklash(owner, rope: rope, cars: state.cars, configuration: configuration)
                }
                events.append(.ropeSnapped(car: rope.owner, target: rope.target))
                return nil
            }
            state.cars[rope.owner].velocity += pull
            if case let .car(targetIndex) = rope.target { state.cars[targetIndex].velocity -= pull }
            return rope
        }
    }

    /// One tick of a holding rope's pull on its owner, or nil if it lets go.
    /// A ship on the end is pulled back by as much. `rope.ticksLeft` is
    /// already this tick's.
    static func ropeHaul(
        owner: CarState,
        rope: Rope,
        target: CarState?,
        active: Bool,
        track: TrackGeometry,
        configuration: TrackConfiguration,
        deformation: RailDeformation
    ) -> SIMD2<Double>? {
        switch rope.target {
        case .car:
            guard let target else { return nil }
            let gap = target.position - owner.position
            let length = simd_length(gap)
            let holds = active
                && length > configuration.shipRadius * 2.5
                && length < configuration.ropeRange * 1.3
                && target.finishSeconds == nil
                && !target.wrecked
                && track.sameFloor(owner.sampleIndex, branch: owner.forkBranch, target.sampleIndex, branch: target.forkBranch)
                && clearRun(from: owner.position, along: gap / length, limit: length, near: owner.sampleIndex,
                            forkBranch: owner.forkBranch,
                            track: track, deformation: deformation, stride: configuration.shipRadius) >= length - 0.01
            guard holds else { return nil }
            return gap / length * (configuration.ropePull * configuration.stepDuration)
        case .wall(let anchorPoint):
            guard active else { return nil }
            return wallRopeImpulse(owner: owner, anchor: anchorPoint, remainingTicks: rope.ticksLeft,
                configuration: configuration, track: track, deformation: deformation)
        }
    }

    /// Shared with bot forecasts: exact wall hold and force, after lifetime decrements.
    static func wallRopeImpulse(owner: CarState, anchor: SIMD2<Double>, remainingTicks: Int,
                                configuration: TrackConfiguration, track: TrackGeometry,
                                deformation: RailDeformation) -> SIMD2<Double>? {
        let gap = anchor - owner.position
        let length = simd_length(gap)
        // Once the anchor is well behind the ship's travel (over 120°) the
        // whip is done: it would only haul the ship backwards. Square-on is
        // still a turn, and the cast's own recoil leaves a slow ship there.
        guard remainingTicks > 0, owner.finishSeconds == nil, !owner.wrecked,
              simd_dot(gap, owner.velocity) >= -0.5 * length * simd_length(owner.velocity),
              length > configuration.shipRadius * 1.2,
              length < configuration.ropeRange * 1.5,
              clearRun(from: owner.position, along: gap / length, limit: length, near: owner.sampleIndex,
                       forkBranch: owner.forkBranch,
                       track: track, deformation: deformation, stride: configuration.shipRadius) >= length - 0.1 else { return nil }
        return gap / length * (configuration.ropePull * configuration.ropeWallPull * configuration.stepDuration)
    }

    /// Bolts fly straight, die on a rail, and hand whatever they hit their
    /// momentum plus a spin: struck left of the target's middle it turns
    /// one way, right of it the other, dead centre hardly at all.
    mutating func flyBolts(events: inout [TrackEvent]) {
        let dt = configuration.stepDuration
        let reach = configuration.shipRadius * configuration.hullWidth + configuration.boltRadius
        state.bolts = state.bolts.compactMap { bolt in
            // A guest's bolt is judged against the field its shooter saw.
            let looked = rewind(of: bolt.owner)
            var bolt = bolt
            bolt.ticksLeft -= 1
            guard bolt.ticksLeft > 0 else { return nil }
            let from = bolt.position
            bolt.position += bolt.velocity * dt
            if bolt.forkBranch > 0, let fork = track.forks.first, let road = fork.road {
                let placement = road.placement(of: bolt.position, near: fork.roadIndex[bolt.sampleIndex])
                guard abs(placement.offset) < road.halfWidth(placement.offset >= 0 ? .left : .right, at: placement) else { return nil }
                bolt.sampleIndex = fork.mainIndex[placement.sampleIndex]
            } else {
            let placement = track.placement(of: bolt.position, near: bolt.sampleIndex,
                                            forkBranch: bolt.forkBranch)
            let side: RailSide = placement.offset >= 0 ? .left : .right
            guard abs(placement.offset) < track.halfWidth(side, at: placement, deformation: state.deformation) else { return nil }
            bolt.sampleIndex = placement.sampleIndex
            }
            for index in state.cars.indices where index != bolt.owner && !state.cars[index].wrecked {
                let car = state.cars[index]
                let seen = looked > 0 ? position(of: index, ticksAgo: looked) : car.position
                // Closest point of this tick's flight to the hull.
                let flight = bolt.position - from
                let gap: SIMD2<Double>
                if configuration.hullLength > configuration.hullWidth {
                    let (tail, nose) = Self.hullEnds(car, at: seen, configuration: configuration)
                    let (onFlight, onHull) = Self.nearest(from, bolt.position, tail, nose)
                    gap = onFlight - onHull
                } else {
                    let along = max(0, min(1, simd_dot(seen - from, flight) / max(1e-12, simd_length_squared(flight))))
                    gap = from + flight * along - seen
                }
                guard simd_length(gap) < reach, track.sameFloor(car.sampleIndex, branch: car.forkBranch, bolt.sampleIndex, branch: bolt.forkBranch) else { continue }
                let relative = bolt.velocity - car.velocity
                // A shot from behind used to shove the victim forward along
                // its own path, so a rear hit cost it nothing. The shove now
                // never speeds the target up along the way it is going; the
                // sideways and slowing parts stay.
                // The further back the shooter is running, the harder it lands.
                var edge = 1 + configuration.trailBoost * (state.cars.count > 1 ? Double(state.place(of: bolt.owner) - 1) / Double(state.cars.count - 1) : 0)
                // Up the tail of a ship that is burning: its engines take it.
                let shot = simd_length(relative)
                if configuration.tailGuard < 1, car.thrusting, shot > 1e-9,
                   simd_dot(relative / shot, SIMD2(cos(car.heading), sin(car.heading))) > Self.tailCosine {
                    edge *= max(0, configuration.tailGuard)
                }
                var kick = relative * configuration.boltMass * configuration.boltHitShove * edge
                let going = simd_length(car.velocity)
                if going > 1e-6 {
                    let dir = car.velocity / going
                    let push = simd_dot(kick, dir)
                    if push > 0 { kick -= dir * push }
                }
                state.cars[index].velocity += kick
                let speed = simd_length(relative)
                // A hit costs hull on the ship-contact curve, scored on the
                // shove the target takes.
                let shove = speed * configuration.boltMass * edge
                state.cars[index].damage = min(1, state.cars[index].damage
                    + max(0, shove - Self.contactDamageThreshold) * configuration.damagePerHit * 0.8)
                if speed > 1e-9 {
                    // How far off the hull's middle the blow landed, -1 to 1.
                    let lever = (gap.x * relative.y - gap.y * relative.x) / (speed * reach)
                    // More spin, less shove (Ian 2026-12-20): the floor off
                    // the middle is 0.6, not 0.3, so even a dead-centre rear
                    // hit whips the ship round.
                    let turn = abs(lever) < 0.6 ? (lever < 0 ? -0.6 : 0.6) : lever
                    state.cars[index].spin += configuration.boltSpin * configuration.boltHitSpinScale * edge * max(-1, min(1, turn))
                }
                state.cars[index].stunSeconds = max(state.cars[index].stunSeconds, configuration.boltStunSeconds * edge)
                state.cars[index].boltTumbleSeconds = max(state.cars[index].boltTumbleSeconds, configuration.boltTumbleSeconds)
                state.cars[index].stunSeconds = max(state.cars[index].stunSeconds, configuration.boltTumbleSeconds)
                touch(index, by: bolt.owner)
                events.append(.boltHit(car: bolt.owner, target: index, position: bolt.position))
                // Flying nose-first into it, a bolt is a wall at closing speed.
                if speed > 1e-9, Self.crashOutLive(configuration, phase: state.phase), car.finishSeconds == nil {
                    let incoming = -relative / speed
                    let nose = SIMD2(cos(car.heading), sin(car.heading))
                    if simd_dot(nose, incoming) > configuration.boltKillCosine,
                       simd_dot(car.velocity, incoming) > configuration.boltKillApproach {
                        wreck(index, at: bolt.position, events: &events)
                    }
                }
                return nil
            }
            return bolt
        }
    }
}

// MARK: - One ship alone

public extension TrackEngine {
    /// One tick for one ship flown by hand, on its own: the same flight and
    /// rail step the host runs for that car -- steering, burn, drag, drift,
    /// the clamp onto the rail and the reflection off it, kickers, berms --
    /// with nothing shared touched. The dent and the wear the tick would
    /// leave come back in the result for the caller to press into its own
    /// copy of the track; no flag is taken, that is the host's to say. A
    /// guest predicting its own ship (`ShipPredictor`) flies it through
    /// here, so it obeys the host's rules to the last bit until the host's
    /// word arrives.
    ///
    /// Other ships are not here: a knock from one of them reaches the guest
    /// in the host's snapshot and is folded in by reconciliation.
    internal static func stepShip(
        _ ship: CarState,
        control: PlayerInput,
        track: TrackGeometry,
        configuration: TrackConfiguration,
        deformation: RailDeformation,
        rutMap: TrackRutMap,
        phase: RacePhase
    ) -> SettledShip {
        var arms = ShipArms()
        return stepShip(ship, control: control, track: track, configuration: configuration,
                        deformation: deformation, rutMap: rutMap, phase: phase,
                        arms: &arms, weaponsCold: true, field: [])
    }

    /// One ship's own weapons, as the host keeps them for its car: the
    /// trigger and the rope it has out.
    struct ShipArms: Equatable, Sendable {
        var trigger = Trigger()
        var rope: Rope?
        /// Some ship's beam has this one, as the host last said.
        var held = false
    }

    /// The same tick with the ship's own weapons in it, in the host's order:
    /// flight, then the trigger (recoil, a cast), then the rope's haul, then
    /// the rails. `field` is every ship as last heard, by car, with this one
    /// as car zero; a cast catches one of them and a rope on one hauls
    /// towards where it was. A bolt that leaves is the host's to fly; only
    /// its kick on the shooter is here.
    internal static func stepShip(
        _ ship: CarState,
        control: PlayerInput,
        track: TrackGeometry,
        configuration: TrackConfiguration,
        deformation: RailDeformation,
        rutMap: TrackRutMap,
        phase: RacePhase,
        arms: inout ShipArms,
        weaponsCold: Bool,
        field: [CarState],
        contacts: Bool = false
    ) -> SettledShip {
        // On the grid nothing moves; the host's step does not integrate either.
        guard phase != .countdown else { return SettledShip(car: ship) }
        var flown = ship
        flown.steerInput = control.torque
        if !ship.wrecked {
            let grip = slip(flown, track: track, configuration: configuration, deformation: deformation)
            flown = fly(flown, control: control, configuration: configuration, wallGrip: grip)
            flown = tossLandingAssist(flown, track: track, configuration: configuration)
        }
        var events: [TrackEvent] = []
        let pull = pullTrigger(&flown, trigger: &arms.trigger, control: control, roped: arms.rope != nil,
                               held: arms.held, weaponsCold: weaponsCold, configuration: configuration)
        switch pull {
        case .none:
            break
        case .counter:
            // The kick is this ship's; the snap and the zap are the host's
            // to call.
            arms.held = false
        case .release:
            if let rope = arms.rope {
                var cars = field.isEmpty ? [flown] : field
                if cars.isEmpty { cars = [flown] }
                cars[0] = flown
                flown = ropeRelease(flown, rope: rope, cars: cars, configuration: configuration)
                events.append(.ropeSnapped(car: 0, target: rope.target))
            }
            arms.rope = nil
        case let .bolt(muzzle, _):
            events.append(.boltFired(car: 0, position: muzzle))
        case let .rope(muzzle, fresh, walls):
            var cars = field.isEmpty ? [flown] : field
            cars[0] = flown
            let cast = castRope(from: 0, charge: 1, cars: cars, deformation: deformation,
                                track: track, configuration: configuration)
            let caught = beamCatch(cast, walls: walls)
            if let target = caught {
                arms.rope = Rope(owner: 0, target: target, ticksLeft: ropeTicks(configuration, target: target))
                if case .wall = target { arms.trigger.wallSpent = true }
            }
            if fresh || caught != nil {
                events.append(.ropeCast(car: 0, target: caught, from: muzzle, to: cast.end))
            }
        }
        if var rope = arms.rope {
            rope.ticksLeft -= 1
            let active = rope.ticksLeft > 0 && flown.finishSeconds == nil && !flown.wrecked
            var target: CarState?
            if case let .car(index) = rope.target, index > 0, field.indices.contains(index) { target = field[index] }
            if let haul = ropeHaul(owner: flown, rope: rope, target: target, active: active,
                                   track: track, configuration: configuration, deformation: deformation) {
                flown.velocity += haul
                arms.rope = rope
            } else {
                if rope.ticksLeft <= 0 {
                    var cars = field.isEmpty ? [flown] : field
                    if cars.isEmpty { cars = [flown] }
                    cars[0] = flown
                    flown = ropeBacklash(flown, rope: rope, cars: cars, configuration: configuration)
                }
                events.append(.ropeSnapped(car: 0, target: rope.target))
                arms.rope = nil
            }
        }
        // Ship contact comes after the hauls and before the rails, as in
        // the host's step: with `contacts`, this ship leans on and is pushed
        // by the field it was given, and the field it pushed comes back.
        var pushed = field
        if contacts { predictShipContacts(&flown, field: &pushed, track: track, configuration: configuration) }
        guard !ship.wrecked else { return SettledShip(car: flown, events: events, field: contacts ? pushed : []) }
        var settled = settle(
            flown,
            index: 0,
            track: track,
            configuration: configuration,
            deformation: deformation,
            rutMap: rutMap,
            phase: phase,
            // A guest never takes the flag on its own say-so.
            lapsToWin: .max,
            elapsed: 0
        )
        // The host's wreck rules, so the ship stops at the rail it blew up
        // on here, not a round trip on. Only the state: the host's
        // `.carWrecked` still ends the race and plays the blast.
        let hits = railHits(of: settled.car, index: 0, in: settled.events, configuration: configuration, phase: phase)
        if settled.fell {
            // Over an open edge (the host's race has the bumpers off).
            settled.car = fallen(settled.car)
            arms.rope = nil
        } else if hits.wreckAt != nil || wornOut(settled.car, configuration: configuration) {
            settled.car = wrecked(settled.car)
            arms.rope = nil
        }
        settled.events = events + settled.events
        if contacts { settled.field = pushed }
        return settled
    }
}
