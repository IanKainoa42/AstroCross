import Foundation
import simd

public struct TrackEngine: Sendable {
    public let track: TrackGeometry
    public internal(set) var configuration: TrackConfiguration
    public internal(set) var state: TrackState
    public private(set) var lastEvents: [TrackEvent] = []
    private var countdownRemaining: Double
    var triggers: [Trigger] = []
    private var botDrivers: [BotDriver] = []
    private var humanSeats = 1
    /// Seconds the lights stay on red after the third one, rolled by whoever
    /// builds the host's engine. A guest never steps an engine, so it only
    /// ever sees the green arrive in a snapshot.
    public let startHold: Double
    /// Racing ticks left before weapons are live; set at the green.
    var weaponsColdTicks = 0
    /// Armed by the green: weapons also stay cold until the leader starts
    /// lap two (`firstLapCold`).
    var firstLapLock = false
    /// Whether this tick's field still flies with weapons cold.
    var weaponsCold: Bool { weaponsColdTicks > 0 || firstLapLock && Self.firstLapCold(state) }
    private struct Launch: Sendable {
        /// A jump start: the engine is flooded until it relights.
        var flooded = false
        /// Pumps of the gas since the jump; the gas as it stood last tick.
        var pumps = 0
        var gasWasOn = true
        /// A pilot who was off the gas at the green and has not pressed yet.
        var watching = false
        /// A rival's reaction: no burn before this many seconds of racing.
        var holdUntil = 0.0
    }
    /// One per car from the green on; empty on the grid, and in a race a
    /// test dropped straight into `.racing`.
    private var launches: [Launch] = []
    /// Engines a beam's target zapped, by car: when, and pumps since, as a
    /// jump start counts them.
    private struct ZapFlood: Sendable {
        var since: Double
        var pumps = 0
        var gasWasOn = true
    }
    private var zapFloods: [Int: ZapFlood] = [:]

    public static let maximumRivals = 10
    static let damageThreshold = 0.35
    /// Harder hits cost more than their speed alone: 1 at a unit closing
    /// speed, three quarters at half of it, capped at double.
    static func impactWeight(_ closing: Double) -> Double { min(2, 0.5 + 0.5 * closing) }
    static let headOnDamageLow = 0.75
    static let headOnDamageHigh = 0.95
    static let strikeThreshold = 0.12
    static let contactDamageThreshold = 0.45

    /// - grid: car indices pole first (`StartingGrid.order`). Nil, or one
    ///   that does not seat this field, is the default grid.
    /// - startHold: seconds the red lights hold before the green.
    public init(
        track: TrackGeometry,
        configuration: TrackConfiguration = TrackConfiguration(),
        laps: Int = 3,
        pilots: Int = 1,
        grid: [Int]? = nil,
        startHold: Double = 0,
        damage: [Double]? = nil
    ) {
        self.track = track
        self.configuration = configuration
        self.startHold = max(0, startHold)
        countdownRemaining = configuration.stagingSeconds + configuration.countdownSeconds + max(0, startHold)
        let field = Self.field(for: configuration)
        let people = max(1, min(field, pilots))
        // `pilots: 0` is a field of bots alone (the Style Sampler's loop).
        humanSeats = max(0, min(field, pilots))
        botDrivers = (0..<field).map { BotDriver(seed: $0) }
        let order = grid.flatMap { StartingGrid.seats($0, field: field) ? $0 : nil }
            ?? StartingGrid.order(field: field, pilots: people)
        var cars: [CarState] = []
        for index in 0 ..< field {
            let slot = order.firstIndex(of: index) ?? index
            let grid = track.gridSlot(slot, shipRadius: configuration.shipRadius)
            let placement = track.placement(of: grid.position, near: grid.sampleIndex)
            let progress = placement.progress
            cars.append(CarState(
                position: grid.position,
                heading: grid.heading,
                sampleIndex: placement.sampleIndex,
                lapProgress: progress > 0.5 ? progress - 1 : progress,
                lastProgress: progress
            ))
        }
        // A Grand Prix hands each hull's wear on to the next round.
        if let damage {
            for index in cars.indices where index < damage.count {
                cars[index].damage = min(1, max(0, damage[index]))
            }
        }
        state = TrackState(
            cars: cars,
            lapsToWin: max(1, laps),
            deformation: RailDeformation(sampleCount: track.samples.count),
            rutMap: TrackRutMap(sampleCount: track.samples.count)
        )
        state.timeScale = configuration.baseSpeed
    }

    /// Speed a full toss adds as it throws a ship off the lip (10%),
    /// scaled by the toss's strength.
    public static let tossBoost = 0.1

    /// Unit throw direction for a builder aim on the road frame (same as slope
    /// pads: degrees from tangent, positive toward the left rail).
    public static func throwAimDirection(_ aim: TrackBlueprint.ThrowAim, tangent: SIMD2<Double>, normal: SIMD2<Double>) -> SIMD2<Double> {
        let radians = aim.heading * .pi / 180
        let direction = tangent * cos(radians) + normal * sin(radians)
        let length = simd_length(direction)
        guard length > 1e-9 else { return tangent }
        return direction / length
    }

    /// The unit heading a toss throws a ship travelling `travel` off its
    /// lip: turned `strength` of the way to the lip's pitch off the road
    /// (`tangent`, `normal` there). Nil for a ship going backwards. Shared
    /// with the track builder's toss guideline, so the map shows the throw
    /// the race makes.
    public static func tossHeading(_ toss: TrackGeometry.Toss, travel velocity: SIMD2<Double>, tangent: SIMD2<Double>, normal: SIMD2<Double>) -> SIMD2<Double>? {
        guard simd_dot(velocity, tangent) > 0 else { return nil }
        let desired = tangent * cos(toss.pitch) - normal * (toss.side.sign * sin(toss.pitch))
        let travel = atan2(velocity.y, velocity.x)
        var turn = atan2(desired.y, desired.x) - travel
        turn = atan2(sin(turn), cos(turn))
        let thrown = travel + turn * toss.strength
        return SIMD2(cos(thrown), sin(thrown))
    }

    /// One toss as the engine flies it: where the ship is thrown, the unit
    /// heading it leaves on, and the coasting path from there to the far rail.
    public struct TossFlight: Sendable {
        public var toss: TrackGeometry.Toss
        public var launch: SIMD2<Double>
        public var heading: SIMD2<Double>
        public var path: [SIMD2<Double>]
        /// Where the path meets the far rail; nil if it never did.
        public var landing: SIMD2<Double>?
    }

