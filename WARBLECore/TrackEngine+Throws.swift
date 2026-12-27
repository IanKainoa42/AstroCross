import Foundation
import simd

extension TrackEngine {
    /// Speed a full toss adds as it throws a ship off the lip (5%; 10% until
    /// sim 134, Ian 2026-12-27: "cut the boost in half"), scaled by the
    /// toss's strength.
    public static let tossBoost = 0.05
    /// Once, a cutout's lip shoved a ship along its aim. No longer: a
    /// ride line only shows where a jump would go (`rideThrow` adds
    /// nothing). The number is kept for old call sites and tests.
    public static let rideKick = 0.3

    /// A cutout's lip adds nothing: the ship leaves with the velocity it
    /// came with and flies on plain physics (Ian 2026-12-09: no line may
    /// guide or assist). Kept for older clients.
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

    /// A reference run starts touching the bottom, travelling along the
    /// road at the selected entry speed. No controls or other pilots.
    public static func tossFlight(
        on track: TrackGeometry, from pin: TrackGeometry.RhythmPocket, to next: TrackGeometry.RhythmPocket,
        configuration: TrackConfiguration = TrackTuningSnapshot.defaults.configuration, speed: Double? = nil
    ) -> TossFlight? {
        let pins = track.rhythmPocketsInLapOrder(pin.rhythm)
        guard let index = pins.firstIndex(of: pin), index + 1 < pins.count, pins[index + 1] == next else { return nil }
        // Unpowered pockets still have a physical face. They use exactly
        // the same contact model, without an aim or speed boost.
        let toss = throwRampSamples(on: track, from: pin, to: next)?.toss
            ?? TrackGeometry.Toss(side: pin.side, landing: next.sampleIndex, landingSide: next.side, strength: 0, pitch: 0)
        var end = pin.sampleIndex
        for _ in track.samples.indices {
            let i = (end + 1) % track.samples.count
            guard i != next.sampleIndex, track.jumpZone(pin.side, at: i) == .pad else { break }
            end = i
        }
        return simulateJump(on: track, start: pin.sampleIndex, end: end, toss: toss,
                            configuration: configuration, speed: speed ?? configuration.cruiseSpeed)
    }

    public static func rideTossFlights(
        on track: TrackGeometry, configuration: TrackConfiguration = TrackTuningSnapshot.defaults.configuration,
        speed: Double? = nil
    ) -> [TossFlight] {
        track.rideCutouts.compactMap { cutout in
            guard !Task.isCancelled, let toss = track.toss(at: cutout.peak), toss.ride, toss.side == cutout.side else { return nil }
            return simulateJump(on: track, start: cutout.peak, end: cutout.end, toss: toss,
                                configuration: configuration, speed: speed ?? configuration.cruiseSpeed)
        }
    }

    private static func simulateJump(
        on track: TrackGeometry, start: Int, end: Int, toss: TrackGeometry.Toss,
        configuration base: TrackConfiguration, speed: Double
    ) -> TossFlight? {
        guard speed.isFinite, speed > 0 else { return nil }
        var configuration = base
        configuration.rivalCount = 0
        let sample = track.samples[start]
        let position = launchPoint(on: track, side: toss.side, index: start, radius: configuration.shipRadius)
        let placement = track.placement(of: position, near: start)
        var race = TrackEngine(track: track, configuration: configuration, laps: 3)
        race.state.cars[0].position = position
        race.state.cars[0].velocity = sample.tangent * speed
        race.state.cars[0].heading = atan2(sample.tangent.y, sample.tangent.x)
        race.state.cars[0].sampleIndex = placement.sampleIndex
        race.state.cars[0].lastProgress = placement.progress
        race.state.cars[0].lapProgress = placement.progress
        race.state.cars[0].railOffset = placement.offset
        race.state.phase = .racing

        let count = track.samples.count
        let span = (end - start + count) % count
        var path: [SIMD2<Double>] = []
        var heading = SIMD2<Double>.zero
        var landing: SIMD2<Double>?
        for _ in 0 ..< 1800 {
            guard !Task.isCancelled else { return nil }
            let before = race.state.player
            race.step(input: PlayerInput(tick: race.state.tick, torque: 0, thrust: false))
            let car = race.state.player
            if path.isEmpty {
                if race.lastTakeoff == toss.side {
                    // The last touching hull centre and every step after it.
                    path.append(before.position)
                    heading = simd_normalize(car.velocity)
                } else {
                    let distance = (car.sampleIndex - start + count) % count
                    if (distance > span && distance != count - 1) || car.wrecked { return nil }
                    continue
                }
            }
            path.append(car.position)
            if car.railContact {
                if car.railOffset * toss.side.sign < 0 { landing = car.position }
                break
            }
            if car.wrecked || car.finishSeconds != nil { break }
        }
        guard let launch = path.first else { return nil }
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

    /// The editor's aim handle remains editable even when this approach
    /// misses. It has no predicted path or landing of its own.
    public static func aimHandle(on track: TrackGeometry, from pin: TrackGeometry.RhythmPocket,
                                 to next: TrackGeometry.RhythmPocket, aim: TrackBlueprint.ThrowAim?) -> TossFlight? {
        let index = guidanceIndex(on: track, pocket: pin)
        let sample = track.samples[index]
        let launch = track.railPoint(pin.side, index: index)
        var toss = throwRampSamples(on: track, from: pin, to: next)?.toss
        if let aim {
            toss = TrackGeometry.Toss(side: pin.side, landing: next.sampleIndex, landingSide: next.side,
                                      strength: aim.strength, pitch: abs(aim.heading) * .pi / 180)
        }
        guard let toss else { return nil }
        let heading = launchHeading(toss, tangent: sample.tangent, normal: sample.normal)
        return TossFlight(toss: toss, launch: launch, heading: heading, path: [], landing: nil)
    }

    /// Static reference for optional guidance and editing only. Find the
    /// steepest closing segment downstream of this pin on the solved rail.
    public static func guidanceIndex(on track: TrackGeometry, pocket: TrackGeometry.RhythmPocket) -> Int {
        let count = track.samples.count
        var best = pocket.sampleIndex
        var steepest = 0.0
        for offset in 1 ..< count {
            let i = (pocket.sampleIndex + offset) % count
            guard track.jumpZone(pocket.side, at: i) == .pad else { break }
            if let toss = track.toss(at: i), toss.side != pocket.side { break }
            let next = (i + 1) % count
            let slope = (track.halfWidth(pocket.side, index: i) - track.halfWidth(pocket.side, index: next))
                / max(track.segmentLength[i], 1e-9)
            if slope > steepest { steepest = slope; best = i }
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

}
