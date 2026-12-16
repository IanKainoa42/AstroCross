import Foundation
import simd

/// The one curve a jump flies: a cubic Hermite from where a ship leaves one
/// lip, on the heading that lip throws it, to where the next jump takes over
/// -- its own launch point and heading, so back-to-back jumps meet with the
/// same tangent and read as one smooth line instead of straight legs and
/// corners. The builder draws this exact curve; `TrackEngine.guideThrow`
/// (Race Tuning "Jump guidance"; 0 = off, a design guide only) steers a ship along it in the air. Nothing else decides a flight's shape.
public struct TossCurve: Equatable, Sendable {
    /// Evenly spaced along the Hermite, first = launch, last = `end`.
    public let points: [SIMD2<Double>]
    /// Unit tangent at each point.
    public let tangents: [SIMD2<Double>]
    /// How firmly the lip commits a ship to this curve: the jump's strength.
    public let strength: Double
    /// Box round the curve, to skip it cheaply.
    public let low: SIMD2<Double>
    public let high: SIMD2<Double>
    /// Where the next jump takes over, and the unit heading it leaves on.
    public var end: SIMD2<Double> { points[points.count - 1] }
    public var endHeading: SIMD2<Double> { tangents[tangents.count - 1] }
    public var launch: SIMD2<Double> { points[0] }
    public var launchHeading: SIMD2<Double> { tangents[0] }

    /// Index of the point where the ship is set down on the far rail. The
    /// ship is steered up to here; past it the ship rides the rail on to
    /// the next lip, and the curve only draws that stretch.
    public let landingIndex: Int

    /// How much of the chord each end's tangent is worth. 1 is the plain
    /// Hermite; a touch under keeps steep throws from looping.
    public static let tangentScale = 0.9
    /// Spacing of the sampled points, in track units.
    public static let spacing = 0.04

    /// One Hermite through `knots` -- a point and the heading it is passed
    /// on -- joined end to end, so every join shares its tangent. A jump's
    /// knots are its lip, where it is set down, and the next jump's lip.
    /// `landing` is the knot where the ship touches down.
    public init(knots: [(point: SIMD2<Double>, heading: SIMD2<Double>)], landing: Int, strength: Double = 1) {
        precondition(knots.count >= 2 && knots.indices.contains(landing))
        var points: [SIMD2<Double>] = []
        var tangents: [SIMD2<Double>] = []
        var landingIndex = 0
        for k in 0 ..< knots.count - 1 {
            let (p0, h0) = knots[k], (p1, h1) = knots[k + 1]
            let chord = simd_length(p1 - p0)
            let u0 = Self.unit(h0, fallback: p1 - p0)
            let u1 = Self.unit(h1, fallback: p1 - p0)
            let m0 = u0 * chord * Self.tangentScale
            let m1 = u1 * chord * Self.tangentScale
            let steps = max(6, Int((chord / Self.spacing).rounded(.up)))
            if k == landing { landingIndex = points.count }
            for step in 0 ... steps {
                // The join's point belongs to the segment before it.
                if k > 0, step == 0 { continue }
                let t = Double(step) / Double(steps)
                let t2 = t * t, t3 = t2 * t
                let h00 = 2 * t3 - 3 * t2 + 1, h10 = t3 - 2 * t2 + t
                let h01 = -2 * t3 + 3 * t2, h11 = t3 - t2
                points.append(p0 * h00 + m0 * h10 + p1 * h01 + m1 * h11)
                if step == 0 { tangents.append(u0); continue }
                if step == steps { tangents.append(u1); continue }
                let d00 = 6 * t2 - 6 * t, d10 = 3 * t2 - 4 * t + 1
                let d01 = -6 * t2 + 6 * t, d11 = 3 * t2 - 2 * t
                tangents.append(Self.unit(p0 * d00 + m0 * d10 + p1 * d01 + m1 * d11, fallback: u0))
            }
        }
        if landing == knots.count - 1 { landingIndex = points.count - 1 }
        self.points = points
        self.tangents = tangents
        self.strength = strength
        self.landingIndex = landingIndex
        low = points.reduce(points[0]) { simd_min($0, $1) }
        high = points.reduce(points[0]) { simd_max($0, $1) }
    }