    /// Flies the throw off `pin`'s lip toward `next` through a real
    /// `TrackEngine`, so the track builder's guideline can only show what
    /// the race does: a ship rides `pin.side`'s rail into the pocket
    /// at cruise speed with its nose on the road, hits the exit ramp, is
    /// thrown by `settle` itself, then coasts (zero drag off the gas) until
    /// it meets the far rail. Nil if the ramp never throws it.
    public static func tossFlight(
        on track: TrackGeometry,
        from pin: TrackGeometry.RhythmPocket,
        to next: TrackGeometry.RhythmPocket,
        configuration base: TrackConfiguration = TrackConfiguration()
    ) -> TossFlight? {
        let count = track.samples.count
        guard count > 0, track.toss.count == count, track.totalLength > 0 else { return nil }
        guard let ramp = throwRampSamples(on: track, from: pin, to: next) else { return nil }
        let entry = ramp.entry
        let toss = ramp.toss

        var configuration = base
        configuration.rivalCount = 0
        let radius = configuration.shipRadius
        let start = track.sampleIndex(atArcLength: track.samples[entry].arcLength - 0.3)
        let sample = track.samples[start]
        let position = sample.point + sample.normal * (pin.side.sign * (track.halfWidth(pin.side, index: start) - radius))
        let placement = track.placement(of: position, near: start)
        var race = TrackEngine(track: track, configuration: configuration, laps: 3)
        race.state.cars[0].position = position
        race.state.cars[0].velocity = sample.tangent * configuration.cruiseSpeed
        race.state.cars[0].heading = atan2(sample.tangent.y, sample.tangent.x)
        race.state.cars[0].sampleIndex = placement.sampleIndex
        race.state.cars[0].lastProgress = placement.progress
        race.state.cars[0].lapProgress = placement.progress
        race.state.cars[0].railOffset = placement.offset
        race.state.phase = .racing

        func gap(_ car: CarState) -> (gap: Double, placement: TrackGeometry.Placement) {
            let at = track.placement(of: car.position, near: car.sampleIndex)
            return (track.halfWidth(pin.side, at: at, deformation: race.state.deformation) - pin.side.sign * at.offset, at)
        }

        var launch: SIMD2<Double>?
        var heading = SIMD2<Double>.zero
        var path: [SIMD2<Double>] = []
        var landing: SIMD2<Double>?
        for tick in 0 ..< 1800 {
            let car = race.state.cars[0]
            var torque = 0.0
            if launch == nil {
                // Nose on the road, as a pilot riding the pocket holds it.
                let at = track.placement(of: car.position, near: car.sampleIndex)
                var off = car.heading - atan2(at.tangent.y, at.tangent.x)
                off = atan2(sin(off), cos(off))
                torque = off < -0.02 ? 1 : off > 0.02 ? -1 : 0
            }
            let before = gap(car).gap
            race.step(input: PlayerInput(tick: 0, torque: torque, thrust: false))
            let thrown = race.state.cars[0]
            let now = gap(thrown)
            if launch == nil {
                // The engine's own leaving test (`settle`).
                if before < radius * 1.5, now.gap >= radius * 1.5, track.toss(at: now.placement.sampleIndex) != nil,
                   pin.side.sign * now.placement.offset > 0,
                   -pin.side.sign * simd_dot(thrown.velocity, now.placement.normal) > 0.05 * thrown.speed,
                   thrown.speed > 1e-6 {
                    launch = thrown.position
                    heading = thrown.velocity / thrown.speed
                    path.append(thrown.position)
                }
                if tick > 900 { break }
                continue
            }
            path.append(thrown.position)
            let far: RailSide = now.placement.offset >= 0 ? .left : .right
            if far != pin.side, abs(now.placement.offset) >= track.halfWidth(far, at: now.placement, deformation: race.state.deformation) - radius - 1e-3 {
                landing = thrown.position
                break
            }
        }
        guard let launch else { return nil }
        return TossFlight(toss: toss, launch: launch, heading: heading, path: path, landing: landing)
    }

    /// Samples where a pocket's throw is laid toward `next`: entry on the
    /// approach, exit on the lip downstream along lap travel to `next`.
    public static func throwRampSamples(
        on track: TrackGeometry,
        from pin: TrackGeometry.RhythmPocket,
        to next: TrackGeometry.RhythmPocket
    ) -> (entry: Int, exit: Int, toss: TrackGeometry.Toss)? {
        let count = track.samples.count
        guard count > 0, track.toss.count == count, track.totalLength > 0 else { return nil }
        func inRun(_ index: Int) -> Bool {
            guard let toss = track.toss[index] else { return false }
            return toss.landing == next.sampleIndex && toss.side == pin.side
        }
        func forward(from index: Int) -> (next: Int, step: Double) {
            let next = (index + 1) % count
            var step = track.samples[next].arcLength - track.samples[index].arcLength
            if step <= 0 { step += track.totalLength }
            return (next, step)
        }
        func backward(from index: Int) -> (prev: Int, step: Double) {
            let prev = (index + count - 1) % count
            var step = track.samples[index].arcLength - track.samples[prev].arcLength
            if step <= 0 { step += track.totalLength }
            return (prev, step)
        }
        let pinArc = track.samples[pin.sampleIndex].arcLength
        var aheadLimit = track.samples[next.sampleIndex].arcLength - pinArc
        if aheadLimit < 0 { aheadLimit += track.totalLength }
        aheadLimit += TrackGeometry.bermLead + 0.4

        var idx = pin.sampleIndex
        var traveled = 0.0
        var exit: Int?
        while traveled <= aheadLimit {
            if inRun(idx) { exit = idx }
            if idx == next.sampleIndex { break }
            let hop = forward(from: idx)
            traveled += hop.step
            idx = hop.next
        }

        idx = pin.sampleIndex
        traveled = 0
        var entry: Int?
        let backLimit = 0.45
        while traveled <= backLimit {
            if inRun(idx) { entry = idx }
            let hop = backward(from: idx)
            traveled += hop.step
            idx = hop.prev
        }
        if entry == nil {
            idx = pin.sampleIndex
            traveled = 0
            while traveled <= aheadLimit {
                if inRun(idx) {
                    entry = idx
                    break
                }
                if idx == next.sampleIndex { break }
                let hop = forward(from: idx)
                traveled += hop.step
                idx = hop.next
            }
        }
        guard let exit, let entry, let toss = track.toss[exit] else { return nil }
        return (entry, exit, toss)
    }

    /// Flies one throw aim on the solved lip toward the next pin, without physics.
    public static func aimThrowFlight(
        on track: TrackGeometry,
        from pin: TrackGeometry.RhythmPocket,
        to next: TrackGeometry.RhythmPocket,
        aim: TrackBlueprint.ThrowAim
    ) -> TossFlight? {
        let launchIndex = takeoffIndex(on: track, pocket: pin)
        let sample = track.samples[launchIndex]
        let pitch = min(TrackGeometry.maxTossPitch, abs(aim.heading) * .pi / 180)
        let toss = TrackGeometry.Toss(
            side: pin.side,
            landing: next.sampleIndex,
            landingSide: next.side,
            strength: max(0.12, aim.strength),
            pitch: pitch
        )
        let configuration = TrackConfiguration()
        let radius = configuration.shipRadius
        let launch = sample.point + sample.normal * (pin.side.sign * (track.halfWidth(pin.side, index: launchIndex) - radius))
        let heading = throwAimDirection(aim, tangent: sample.tangent, normal: sample.normal)
        let landingIndex = halfwayDownLanding(on: track, pin: next.sampleIndex, side: next.side)
        let entry = track.samples[landingIndex]
        let landing = entry.point + entry.normal * (next.side.sign * (track.halfWidth(next.side, index: landingIndex) - radius))
        let path = curvedThrowPath(launch: launch, heading: heading, landing: landing)
        return TossFlight(toss: toss, launch: launch, heading: heading, path: path, landing: landing)
    }

