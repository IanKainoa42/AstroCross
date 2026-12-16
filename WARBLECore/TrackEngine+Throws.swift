import Foundation
import simd

extension TrackEngine {
    /// Speed a full toss adds as it throws a ship off the lip (10%),
    /// scaled by the toss's strength.
    public static let tossBoost = 0.1
    /// Once, a cutout's lip shoved a ship along its aim. No longer: a
    /// ride line only shows where a jump would go (`rideThrow` adds
    /// nothing). The number is kept for old call sites and tests.
    public static let rideKick = 0.3

    /// A cutout's lip adds nothing: the ship leaves with the velocity it
    /// came with and flies on plain physics (Ian 2026-12-09: no line may
    /// guide or assist). Kept so the engine and the builder's flown arrow
    /// share one call.
    public static func rideThrow(_ toss: TrackGeometry.Toss, velocity: SIMD2<Double>, tangent: SIMD2<Double>, normal: SIMD2<Double>) -> SIMD2<Double> {
        velocity
    }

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
            // A ride toss reads the rail snapped, as `settle` does for it.
            let width = toss.ride
                ? track.halfWidth(pin.side, index: at.sampleIndex, deformation: race.state.deformation)
                : track.halfWidth(pin.side, at: at, deformation: race.state.deformation)
            return (width - pin.side.sign * at.offset, at)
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
                    // The arrow's tail is the lip itself, the rail point
                    // the ship came off, not the hull centre half a hull
                    // inside it.
                    let lip = track.railPoint(pin.side, index: now.placement.sampleIndex)
                    launch = lip
                    heading = thrown.velocity / thrown.speed
                    path.append(lip)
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