    /// A single Hermite from one point and heading to another.
    public init(from p0: SIMD2<Double>, heading h0: SIMD2<Double>, to p1: SIMD2<Double>, heading h1: SIMD2<Double>, strength: Double = 1) {
        self.init(knots: [(p0, h0), (p1, h1)], landing: 1, strength: strength)
    }

    static func unit(_ v: SIMD2<Double>, fallback: SIMD2<Double>) -> SIMD2<Double> {
        let length = simd_length(v)
        if length > 1e-9 { return v / length }
        let other = simd_length(fallback)
        return other > 1e-9 ? fallback / other : SIMD2(1, 0)
    }

    /// The point on the curve nearest `position`.
    public func nearest(to position: SIMD2<Double>) -> (index: Int, point: SIMD2<Double>, tangent: SIMD2<Double>, distance: Double) {
        var best = 0
        var bestSquared = Double.greatestFiniteMagnitude
        var bestT = 0.0
        for index in 0 ..< points.count - 1 {
            let edge = points[index + 1] - points[index]
            let length = simd_length_squared(edge)
            let t = length > 1e-12 ? min(1, max(0, simd_dot(position - points[index], edge) / length)) : 0
            let squared = simd_length_squared(position - (points[index] + edge * t))
            if squared < bestSquared {
                bestSquared = squared
                best = index
                bestT = t
            }
        }
        let point = points[best] + (points[best + 1] - points[best]) * bestT
        let tangent = Self.unit(tangents[best] * (1 - bestT) + tangents[best + 1] * bestT, fallback: tangents[best])
        return (best, point, tangent, bestSquared.squareRoot())
    }
}

extension TrackEngine {
    /// The unit heading a jump's curve leaves its lip on: the aim's full
    /// angle off the road, away from the rail the ship rode -- the heading
    /// the builder's arrow shows. (`toss.strength` is how firmly the lip
    /// commits the ship to that arc, not how far round the arc starts.)
    public static func launchHeading(
        _ toss: TrackGeometry.Toss,
        tangent: SIMD2<Double>,
        normal: SIMD2<Double>
    ) -> SIMD2<Double> {
        let desired = tangent * cos(toss.pitch) - normal * (toss.side.sign * sin(toss.pitch))
        return TossCurve.unit(desired, fallback: tangent)
    }

    /// Where a ship rides off a lip: on its rail at `index`, the last sample
    /// of the toss slab (`throwRampSamples`' exit) -- the engine throws a
    /// ship somewhere in the slab, never past it.
    static func launchPoint(on track: TrackGeometry, side: RailSide, index: Int, radius: Double = TrackConfiguration().shipRadius) -> SIMD2<Double> {
        let sample = track.samples[index]
        return sample.point + sample.normal * (side.sign * (track.halfWidth(side, index: index) - radius))
    }