    static func coastingThrowFlight(
        on track: TrackGeometry,
        from pin: TrackGeometry.RhythmPocket,
        to next: TrackGeometry.RhythmPocket,
        toss: TrackGeometry.Toss,
        launchIndex: Int
    ) -> TossFlight? {
        let sample = track.samples[launchIndex]
        let configuration = TrackConfiguration()
        let radius = configuration.shipRadius
        let launch = sample.point + sample.normal * (pin.side.sign * (track.halfWidth(pin.side, index: launchIndex) - radius))
        let throwDir = simd_normalize(
            sample.tangent * cos(toss.pitch) - sample.normal * (pin.side.sign * sin(toss.pitch))
        )
        guard simd_length_squared(throwDir) > 1e-9 else { return nil }
        let heading = throwDir
        let landingIndex = halfwayDownLanding(on: track, pin: next.sampleIndex, side: next.side)
        let entry = track.samples[landingIndex]
        let landing = entry.point + entry.normal * (next.side.sign * (track.halfWidth(next.side, index: landingIndex) - radius))
        let path = curvedThrowPath(launch: launch, heading: heading, landing: landing)
        return TossFlight(toss: toss, launch: launch, heading: heading, path: path, landing: landing)
    }

    /// Builder guideline when the engine sim does not leave the lip in time:
    /// same toss slab, a coasting path to the next pocket pin.
    public static func previewThrowFlight(
        on track: TrackGeometry,
        from pin: TrackGeometry.RhythmPocket,
        to next: TrackGeometry.RhythmPocket
    ) -> TossFlight? {
        guard let ramp = throwRampSamples(on: track, from: pin, to: next) else { return nil }
        let lip = takeoffIndex(on: track, pocket: pin)
        return coastingThrowFlight(on: track, from: pin, to: next, toss: ramp.toss, launchIndex: lip)
    }

    /// Map overlay and aim tuning: laid toss + coasting preview, no engine sim.
    public static func builderThrowFlightFast(
        on track: TrackGeometry,
        from pin: TrackGeometry.RhythmPocket,
        to next: TrackGeometry.RhythmPocket,
        aim: TrackBlueprint.ThrowAim? = nil
    ) -> TossFlight? {
        if let flown = previewThrowFlight(on: track, from: pin, to: next) { return flown }
        if let aim { return aimThrowFlight(on: track, from: pin, to: next, aim: aim) }
        return nil
    }

    /// Race-guideline quality: engine first, then the fast builder paths.
    public static func builderThrowFlight(
        on track: TrackGeometry,
        from pin: TrackGeometry.RhythmPocket,
        to next: TrackGeometry.RhythmPocket,
        aim: TrackBlueprint.ThrowAim? = nil
    ) -> TossFlight? {
        if let flown = tossFlight(on: track, from: pin, to: next) { return flown }
        return builderThrowFlightFast(on: track, from: pin, to: next, aim: aim)
    }

    /// The crest of a pocket: where its rail sticks out furthest. That is
    /// the takeoff the arrow is drawn from.
    public static func takeoffIndex(on track: TrackGeometry, pocket: TrackGeometry.RhythmPocket) -> Int {
        let count = track.samples.count
        let pin = pocket.sampleIndex
        let side = pocket.side
        var best = pin
        var bestWidth = track.halfWidth(side, index: pin)
        func consider(_ index: Int) {
            let width = track.halfWidth(side, index: index)
            if width > bestWidth + 1e-6 {
                bestWidth = width
                best = index
            }
        }
        func step(from: Int, to: Int) -> Double {
            var run = track.samples[to].arcLength - track.samples[from].arcLength
            if run <= 0 { run += track.totalLength }
            return run
        }
        var index = pin
        var walked = 0.0
        while walked < 2 {
            let next = (index + 1) % count
            if walked > 0.02, track.berm(side, at: next) < 0.08 { break }
            walked += step(from: index, to: next)
            index = next
            consider(index)
        }
        index = pin
        walked = 0
        while walked < 2 {
            let prev = (index + count - 1) % count
            if walked > 0.02, track.berm(side, at: prev) < 0.08 { break }
            walked += step(from: prev, to: index)
            index = prev
            consider(index)
        }
        return best
    }

    /// Halfway down the landing face: midway from where that pocket's berm
    /// starts upstream to the pin at the bottom of the valley.
    static func halfwayDownLanding(on track: TrackGeometry, pin: Int, side: RailSide) -> Int {
        let count = track.samples.count
        func step(from: Int, to: Int) -> Double {
            var run = track.samples[to].arcLength - track.samples[from].arcLength
            if run <= 0 { run += track.totalLength }
            return run
        }
        var index = pin
        var face = 0.0
        while face < 2.5 {
            let prev = (index + count - 1) % count
            if face > 0.02, track.berm(side, at: prev) < 0.08 { break }
            face += step(from: prev, to: index)
            index = prev
        }
        guard face > 1e-3 else { return pin }
        let target = face * 0.5
        var back = 0.0
        index = pin
        while back < target {
            let prev = (index + count - 1) % count
            let run = step(from: prev, to: index)
            if back + run >= target { return prev }
            back += run
            index = prev
        }
        return index
    }

    static func landingTarget(
        on track: TrackGeometry,
        pocket: TrackGeometry.RhythmPocket,
        side: RailSide,
        configuration: TrackConfiguration
    ) -> (point: SIMD2<Double>, tangent: SIMD2<Double>) {
        let index = halfwayDownLanding(on: track, pin: pocket.sampleIndex, side: side)
        let sample = track.samples[index]
        let point = sample.point + sample.normal * (side.sign * (track.halfWidth(side, index: index) - configuration.shipRadius))
        return (point, sample.tangent)
    }

    static func curvedThrowPath(launch: SIMD2<Double>, heading: SIMD2<Double>, landing: SIMD2<Double>) -> [SIMD2<Double>] {
        let span = simd_length(landing - launch)
        let steps = max(8, Int((span / 0.1).rounded(.up)))
        let unit = simd_length(heading) > 1e-9 ? simd_normalize(heading) : simd_normalize(landing - launch)
        let control = launch + unit * span * 0.55
        var path = [launch]
        for step in 1 ... steps {
            let t = Double(step) / Double(steps)
            let u = 1 - t
            let point = u * u * launch + 2 * u * t * control + t * t * landing
            path.append(point)
        }
        return path
    }

    static func landingMisalignment(_ flight: TossFlight, on track: TrackGeometry, pocket pin: TrackGeometry.RhythmPocket) -> Double {
        guard flight.path.count >= 2, let landed = flight.landing else { return .infinity }
        let configuration = TrackConfiguration()
        let target = landingTarget(on: track, pocket: pin, side: pin.side, configuration: configuration)
        let approach = flight.path[flight.path.count - 1] - flight.path[max(flight.path.count - 2, 0)]
        guard simd_length_squared(approach) > 1e-9 else { return .infinity }
        let fromAngle = atan2(approach.y, approach.x)
        let toAngle = atan2(target.tangent.y, target.tangent.x)
        var angleOff = fromAngle - toAngle
        angleOff = atan2(sin(angleOff), cos(angleOff))
        let centerOff = simd_length(landed - target.point) / max(0.12, track.halfWidth(pin.side, index: pin.sampleIndex))
        return abs(angleOff) + centerOff * 0.85
    }