    /// Each ride-line cutout's throw as the race flies it, for the builder's
    /// arrow and guideline. Cutouts the engine never throws off are left out.
    public static func rideTossFlights(on track: TrackGeometry) -> [TossFlight] {
        track.rideCutouts.enumerated().compactMap { number, cutout in
            guard let toss = (cutout.peak ... cutout.peak + track.samples.count).lazy
                .compactMap({ track.toss[$0 % track.samples.count] }).first(where: { $0.ride && $0.side == cutout.side }) else { return nil }
            let pin = TrackGeometry.RhythmPocket(rhythm: -1, pocket: number, side: cutout.side, sampleIndex: cutout.peak)
            let next = TrackGeometry.RhythmPocket(rhythm: -1, pocket: number + 1, side: toss.landingSide, sampleIndex: toss.landing)
            let exit = faceLaunchIndex(on: track, side: cutout.side, near: cutout.peak, speed: TrackConfiguration().cruiseSpeed)
            return coastingThrowFlight(on: track, from: pin, to: next, toss: toss, launchIndex: exit)
        }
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

    /// Where a ship thrown off `launch` along `heading` really goes: a
    /// straight run, because a ship off the gas coasts with no drag and
    /// nothing steers it. Marches on until it meets the rail across the
    /// road from `from`, or runs out of road. The builder's guideline for
    /// a jump is this, so it only shows what plain physics does.
    static func coastPath(
        on track: TrackGeometry,
        launch: SIMD2<Double>,
        heading: SIMD2<Double>,
        from side: RailSide,
        hint: Int
    ) -> (path: [SIMD2<Double>], landing: SIMD2<Double>?) {
        let radius = TrackConfiguration().shipRadius
        let direction = simd_length(heading) > 1e-9 ? simd_normalize(heading) : SIMD2(1, 0)
        let step = 0.02
        var path = [launch]
        var at = launch
        var near = hint
        for _ in 0 ..< 250 {
            at += direction * step
            let placement = track.placement(of: at, near: near)
            near = placement.sampleIndex
            path.append(at)
            let far: RailSide = placement.offset >= 0 ? .left : .right
            if far != side, abs(placement.offset) >= track.halfWidth(far, at: placement) - radius - 1e-3 {
                return (path, at)
            }
        }
        return (path, nil)
    }

    /// Previews one throw aim on the solved lip toward the next pin: the
    /// straight coast plain physics gives it, no engine run.
    public static func aimThrowFlight(
        on track: TrackGeometry,
        from pin: TrackGeometry.RhythmPocket,
        to next: TrackGeometry.RhythmPocket,
        aim: TrackBlueprint.ThrowAim
    ) -> TossFlight? {
        let launchIndex = faceLaunchIndex(on: track, pocket: pin, speed: TrackConfiguration().cruiseSpeed)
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
        let launch = track.railPoint(pin.side, index: launchIndex)
        let heading = throwAimDirection(aim, tangent: sample.tangent, normal: sample.normal)
        let landingIndex = halfwayDownLanding(on: track, pin: next.sampleIndex, side: next.side)
        let entry = track.samples[landingIndex]
        let target = entry.point + entry.normal * (next.side.sign * (track.halfWidth(next.side, index: landingIndex) - radius))
        // Plain physics from the aim as it is now (a drag is ahead of the
        // solved track): the ship coasts straight off the lip.
        let coast = coastPath(on: track, launch: launch, heading: heading, from: pin.side, hint: launchIndex)
        let path = coast.path
        let landing = coast.landing ?? target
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
        let launch = track.railPoint(pin.side, index: launchIndex)
        let throwDir = simd_normalize(
            sample.tangent * cos(toss.pitch) - sample.normal * (pin.side.sign * sin(toss.pitch))
        )
        guard simd_length_squared(throwDir) > 1e-9 else { return nil }
        let heading = throwDir
        let landingIndex = halfwayDownLanding(on: track, pin: next.sampleIndex, side: next.side)
        let entry = track.samples[landingIndex]
        let target = entry.point + entry.normal * (next.side.sign * (track.halfWidth(next.side, index: landingIndex) - radius))
        // Plain physics: a straight coast off the lip. The curve laid with
        // the track places the pockets; it never steers a ship.
        let coast = coastPath(on: track, launch: launch, heading: heading, from: pin.side, hint: launchIndex)
        let path = coast.path
        let landing = coast.landing ?? target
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
        let exit = faceLaunchIndex(on: track, pocket: pin, speed: TrackConfiguration().cruiseSpeed)
        return coastingThrowFlight(on: track, from: pin, to: next, toss: ramp.toss, launchIndex: exit)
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

    /// The crest of a pocket: where its rail sticks out furthest. A ship
    /// does not leave from here. The line leaves the face below it
    /// (`faceLaunchIndex`).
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

    /// Where the line leaves a jump: on the face that climbs into the crest,
    /// never on the crest itself. A ship comes off on a line parallel to its
    /// travel that touches that face. Faster sits higher up the face; full
    /// speed still stops short of the crest, because past the face the line
    /// would be leaving from open air.
    public static func faceLaunchIndex(on track: TrackGeometry, side: RailSide, near crest: Int, speed: Double) -> Int {
        let count = track.samples.count
        guard count > 2, track.samples.indices.contains(crest) else { return crest }
        func step(from: Int, to: Int) -> Double {
            var run = track.samples[to].arcLength - track.samples[from].arcLength
            if run <= 0 { run += track.totalLength }
            return run
        }
        // Upstream of the crest, while the rail is still climbing into it.
        var face: [Int] = []
        var index = crest
        var walked = 0.0
        let crestWidth = track.halfWidth(side, index: crest)
        while walked < 2.5, face.count < count - 1 {
            let prev = (index + count - 1) % count
            if walked > 0.02 {
                let width = track.halfWidth(side, index: prev)
                if width > crestWidth + 1e-4 { break }
                let stillFace = track.berm(side, at: prev) >= 0.05 || track.rideOpens(side, at: prev)
                if !stillFace, width + 1e-3 < crestWidth { break }
            }
            walked += step(from: prev, to: index)
            index = prev
            if index == crest { break }
            face.append(index)
        }
        guard face.count > 1 else { return face.first ?? (crest + count - 1) % count }
        let terminal = max(0.2, TrackConfiguration().terminalSpeed)
        let pace = min(1, max(0, speed / terminal))
        // 0.35 of the way up at a crawl, 0.90 at full speed. 1 would be the crest.
        let height = 0.35 + 0.55 * pace
        let slot = Int(((1 - height) * Double(face.count - 1)).rounded())
        return face[min(face.count - 1, max(0, slot))]
    }

    /// The face a pocket's line leaves from, at `speed`.
    public static func faceLaunchIndex(on track: TrackGeometry, pocket: TrackGeometry.RhythmPocket, speed: Double) -> Int {
        faceLaunchIndex(on: track, side: pocket.side, near: takeoffIndex(on: track, pocket: pocket), speed: speed)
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
}