    /// Where a ship thrown from `lip` on `heading` meets the far rail: the
    /// straight ray (a ship coasts with no drag) walked out until it reaches
    /// the far wall, then the point set down just inside it, on the road's
    /// own tangent there. No further than `limit` along the lap from `index`.
    static func rayLanding(
        on track: TrackGeometry,
        from lip: SIMD2<Double>,
        heading: SIMD2<Double>,
        side: RailSide,
        index: Int,
        limit: Double,
        radius: Double = TrackConfiguration().shipRadius
    ) -> (point: SIMD2<Double>, tangent: SIMD2<Double>, hit: Bool) {
        let far = side.opposite
        var hint = index
        var reached = lip
        var hit = false
        var closest = (gap: Double.infinity, point: lip)
        var step = 0.0
        while step < 6 {
            step += 0.02
            let p = lip + heading * step
            let at = track.placement(of: p, near: hint)
            hint = at.sampleIndex
            var along = track.samples[at.sampleIndex].arcLength - track.samples[index].arcLength
            if along < -track.totalLength / 2 { along += track.totalLength }
            if along > limit { break }
            // Past the far wall (offset is signed like the far rail's side).
            let gap = track.halfWidth(far, at: at) - radius - far.sign * at.offset
            if gap < closest.gap { closest = (gap, p) }
            reached = closest.point
            if gap <= 0 { hit = true; break }
        }
        let at = track.placement(of: reached, near: hint)
        let wall = track.halfWidth(far, at: at) - radius
        // Just inside the far wall, on the road's tangent there.
        let point = at.closest + at.normal * (far.sign * min(wall, max(-wall, far.sign * at.offset)))
        return (point, at.tangent, hit)
    }

    /// Every jump's curve, keyed by the sample of the pocket it lands in.
    /// Each runs from its own lip to where the ship is set down on the far
    /// rail (the straight ray its launch heading makes, ending parallel to
    /// the rail), then on along the rail to the next jump's lip -- so the
    /// chain of them down a rhythm is one tangent-continuous line.
    static func layTossCurves(on track: TrackGeometry) -> [Int: TossCurve] {
        var curves: [Int: TossCurve] = [:]
        for rhythm in track.blueprint.rhythms.indices {
            let pockets = track.rhythmPocketsInLapOrder(rhythm)
            guard pockets.count > 1 else { continue }
            for link in 0 ..< pockets.count - 1 {
                let from = pockets[link], to = pockets[link + 1]
                guard let ramp = throwRampSamples(on: track, from: from, to: to) else { continue }
                // The line leaves the face, short of the crest, at cruise:
                // that is the parallel touch a ship riding the face makes.
                let exit = faceLaunchIndex(on: track, pocket: from, speed: TrackConfiguration().cruiseSpeed)
                let start = launchPoint(on: track, side: from.side, index: exit)
                let sample = track.samples[exit]
                let heading = launchHeading(ramp.toss, tangent: sample.tangent, normal: sample.normal)
                var onward: (point: SIMD2<Double>, heading: SIMD2<Double>, exit: Int)?
                if link + 2 < pockets.count, let next = throwRampSamples(on: track, from: to, to: pockets[link + 2]) {
                    let nextExit = faceLaunchIndex(on: track, pocket: to, speed: TrackConfiguration().cruiseSpeed)
                    let at = track.samples[nextExit]
                    onward = (launchPoint(on: track, side: to.side, index: nextExit), launchHeading(next.toss, tangent: at.tangent, normal: at.normal), nextExit)
                }
                if let onward {
                    // Lip to lip: leaves on the aim's angle, reaches the far rail
                    // as the next jump takes over, and goes on in its heading.
                    curves[to.sampleIndex] = TossCurve(knots: [(start, heading), (onward.point, onward.heading)], landing: 1, strength: ramp.toss.strength)
                } else {
                    // The last jump: out to where the ray meets the far rail, set
                    // down nosing in a few degrees so it settles onto it.
                    let landing = rayLanding(on: track, from: start, heading: heading, side: from.side, index: ramp.exit, limit: 6)
                    let turn = landing.hit ? -from.side.sign * 6 * Double.pi / 180 : 0
                    let tangent = SIMD2(landing.tangent.x * cos(turn) - landing.tangent.y * sin(turn), landing.tangent.x * sin(turn) + landing.tangent.y * cos(turn))
                    curves[to.sampleIndex] = TossCurve(knots: [(start, heading), (landing.point, landing.hit ? tangent : heading)], landing: 1, strength: ramp.toss.strength)
                }
            }
        }
        return curves
    }
}