    /// Cheap aim clamp for map drag on the current solved track (no geometry solve).
    public static func previewClampThrowAim(
        _ proposed: TrackBlueprint.ThrowAim,
        on track: TrackGeometry,
        from pin: TrackGeometry.RhythmPocket,
        to next: TrackGeometry.RhythmPocket,
        fallback: TrackBlueprint.ThrowAim
    ) -> TrackBlueprint.ThrowAim {
        func score(_ aim: TrackBlueprint.ThrowAim) -> Double {
            guard let flight = builderThrowFlightFast(on: track, from: pin, to: next, aim: aim) else { return .infinity }
            return landingMisalignment(flight, on: track, pocket: next)
        }
        var best = TrackBlueprint.Rhythm.quantized(proposed)
        var bestScore = score(best)
        for delta in stride(from: -30.0, through: 30.0, by: 5.0) where delta != 0 {
            var trial = proposed
            trial.heading += delta
            let quantized = TrackBlueprint.Rhythm.quantized(trial)
            let misalign = score(quantized)
            if misalign < bestScore {
                best = quantized
                bestScore = misalign
            }
        }
        for scale in [0.88, 0.94, 1.06, 1.12] {
            var trial = best
            trial.strength *= scale
            let quantized = TrackBlueprint.Rhythm.quantized(trial)
            let misalign = score(quantized)
            if misalign < bestScore {
                best = quantized
                bestScore = misalign
            }
        }
        if bestScore.isFinite { return best }
        return TrackBlueprint.Rhythm.quantized(fallback)
    }

    public static func adjustedThrowAim(
        proposed: TrackBlueprint.ThrowAim,
        fallback: TrackBlueprint.ThrowAim,
        link: Int,
        rhythmIndex: Int,
        blueprint: TrackBlueprint,
        from pin: TrackGeometry.RhythmPocket,
        to next: TrackGeometry.RhythmPocket
    ) -> TrackBlueprint.ThrowAim {
        func flown(_ aim: TrackBlueprint.ThrowAim) -> (TrackGeometry, TossFlight)? {
            var trial = blueprint
            guard trial.rhythms.indices.contains(rhythmIndex) else { return nil }
            var rhythm = trial.rhythms[rhythmIndex]
            guard var aims = rhythm.throwAims, aims.indices.contains(link) else { return nil }
            aims[link] = aim
            rhythm.throwAims = aims
            rhythm.syncPocketGeometryFromAims()
            trial.rhythms[rhythmIndex] = rhythm
            let geometry = TrackGeometry(blueprint: trial)
            guard let flight = builderThrowFlightFast(on: geometry, from: pin, to: next, aim: aim) else { return nil }
            return (geometry, flight)
        }
        func snap(_ aim: TrackBlueprint.ThrowAim) -> TrackBlueprint.ThrowAim {
            var best = TrackBlueprint.Rhythm.quantized(aim)
            var bestMisalign = flown(best).map { landingMisalignment($0.1, on: $0.0, pocket: next) } ?? .infinity
            for scale in [0.82, 0.9, 1.0, 1.1, 1.18] {
                for delta in stride(from: -25.0, through: 25.0, by: 5.0) {
                    var trial = aim
                    trial.heading += delta
                    trial.strength *= scale
                    let quantized = TrackBlueprint.Rhythm.quantized(trial)
                    guard let pair = flown(quantized) else { continue }
                    let misalign = landingMisalignment(pair.1, on: pair.0, pocket: next)
                    if misalign < bestMisalign {
                        best = quantized
                        bestMisalign = misalign
                    }
                }
            }
            return best
        }
        let proposedQ = TrackBlueprint.Rhythm.quantized(proposed)
        if flown(proposedQ) != nil { return snap(proposedQ) }
        let seeds = [proposedQ, TrackBlueprint.Rhythm.quantized(fallback), TrackBlueprint.ThrowAim(heading: 28, strength: 0.35)]
        for seed in seeds where flown(seed) != nil {
            return snap(seed)
        }
        for step in 1 ... 6 {
            let blend = Double(step) / 6
            let mixed = TrackBlueprint.ThrowAim(
                heading: proposedQ.heading * (1 - blend) + fallback.heading * blend,
                strength: proposedQ.strength * (1 - blend) + max(0.35, fallback.strength) * blend
            )
            let quantized = TrackBlueprint.Rhythm.quantized(mixed)
            if flown(quantized) != nil { return snap(quantized) }
        }
        return TrackBlueprint.Rhythm.quantized(fallback)
    }

    /// Ships on a grid built from `configuration`: the pilot and the rivals.
    public static func field(for configuration: TrackConfiguration) -> Int {
        1 + max(0, min(maximumRivals, configuration.rivalCount))
    }

    public mutating func updateConfiguration(_ newConfig: TrackConfiguration) {
        self.configuration = newConfig
    }

    public var countdownSecondsRemaining: Double { max(0, countdownRemaining) }

    public static func countdownSecondsRemaining(tick: UInt64, configuration: TrackConfiguration) -> Double {
        max(0, configuration.stagingSeconds + configuration.countdownSeconds - Double(tick) * configuration.stepDuration)
    }

    /// Red lights lit on the grid at `tick`: none while staging, then one
    /// to three. All three stay
    /// lit through the random hold, until the race goes green. Worked out
    /// from the tick alone, so a guest's lights match the host's.
    public static func redLights(tick: UInt64, configuration: TrackConfiguration) -> Int {
        let interval = max(configuration.stepDuration, configuration.countdownSeconds / 3)
        let seconds = Double(tick) * configuration.stepDuration - configuration.stagingSeconds
        guard seconds >= 0 else { return 0 }
        return max(1, min(3, Int(seconds / interval) + 1))
    }

    /// A fresh hold for the lights: long enough that nobody can count it.
    public static func randomStartHold() -> Double {
        Double.random(in: 0.25 ... 1.75)
    }

    /// Seconds until bolts and ropes are live, from what any board can see.
    public static func weaponsColdSecondsRemaining(state: TrackState, configuration: TrackConfiguration) -> Double {
        state.phase == .countdown
            ? configuration.weaponsColdSeconds
            : max(0, configuration.weaponsColdSeconds - state.elapsed)
    }

    /// No bolt or beam on the opening lap (Ian, 2026-10-28): the field gets
    /// a clean lap to sort itself out, and weapons arm for everyone the
    /// moment the leader starts lap two. A one-lap race keeps only the
    /// short `weaponsColdSeconds` lock. Read from laps alone, so a guest
    /// sees the same lock from any snapshot.
    public static func firstLapCold(_ state: TrackState) -> Bool {
        state.lapsToWin > 1 && state.phase != .finished && !state.cars.contains { $0.lapsCompleted >= 1 }
    }

    /// How long a rival takes to see the green: a fixed scatter per car and
    /// start, so a sharp pilot can beat most of the grid off the line.
    static func rivalReaction(car: Int, hold: Double) -> Double {
        let seed = sin(Double(car) * 12.9898 + hold * 78.233) * 43758.5453
        return 0.18 + 0.32 * (seed - seed.rounded(.down))
    }

    public mutating func step(input: PlayerInput) {
        step(inputs: [0: input])
    }

    mutating func step(input: PlayerInput, rivalInputs: [PlayerInput]?) {
        var inputs = [0: input]
        for (offset, rival) in (rivalInputs ?? []).enumerated() { inputs[offset + 1] = rival }
        step(inputs: inputs)
    }

    public mutating func step(inputs: [Int: PlayerInput]) {
        let dt = configuration.stepDuration
        if state.phase == .countdown {
            var events: [TrackEvent] = []
            countdownRemaining -= dt
            if countdownRemaining <= 0 {
                countdownRemaining = 0
                state.phase = .racing
                goGreen(inputs: inputs, events: &events)
            }
            advanceClock()
            state.tick &+= 1
            lastEvents = events
            return
        }

        var events: [TrackEvent] = []
        state.elapsed += dt
        if weaponsColdTicks > 0 { weaponsColdTicks -= 1 }
        var controls: [PlayerInput] = []
        let snapshot = state
        for index in state.cars.indices {
            if let input = inputs[index], state.cars[index].finishSeconds == nil {
                controls.append(input)
            } else if index >= humanSeats, !state.cars[index].wrecked, state.cars[index].finishSeconds == nil {
                let trigger = triggers.indices.contains(index) ? triggers[index] : Trigger()
                let context = BotContext(track: track, configuration: configuration, state: snapshot,
                    carIndex: index, weaponCooldownTicks: trigger.cooldown, weaponsCold: weaponsCold)
                let decision = botDrivers[index].decide(context)
                controls.append(decision.input)
            } else {
                botDrivers[index].reset()
                controls.append(state.cars[index].wrecked ? .idle(tick: state.tick) : Self.paceCommand(
                    track: track, car: state.cars[index], configuration: configuration,
                    pace: configuration.rivalPace, tick: state.tick))
            }
        }
        launch(inputs: inputs, controls: &controls, events: &events)
        relight(inputs: inputs, controls: &controls, events: &events)
        for index in state.cars.indices {
            integrate(car: index, control: controls[index])
        }
        // Every shooter still flying fires, even once the host's own race is
        // over: a guest's pads must not go dead because car 0 finished or
        // blew up. The autopilot holds its own fire off the flag.
        fireWeapons(controls: controls, events: &events)
        haulRopes(events: &events)
        flyBolts(events: &events)
        resolveShipContacts(events: &events)
        for index in state.cars.indices {
            settle(car: index, events: &events)
        }
        for index in state.cars.indices where Self.wornOut(state.cars[index], configuration: configuration) {
            wreck(index, at: state.cars[index].position, events: &events)
        }
        for event in events {
            if case let .impact(car, share) = event, share >= 0.5, botDrivers.indices.contains(car) {
                botDrivers[car].noteImpact(at: state.elapsed)
            }
        }
        advanceClock()
        state.tick &+= 1
        lastEvents = events
    }

    /// Books this tick's real seconds at the clock it flew at, then eases the
    /// clock toward `timeScaleTarget`. Deterministic from the state, so a
    /// guest reads the same clock off the snapshot.
    private mutating func advanceClock() {
        let dt = configuration.stepDuration
        let scale = max(0.05, state.timeScale)
        state.slowSeconds += dt * (1 / scale - 1)
        state.timeScale = Self.eased(state.timeScale, toward: timeScaleTarget, configuration: configuration)
    }

    /// Half speed: the clock on this track's sharpest bend.
    public static let cornerClock = 0.5

    /// One tick of the clock's ease: a plain exponential follow with a
    /// `clockEaseSeconds` time constant, so the clock never starts or stops
    /// changing with a jolt -- not at a bend, and not online when another
    /// pilot's road takes over the clock or a pilot drops out.
    static func eased(_ scale: Double, toward target: Double, configuration: TrackConfiguration) -> Double {
        let follow = 1 - exp(-configuration.stepDuration / max(configuration.stepDuration, configuration.clockEaseSeconds))
        return scale + (target - scale) * follow
    }

    /// The clock this tick eases toward. Straightness of the road under every
    /// pilot still racing (bots never count): 1 is full speed, 0 is half
    /// speed. The pilot in the tighter bend sets the pace, so nobody's
    /// corner is sped up alone.
    public var timeScaleTarget: Double {
        Self.timeScaleTarget(state: state, track: track, configuration: configuration, pilots: humanSeats)
    }

    public static func timeScaleTarget(state: TrackState, track: TrackGeometry, configuration: TrackConfiguration, pilots: Int) -> Double {
        guard configuration.sprintStraights, state.phase == .racing else { return configuration.baseSpeed }
        var share = 1.0
        var racing = false
        for index in 0 ..< min(pilots, state.cars.count) {
            let car = state.cars[index]
            guard !car.wrecked, car.finishSeconds == nil else { continue }
            racing = true
            let strength: Double
            if track.sprintZone.indices.contains(car.sampleIndex) {
                strength = track.sprintZone[car.sampleIndex]
            } else {
                strength = 0
            }
            share = min(share, strength)
        }
        guard racing else { return configuration.baseSpeed }
        let span = configuration.sprintSpeed - Self.cornerClock
        return Self.cornerClock + span * share
    }

    /// Every ship is in: over the line or wrecked. Nothing left to race.
    public var isSettled: Bool {
        state.cars.allSatisfy { $0.finishSeconds != nil || $0.wrecked }
    }

    /// Races the rest of the field with nobody on the pads -- bots on their
    /// line, any pilot's car on autopilot -- until every ship is in or
    /// `maxTicks` are spent. A pilot who wrecked in the lead is passed by
    /// everyone who would have passed them, and takes whatever is left.
    /// Returns the finishes and wrecks it produced, in order; laps, strikes
    /// and shots along the way are not worth announcing at this speed.
    @discardableResult
    public mutating func runToFinish(maxTicks: Int) -> [TrackEvent] {
        var produced: [TrackEvent] = []
        var spent = 0
        while state.phase != .countdown, !isSettled, spent < maxTicks {
            step(inputs: [:])
            spent += 1
            for event in lastEvents {
                switch event {
                case .carFinished, .carWrecked: produced.append(event)
                default: break
                }
            }
        }
        return produced
    }

    /// The lights go green: anyone already on the gas jumped it, everyone
    /// else is timed to their first press, and weapons stay cold a while.
    private mutating func goGreen(inputs: [Int: PlayerInput], events: inout [TrackEvent]) {
        let dt = configuration.stepDuration
        weaponsColdTicks = Int((configuration.weaponsColdSeconds / dt).rounded())
        firstLapLock = true
        launches = state.cars.indices.map { index in
            var launch = Launch()
            if let input = inputs[index] {
                if input.thrust {
                    launch.flooded = true
                    events.append(.launch(car: index, grade: .jumped, reaction: 0))
                } else {
                    launch.watching = true
                }
            } else {
                launch.holdUntil = Self.rivalReaction(car: index, hold: startHold)
            }
            return launch
        }
    }

    /// The first seconds of a race: a flooded jump start burns nothing
    /// until it is pumped back to life, rivals wait out their reaction, and
    /// every ship's first press is timed and paid out along the nose.
    private mutating func launch(inputs: [Int: PlayerInput], controls: inout [PlayerInput], events: inout [TrackEvent]) {
        guard !launches.isEmpty else { return }
        for index in controls.indices where index < launches.count {
            if launches[index].flooded {
                // Pumps are read off the raw pad: the burn below is cut.
                let gas = inputs[index]?.thrust ?? false
                if gas, !launches[index].gasWasOn { launches[index].pumps += 1 }
                launches[index].gasWasOn = gas
                let pumped = launches[index].pumps >= configuration.relightPumps
                    && state.elapsed >= configuration.jumpStartStallSeconds
                if pumped || state.elapsed >= configuration.relightAutoSeconds {
                    launches[index].flooded = false
                    events.append(.relit(car: index))
                } else {
                    controls[index].thrust = false
                }
                continue
            }
            if inputs[index] == nil, launches[index].holdUntil > 0 {
                // A rival goes on its reaction, and is paid for it like
                // anyone: the field strings out off the line.
                if state.elapsed < launches[index].holdUntil {
                    controls[index].thrust = false
                    continue
                }
                let reaction = launches[index].holdUntil
                launches[index].holdUntil = 0
                pay(launch: index, reaction: reaction, events: &events)
                continue
            }
            // A seat with no pads at the green that has them now (a late
            // guest) launches as a pilot would have: unpaid, and never later.
            launches[index].holdUntil = 0
            guard launches[index].watching, inputs[index] != nil else { continue }
            if controls[index].thrust {
                launches[index].watching = false
                pay(launch: index, reaction: Self.launchReaction(heard: state.elapsed, reported: inputs[index]?.launchReaction), events: &events)
            } else if state.elapsed > configuration.launchWindowSeconds {
                launches[index].watching = false
            }
        }
        if launches.allSatisfy({ !$0.flooded && !$0.watching && $0.holdUntil == 0 }) {
            launches = []
        }
    }

    /// A zapped holder's engine floods, timed from the zap.
    mutating func flood(_ car: Int) {
        zapFloods[car] = ZapFlood(since: state.elapsed)
        // Fried: no steering either until the engine is back.
        state.cars[car].stunSeconds = configuration.zapRelightSeconds
    }

    /// A zapped engine burns nothing until it is pumped back to life past
    /// `zapStallSeconds`, or catches on its own at `zapRelightSeconds` (a
    /// bot never pumps).
    private mutating func relight(inputs: [Int: PlayerInput], controls: inout [PlayerInput], events: inout [TrackEvent]) {
        for (index, var flood) in zapFloods where controls.indices.contains(index) {
            let gas = inputs[index]?.thrust ?? false
            if gas, !flood.gasWasOn { flood.pumps += 1 }
            flood.gasWasOn = gas
            let out = state.elapsed - flood.since
            let pumped = flood.pumps >= configuration.relightPumps && out >= configuration.zapStallSeconds
            if pumped || out >= configuration.zapRelightSeconds {
                zapFloods[index] = nil
                state.cars[index].stunSeconds = 0
                events.append(.relit(car: index))
            } else {
                zapFloods[index] = flood
                controls[index].thrust = false
            }
        }
    }

    /// Most of a round trip a guest's own timing may take off the host's.
    public static let launchLatencyCredit = 0.3

    /// A launch timed as the pilot saw it: the guest's own reaction, taken
    /// off when its press reached the host by no more than
    /// `launchLatencyCredit`, so a claimed reaction never beats a round
    /// trip it did not have. No report (the host, solo) is the host's clock.
    public static func launchReaction(heard: Double, reported: Double?) -> Double {
        guard let reported, reported.isFinite else { return heard }
        return min(heard, max(reported, heard - launchLatencyCredit, 0))
    }

    private mutating func pay(launch index: Int, reaction: Double, events: inout [TrackEvent]) {
        let boost = configuration.launchBoost(reaction: reaction)
        guard boost > 0 else { return }
        let car = state.cars[index]
        state.cars[index].velocity += SIMD2(cos(car.heading), sin(car.heading)) * boost
        let grade: LaunchGrade = reaction <= configuration.launchPerfectSeconds ? .perfect
            : reaction <= configuration.launchGoodSeconds ? .good : .late
        events.append(.launch(car: index, grade: grade, reaction: reaction))
    }

    private mutating func integrate(car index: Int, control: PlayerInput) {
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
        let limit = track.halfWidth(side, index: car.sampleIndex, deformation: deformation) - configuration.shipRadius
        let gap = limit - abs(car.railOffset)
        return 1 - TrackGeometry.smoothstep(0, configuration.shipRadius, gap)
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
        max(wallGrip(car, track: track, configuration: configuration, deformation: deformation),
            hillHeight(offset: car.railOffset, index: car.sampleIndex, track: track).height)
    }

    static let reseatSpeed = 0.08

    /// Gentle mid-air nudge toward the next pocket's landing line.
    static func tossLandingAssist(_ ship: CarState, track: TrackGeometry, configuration: TrackConfiguration) -> CarState {
        var car = ship
        guard configuration.tossLandingAssist > 0, !car.wrecked, car.speed > 0.12 else { return car }
        let placement = track.placement(of: car.position, near: car.sampleIndex)
        let left = track.halfWidth(.left, at: placement) - placement.offset - configuration.shipRadius
        let right = track.halfWidth(.right, at: placement) + placement.offset - configuration.shipRadius
        guard left > 0.04, right > 0.04 else { return car }
        let reach = configuration.tossLandingAssistReach
        let count = track.samples.count
        for step in 0 ..< 28 {
            let idx = (placement.sampleIndex + step) % count
            guard let toss = track.toss[idx], toss.landing != idx else { continue }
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

    static func fly(_ ship: CarState, control: PlayerInput, configuration: TrackConfiguration, wallGrip: Double = 0) -> CarState {
        let dt = configuration.stepDuration
        let turnRate = configuration.torqueRate * configuration.turnBoost
        var car = ship
        guard !car.wrecked else {
            car.velocity = .zero
            car.spin = 0
            car.thrusting = false
            car.retroing = false
            car.counterBurnHeld = false
            return car
        }
        let power = configuration.power(damage: car.damage)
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
        if car.spin != 0 {
            car.heading += car.spin * dt
            car.spin *= max(0, 1 - configuration.spinDecay * dt)
            if abs(car.spin) < 0.01 { car.spin = 0 }
        }
        let nose = SIMD2(cos(car.heading), sin(car.heading))
        let gear = Gearbox.scales(for: control.gear)
        var acceleration = SIMD2<Double>(0, 0)
        if control.thrust {
            acceleration += nose * (configuration.thrustAcceleration * gear.thrust * power)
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
        if car.counterBurnHeld, control.thrust, !ship.thrusting {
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
        if control.tractor {
            acceleration -= nose * (configuration.retroAcceleration * power)
        }
        let speed = simd_length(car.velocity)
        // Drag is the burn's limit, not a brake: off the gas a ship coasts
        // with no loss at all up to full-burn terminal, so lifting to throw
        // a bolt costs nothing (Ian, 2026-10-17: "zero drag" off the gas).
        // Only speed past terminal -- a kicker, a launch, a slope -- still
        // bleeds back while coasting.
        let cruise = configuration.cruiseSpeed * power * gear.cruise
        // Coasting still bleeds only past today's terminal. A taller gear
        // holds its extra speed while the burn is on; lifting does not
        // start dragging until the ship is already past full-burn terminal.
        let limit = control.thrust ? cruise : cruise + configuration.thrustAcceleration * power / configuration.dragRate
        if speed > limit {
            acceleration -= car.velocity / speed * ((speed - limit) * configuration.dragRate)
        }
        car.velocity += acceleration * dt
        let travelSpeed = simd_length(car.velocity)
        // Thruster-Dependent Grip (Decoupled Rotation): Drift adjustment ONLY bites if thrust is active!
        if configuration.driftGrip > 0, travelSpeed > 0.05, !control.tractor, control.thrust {
            let travel = atan2(car.velocity.y, car.velocity.x)
            var slip = car.heading - travel
            slip = atan2(sin(slip), cos(slip))
            if abs(slip) < .pi / 2 {
                let turning = control.torque == 0 ? slip : control.torque
                let allowance = slip * turning >= 0 ? configuration.tailSlip : configuration.noseSlip
                let excess = abs(slip) - allowance
                if excess > 0 {
                    let swing = min(excess, configuration.driftGrip * configuration.driftRate * configuration.grip(damage: car.damage) * dt) * (1 - min(1, wallGrip))
                    let turned = travel + (slip > 0 ? swing : -swing)
                    car.velocity = SIMD2(cos(turned), sin(turned)) * travelSpeed
                }
            }
        }
        car.position += car.velocity * dt
        car.thrusting = control.thrust
        car.retroing = control.tractor
        return car
    }

    // MARK: Contact

    private mutating func resolveShipContacts(events: inout [TrackEvent]) {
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

    private var crashOutLive: Bool { Self.crashOutLive(configuration, phase: state.phase) }

    static func crashOutLive(_ configuration: TrackConfiguration, phase: RacePhase) -> Bool {
        configuration.crashOutEnabled && phase != .countdown
    }

    /// A hull worn to nothing wrecks, when the race says so.
    static func wornOut(_ car: CarState, configuration: TrackConfiguration) -> Bool {
        configuration.wreckAtFullDamage && car.damage >= 0.999 && !car.wrecked && car.finishSeconds == nil
    }

    /// A stunned ship cannot brace: either one stunned lowers the limit.
    private func shipCrashLimit(_ a: Int, _ b: Int) -> Double {
        configuration.crashOutClosingSpeed
            * (state.cars[a].stunSeconds > 0 || state.cars[b].stunSeconds > 0 ? configuration.stunCrashScale : 1)
    }

    /// Crash Out: both still racing, and they met too hard -- head-on,
    /// T-bone or rear-end alike.
    private func crashesOut(_ a: Int, _ b: Int, closing: Double) -> Bool {
        crashOutLive
            && closing > shipCrashLimit(a, b)
            && state.cars[a].finishSeconds == nil && state.cars[b].finishSeconds == nil
    }

    /// Crash Out: the ship's rail hits this tick, each scored against the
    /// limit; one over it blows the ship up where it hit. A kicker's launch
    /// (angle 0) drove into nothing and never counts.
    private mutating func scoreRailHits(of index: Int, in tickEvents: [TrackEvent], events: inout [TrackEvent]) {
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
    private mutating func settle(car index: Int, events: inout [TrackEvent]) {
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
            let holdScale = track.bermHoldScale(side, at: placement.sampleIndex)
            let squish = track.bermSquish(side, at: placement.sampleIndex)
            let outward = track.railOutward(side, at: placement, deformation: deformation)
            car.position = placement.closest + placement.normal * (side.sign * limit)
            var into = simd_dot(car.velocity, outward)
            if b > 0, squish > 0, into > 0 {
                let spring = min(into, squish * configuration.bermSpring * holdScale)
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
           track.halfWidth(toss.side, at: placement, deformation: deformation) - toss.side.sign * placement.offset
               >= configuration.shipRadius * 1.5 {
            let speed = car.speed
            if speed > 1e-6, let heading = Self.tossHeading(toss, travel: car.velocity, tangent: placement.tangent, normal: placement.normal) {
                car.velocity = heading * speed * (1 + Self.tossBoost * toss.strength)
                // Still over the berm it left: its cap must not take the boost back.
                bermCap = max(bermCap, car.speed)
            }
        }
        car.sampleIndex = placement.sampleIndex
        car.railOffset = placement.offset

        // A wall holds a ship riding it -- a berm up to `bermHold`, a plain
        // rail harder, up to `railHold` -- drawing the hull back onto itself
        // without costing it speed. The outside wall of a bend already holds
        // a ship by the turn alone, so the hold only makes up what the turn
        // does not: whatever the corner, a burn aimed off the wall harder
        // than the hold peels the ship away.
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
    private static func alignAlongRail(_ car: inout CarState, outward: SIMD2<Double>, berm: Double, configuration: TrackConfiguration) {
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
    private static func strike(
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

    // MARK: Pace ships

    public static func pace(forCar index: Int, base: Double) -> Double {
        base
    }

    /// One lane per car, so a full grid does not stack into one line. The
    /// table has to cover the whole field -- it wraps, and two ships sharing
    /// a lane is two ships shouldering each other all race.
    public static func laneBias(forCar index: Int) -> Double {
        [0, 0, 0.5, -0.5, 0.25, -0.25, 0.7, -0.7][index % 8]
    }

    /// The line a pace ship flies, as a pure function of the track and the
    /// ship on it. Planned in acceleration space: ask for a velocity -- down
    /// the road, at whatever the corners ahead allow, toward its lane --
    /// subtract the velocity it has, and point the nose at the difference.
    public static func paceCommand(
        track: TrackGeometry,
        car: CarState,
        configuration: TrackConfiguration,
        pace: Double,
        laneBias: Double = 0,
        traffic: [CarState] = [],
        tick: UInt64,
        targetOffset: Double? = nil
    ) -> PlayerInput {
        let placement = track.placement(of: car.position, near: car.sampleIndex)
        let count = track.samples.count
        let power = configuration.power(damage: car.damage)
        // A damaged ship plans on the engine it has, or it takes corners it
        // can no longer hold and wrecks itself further.
        let thrust = configuration.thrustAcceleration * power
        let terminal = configuration.cruiseSpeed * power + thrust / configuration.dragRate
        // Flat out from a pace a little over one: nothing but drag holds a
        // ship back on a straight, so a pace ship that lifts short of
        // terminal is just slow.
        let topSpeed = min(configuration.paceTopSpeed * pace, terminal)
        // Cornering is rate-limited, not force-limited: the path swings after
        // the nose at up to `driftGrip * driftRate`, plus what a sideways burn
        // adds, with no v-squared anywhere. The old square-root law braked
        // to 1.1 for bends the ship could hold at 1.9.
        let turnRate = configuration.driftGrip * configuration.driftRate * configuration.grip(damage: car.damage)
        let margin = turnShare * pace
        let shedding = max(0.1, configuration.retroAcceleration * power)

        // How fast it may go here: for every bend ahead, the speed it could
        // hold there plus what it could shed on the way.
        var wanted = topSpeed
        var index = placement.sampleIndex
        var ahead = 0.0
        while ahead < brakingHorizon {
            let bend = abs(track.curvature[index])
            if bend > 1e-6 {
                let corner = min(topSpeed, (margin * turnRate + ((margin * turnRate) * (margin * turnRate) + 4 * bend * margin * thrust).squareRoot()) / (2 * bend))
                wanted = min(wanted, (corner * corner + 2 * shedding * ahead).squareRoot())
            }
            ahead += track.segmentLength[index]
            index = (index + 1) % count
        }
        wanted = max(wanted, topSpeed * 0.25)

        // Aim down the road, but not so far that the chord across the
        // sharpest bend ahead cuts more than a third of the narrowest lane.
        var lookahead = 0.10 + 0.28 * (wanted / max(topSpeed, 1e-6))
        var sharpest = 0.0
        var narrowest = track.minimumHalfWidth(at: placement.sampleIndex)
        index = placement.sampleIndex
        ahead = 0
        while ahead < lookahead {
            sharpest = max(sharpest, abs(track.curvature[index]))
            narrowest = min(narrowest, track.minimumHalfWidth(at: index))
            ahead += track.segmentLength[index]
            index = (index + 1) % count
        }
        if sharpest > 1e-6 {
            lookahead = max(0.08, min(lookahead, (8 * (narrowest / 3) / sharpest).squareRoot()))
        }
        let targetIndex = track.index(from: placement.sampleIndex, advancing: lookahead)
        let targetSample = track.samples[targetIndex]
        let room = max(0, track.minimumHalfWidth(at: targetIndex) - configuration.shipRadius - 0.02)

        // The line: cut to the inside of the bends ahead, the harder the
        // faster the pace. Hugging the inside is the shortest way round, and
        // it is what a pilot who beats the field does. Measured against the
        // narrowest road on the way to the aim point, not just at it -- on
        // omega's tight esses, cutting to the aim point's width put ships
        // into the inside rail. Clean to 0.8 across the catalogue; wrecking
        // on omega by 0.9.
        var turning = 0.0
        index = placement.sampleIndex
        ahead = 0
        while ahead < apexWindow {
            turning += track.curvature[index] * track.segmentLength[index]
            ahead += track.segmentLength[index]
            index = (index + 1) % count
        }
        let inside = max(-1, min(1, turning / apexFullTurn))
        let apex = min(apexMost, max(0, (pace - 0.85) * 1.2))
        let apexRoom = max(0, min(track.minimumHalfWidth(at: targetIndex), narrowest) - configuration.shipRadius - 0.02)
        var aim = targetOffset.map { max(-1, min(1, $0)) * room }
            ?? (laneBias * (1 - apex) * room + inside * apex * apexRoom)

        // Traffic: go round on the side with more road, or queue where there
        // is no road to go round on.
        let singleFile = track.minimumHalfWidth(at: targetIndex) < 0.105
        for other in traffic where track.sameLevel(car.sampleIndex, other.sampleIndex) {
            let gap = other.position - car.position
            let along = simd_dot(gap, placement.tangent)
            guard along > 0, along < 0.4 else { continue }
            let across = simd_dot(gap, placement.normal)
            guard abs(across) < configuration.shipRadius * 2.6 else { continue }
            if singleFile {
                if along < 0.22 {
                    wanted = min(wanted, simd_length(other.velocity) + 0.05)
                }
            } else {
                let otherOffset = placement.offset + across
                let dodge = configuration.shipRadius * 2.4
                aim = otherOffset < 0 ? max(aim, otherOffset + dodge) : min(aim, otherOffset - dodge)
            }
        }
        // Islands: steer round on the side with more road, from well
        // before one until its tail is past.
        let here = track.samples[placement.sampleIndex].arcLength
        for block in track.blocks where track.sameLevel(car.sampleIndex, block.sampleIndex) {
            var gap = track.samples[block.sampleIndex].arcLength - here
            gap -= track.totalLength * (gap / track.totalLength).rounded(.down)
            if gap > track.totalLength / 2 { gap -= track.totalLength }
            guard gap < block.reach + islandLookahead, gap > -block.reach else { continue }
            let clear = block.radius + configuration.shipRadius + islandMargin
            let low = block.offset - clear
            let high = block.offset + clear
            guard aim > low, aim < high else { continue }
            aim = room - high >= low + room ? high : low
        }
        aim = max(-room, min(room, aim))
        let target = targetSample.point + targetSample.normal * aim

        var toward = target - car.position
        let reach = simd_length(toward)
        toward = reach > 1e-9 ? toward / reach : placement.tangent
        let nose = SIMD2(cos(car.heading), sin(car.heading))
        // Under the speed it wants, ask for more than that. Asking for
        // exactly `wanted` leaves only the sideways correction in the burn as
        // the ship gets there, so the nose swung across the road and the
        // thrust went into it.
        let flat = wanted >= terminal * 0.999
        let speed = simd_length(car.velocity)
        var burn = (toward * (flat || speed < wanted ? wanted * underAsk : wanted) - car.velocity) * velocityGain
        if simd_length(burn) < 1e-9 { burn = nose }

        let wantHeading = atan2(burn.y, burn.x)
        var headingError = wantHeading - car.heading
        headingError = atan2(sin(headingError), cos(headingError))
        let perTick = configuration.torqueRate * configuration.turnBoost
            * configuration.steering(damage: car.damage) * configuration.stepDuration
        let torque = max(-1, min(1, headingError / max(perTick, 1e-9)))

        // Burn whenever it is under the speed it wants. The deadband alone
        // cut the engine ~0.29 short of `wanted`, so a pace ship never
        // reached its own top speed.
        let push = simd_dot(nose, burn)
        let lit = abs(headingError) < 1.0 && (push > thrust * thrustDeadband || speed < wanted * 0.98 || flat)
        // Retro pushes back along the nose, so it only brakes a ship whose
        // nose is still down its path.
        let retro = !lit
            && speed > wanted * 1.1
            && simd_dot(nose, car.velocity) > 0

        return PlayerInput(tick: tick, torque: torque, thrust: lit, fire: false, tractor: retro)
    }

    /// How far ahead of an island a pace ship starts steering round it, and
    /// how much room it leaves it.
    static let islandLookahead = 1.2
    static let islandMargin = 0.03

    /// Share of the path's turn rate a pace-one ship plans a corner on.
    private static let turnShare = 0.67
    private static let underAsk = 1.5
    /// Road looked down for the bends to cut, and the turn over it that
    /// counts as a whole bend.
    private static let apexWindow = 0.6
    private static let apexFullTurn = 0.4
    private static let apexMost = 0.8
    private static let brakingHorizon = 0.9
    private static let velocityGain = 3.2
    private static let thrustDeadband = 0.34
}
