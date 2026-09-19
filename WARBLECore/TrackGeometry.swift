import Foundation
import simd

/// Which rail. Left is the side the centreline's normal points to.
public enum RailSide: Int, CaseIterable, Codable, Sendable {
    case left = 0
    case right = 1

    public var sign: Double { self == .left ? 1 : -1 }
}

/// A track as it is authored: a turtle walk of straights and arcs, each with
/// its own width. Two of the straights are left open and solved for, so a
/// blueprint closes exactly however its corners add up.
public struct TrackBlueprint: Codable, Equatable, Sendable {
    public enum Shape: Codable, Equatable, Sendable {
        case straight(Double)
        /// A straight whose length is solved so the loop closes. Every
        /// blueprint has exactly two, pointing different ways.
        case flex
        /// Positive degrees turn left.
        case arc(radius: Double, degrees: Double)
    }

    /// Kickers pressed into the rails. Depth is how far the rail comes in.
    public enum Warble: Codable, Equatable, Sendable {
        /// Left, then right, then left: the rhythm section. Riding one rail
        /// into a kicker throws the ship across to the next.
        case alternating(wavelength: Double, depth: Double)
        /// Both rails pinch in together.
        case whoops(wavelength: Double, depth: Double)
        /// Right triangles on one rail: a square face towards oncoming ships,
        /// then a ramp back out. Cut the corner onto them and the face is a
        /// nose-first hit that throws the ship back off that wall.
        case teeth(side: RailSide, spacing: Double, depth: Double)
        /// A Gravity Berm carries a ship along one continuous inside bank.
        case berm(side: RailSide, depth: Double)
    }

    public struct Piece: Codable, Equatable, Sendable, Identifiable {
        public var id: UUID = UUID()
        public var shape: Shape
        /// Width where the piece starts.
        public var halfWidth: Double
        /// Width where the piece ends; the lane tapers smoothly between. Nil keeps it even.
        public var endHalfWidth: Double?
        public var warble: Warble?
        /// Up on a bridge. A run of raised pieces ramps up at its start and
        /// down at its end, and may cross over road on the ground.
        public var raised: Bool

        private enum CodingKeys: String, CodingKey {
            case shape, halfWidth, endHalfWidth, warble, raised
        }

        public init(shape: Shape, halfWidth: Double, endHalfWidth: Double? = nil, warble: Warble? = nil, raised: Bool = false) {
            self.id = UUID()
            self.shape = shape
            self.halfWidth = halfWidth
            self.endHalfWidth = endHalfWidth
            self.warble = warble
            self.raised = raised
        }

        public static func == (lhs: Piece, rhs: Piece) -> Bool {
            lhs.shape == rhs.shape &&
            lhs.halfWidth == rhs.halfWidth &&
            lhs.endHalfWidth == rhs.endHalfWidth &&
            lhs.warble == rhs.warble &&
            lhs.raised == rhs.raised
        }

        /// The same piece, up on a bridge.
        public var bridge: Piece {
            var piece = self
            piece.raised = true
            return piece
        }

        public static func straight(_ length: Double, _ halfWidth: Double, to endHalfWidth: Double? = nil, _ warble: Warble? = nil) -> Piece {
            Piece(shape: .straight(length), halfWidth: halfWidth, endHalfWidth: endHalfWidth, warble: warble)
        }

        public static func flex(_ halfWidth: Double, to endHalfWidth: Double? = nil, _ warble: Warble? = nil) -> Piece {
            Piece(shape: .flex, halfWidth: halfWidth, endHalfWidth: endHalfWidth, warble: warble)
        }

        public static func left(_ radius: Double, _ degrees: Double, _ halfWidth: Double, to endHalfWidth: Double? = nil, _ warble: Warble? = nil) -> Piece {
            Piece(shape: .arc(radius: radius, degrees: degrees), halfWidth: halfWidth, endHalfWidth: endHalfWidth, warble: warble)
        }

        public static func right(_ radius: Double, _ degrees: Double, _ halfWidth: Double, to endHalfWidth: Double? = nil, _ warble: Warble? = nil) -> Piece {
            Piece(shape: .arc(radius: radius, degrees: -degrees), halfWidth: halfWidth, endHalfWidth: endHalfWidth, warble: warble)
        }
    }

    public var id: String
    public var name: String
    public var blurb: String
    public var pieces: [Piece]

    public init(id: String, name: String, blurb: String, pieces: [Piece]) {
        self.id = id
        self.name = name
        self.blurb = blurb
        self.pieces = pieces
    }
}

/// How far each rail has been pushed out, per sample. Rails only ever move
/// outward, and only so far, so a race can bend a track but never close it.
public struct RailDeformation: Equatable, Sendable {
    public private(set) var left: [Double]
    public private(set) var right: [Double]
    /// Bumped on every change, so the renderer redraws rails only when one moved.
    public private(set) var revision: UInt64 = 0

    public init(sampleCount: Int) {
        left = Array(repeating: 0, count: sampleCount)
        right = Array(repeating: 0, count: sampleCount)
    }

    /// Rails exactly as another board has them, for a guest drawing the
    /// host's dents.
    public init(left: [Double], right: [Double], revision: UInt64) {
        self.left = left
        self.right = right
        self.revision = revision
    }

    public func amount(_ side: RailSide, at index: Int) -> Double {
        let values = side == .left ? left : right
        return values.indices.contains(index) ? values[index] : 0
    }

    public var deepest: Double { max(left.max() ?? 0, right.max() ?? 0) }

    /// Dents the rail outward around `centre`, `depth` at the middle and
    /// easing to nothing `radius` of arc length either side.
    public mutating func bend(
        _ side: RailSide,
        around centre: Int,
        by depth: Double,
        radius: Double,
        cap: Double,
        track: TrackGeometry
    ) {
        guard depth > 0, radius > 0, left.count == track.samples.count else { return }
        switch side {
        case .left: Self.spread(&left, centre: centre, depth: depth, radius: radius, cap: cap, track: track)
        case .right: Self.spread(&right, centre: centre, depth: depth, radius: radius, cap: cap, track: track)
        }
        revision &+= 1
    }

    private static func spread(
        _ rail: inout [Double],
        centre: Int,
        depth: Double,
        radius: Double,
        cap: Double,
        track: TrackGeometry
    ) {
        let count = rail.count
        let samples = track.samples
        let centreArc = samples[centre].arcLength
        let total = track.totalLength
        let span = Int((radius / (track.segmentLength.first ?? 0.05)).rounded(.up)) + 2
        for step in -span ... span {
            let index = (centre + step % count + count) % count
            let direct = abs(samples[index].arcLength - centreArc)
            let distance = min(direct, total - direct)
            guard distance < radius else { continue }
            let t = distance / radius
            let falloff = 1 - t * t * (3 - 2 * t)
            let target = min(cap, rail[index] + depth * falloff)
            rail[index] = max(rail[index], target)
        }
    }
}

/// Dynamic gravity ruts cut into the tarmac by ships racing over multiple laps.
/// Discretized into lateral bins across each sample's width.
public struct TrackRutMap: Equatable, Sendable {
    public static let binCount = 21
    public static let centerBin = 10

    public let sampleCount: Int
    /// Wear level per sample and bin, stored as a flat array of size `sampleCount * binCount`.
    public private(set) var wear: [Float]
    public private(set) var revision: UInt64 = 0

    public init(sampleCount: Int) {
        self.sampleCount = max(1, sampleCount)
        self.wear = Array(repeating: 0, count: max(1, sampleCount * Self.binCount))
    }

    public init(sampleCount: Int, wear: [Float], revision: UInt64) {
        self.sampleCount = max(1, sampleCount)
        self.wear = wear
        self.revision = revision
    }

    public func wear(at sampleIndex: Int, bin: Int) -> Double {
        guard sampleIndex >= 0, sampleIndex < sampleCount, bin >= 0, bin < Self.binCount else { return 0 }
        return Double(wear[sampleIndex * Self.binCount + bin])
    }

    /// Lateral normalized offset u in [-1, 1] to bin index in [0, 20]
    public static func binIndex(forNormalizedOffset u: Double) -> Int {
        let clamped = max(-1.0, min(1.0, u))
        let bin = Int(((clamped + 1.0) / 2.0 * Double(binCount - 1)).rounded())
        return max(0, min(binCount - 1, bin))
    }

    /// Normalized offset u in [-1, 1] for bin index
    public static func normalizedOffset(forBin bin: Int) -> Double {
        Double(bin) / Double(binCount - 1) * 2.0 - 1.0
    }

    /// Press wear into a sample at normalized lateral offset u in [-1, 1].
    ///
    /// The groove is `radius` bins to a side, wide enough for a whole hull.
    /// The tarmac is soft: whatever wear stands just outside the fresh line,
    /// out to three radii, is pushed back by `melt` of what went in, so a
    /// line flown beside an old rut drags that rut over instead of cutting a
    /// second lane next to it. Only lines a good part of the road apart
    /// stand as separate ruts.
    public mutating func deposit(
        around sampleIndex: Int,
        normalizedOffset u: Double,
        amount: Double,
        radius: Double = 2.5,
        melt: Double = 0.35
    ) {
        guard sampleIndex >= 0, sampleIndex < sampleCount, amount > 0 else { return }
        let clamped = max(-1.0, min(1.0, u))
        let center = (clamped + 1.0) / 2.0 * Double(Self.binCount - 1)
        let baseIndex = sampleIndex * Self.binCount
        let reach = max(1.0, radius)
        let meltReach = reach * 3

        var changed = false
        for b in 0 ..< Self.binCount {
            let distance = abs(Double(b) - center)
            guard distance <= meltReach else { continue }
            let idx = baseIndex + b
            let current = wear[idx]
            let updated: Float
            if distance <= reach {
                let t = distance / (reach + 0.5)
                updated = min(1.5, current + Float(amount * (1 - t * t)))
            } else {
                guard current > 0 else { continue }
                let fade = 1 - (distance - reach) / (meltReach - reach)
                updated = max(0, current - Float(amount * melt * fade))
            }
            if updated != current {
                wear[idx] = updated
                changed = true
            }
        }
        if changed {
            revision &+= 1
        }
    }

    /// One rut across a sample: where its middle sits and how deep it is.
    public struct Lane: Equatable, Sendable {
        public var centerOffset: Double
        public var wear: Double

        public init(centerOffset: Double, wear: Double) {
            self.centerOffset = centerOffset
            self.wear = wear
        }
    }

    /// The ruts across one sample, left rail to right: each unbroken run of
    /// worn bins is one lane, centred on the weight of its wear.
    public func lanes(at sampleIndex: Int, threshold: Double = 0.05) -> [Lane] {
        guard sampleIndex >= 0, sampleIndex < sampleCount else { return [] }
        let baseIndex = sampleIndex * Self.binCount
        var lanes: [Lane] = []
        var weight = 0.0, moment = 0.0, peak = 0.0
        func close() {
            if peak > threshold { lanes.append(Lane(centerOffset: moment / weight, wear: peak)) }
            weight = 0; moment = 0; peak = 0
        }
        for b in 0 ..< Self.binCount {
            let w = Double(wear[baseIndex + b])
            if w > 0.02 {
                weight += w
                moment += w * Self.normalizedOffset(forBin: b)
                peak = max(peak, w)
            } else if weight > 0 {
                close()
            }
        }
        if weight > 0 { close() }
        return lanes
    }

    /// The rut a ship at `u` is in or on the lip of: its depth and the
    /// normalized offset of its middle. `reach` is how far, in bins, the
    /// groove's pull extends from its middle.
    public func rutChannel(at sampleIndex: Int, normalizedOffset u: Double, reach: Double = 3.5) -> (wear: Double, centerOffset: Double)? {
        let binWidth = 2.0 / Double(Self.binCount - 1)
        let near = lanes(at: sampleIndex)
            .filter { abs($0.centerOffset - u) <= reach * binWidth }
            .min { abs($0.centerOffset - u) < abs($1.centerOffset - u) }
        return near.map { (wear: $0.wear, centerOffset: $0.centerOffset) }
    }
}

/// The track as a line down the middle with width to each rail, solved into
/// points at evenly spaced arc lengths. All the physics runs against this.
///
/// Rails start out parallel at `leftWidth` and `rightWidth`. Mid-race collisions
/// push them outward via `RailDeformation`, which is added to base width via
/// `halfWidth(_:index:deformation:)`.
public struct TrackGeometry: Equatable, Sendable {
    public struct Sample: Equatable, Sendable {
        public var point: SIMD2<Double>
        /// Unit tangent, pointing the way the ships run.
        public var tangent: SIMD2<Double>
        /// Unit normal, ninety degrees left of the tangent.
        public var normal: SIMD2<Double>
        /// Distance from the start line to this sample.
        public var arcLength: Double
    }

    public let id: String
    public let name: String
    public let blurb: String
    public let samples: [Sample]
    /// Distance from each sample to the next.
    public let segmentLength: [Double]
    public let totalLength: Double
    /// Base distance from the centreline to each rail, before any bending.
    public let leftWidth: [Double]
    public let rightWidth: [Double]
    /// Signed bend of the centreline in radians per unit, positive left.
    public let curvature: [Double]
    /// Where each blueprint piece starts and ends, in arc length.
    public let pieceSpans: [ClosedRange<Double>]
    /// How far up a bridge each sample is: 0 on the ground, 1 on the deck.
    public let height: [Double]
    /// Bank strength on each rail, independent of the inset depth.
    public let bermLeft: [Double]
    public let bermRight: [Double]
    /// Raised center berm ridge strength along the inside line of corners.
    public let centerBerm: [Double]
    /// The pieces this track was solved from. Kept so renderers read the
    /// warbles off the track they are drawing instead of looking the
    /// blueprint back up by id, which silently misses custom tracks.
    public let blueprint: TrackBlueprint

    public func berm(_ side: RailSide, at index: Int) -> Double {
        let values = side == .left ? bermLeft : bermRight
        return values.indices.contains(index) ? values[index] : 0
    }

    public func centerBerm(at index: Int) -> Double {
        centerBerm.indices.contains(index) ? centerBerm[index] : 0
    }

    /// Arc length a bridge takes to climb up or come back down.
    public static let rampLength = 0.5

    /// On the deck rather than the ground: past halfway up the ramp.
    public func isRaised(_ index: Int) -> Bool { height[index] >= 0.5 }

    public var hasBridges: Bool { height.contains { $0 > 0 } && height.contains { $0 < 1 } }

    /// Two spots on the lap can touch: the same level, or so close along the
    /// lap that they are one stretch of road halfway up a ramp.
    public func sameLevel(_ a: Int, _ b: Int) -> Bool {
        if abs(height[a] - height[b]) < 0.5 { return true }
        let along = abs(samples[a].arcLength - samples[b].arcLength)
        return min(along, totalLength - along) < Self.rampLength * 1.2
    }

    public static let controlSpacing = 0.2
    public static let samplesPerSegment = 12
    /// Arc length over which one piece's width eases into the next.
    public static let widthEase = 0.6
    /// The furthest a rail can be bent out of line.
    /// Small, because passes of a packed track run wall to wall.
    public static let bendCap = 0.038

    /// How far a warble presses each rail in, `u` along a piece `span` long.
    /// Both ends ease in over half a wavelength, so a kicker never starts on a step.
    public static func kick(_ warble: TrackBlueprint.Warble, at u: Double, along span: Double) -> (left: Double, right: Double) {
        switch warble {
        case let .berm(side, depth):
            let inset = max(0, depth) * bermEnvelope(at: u, along: span)
            return side == .left ? (inset, 0) : (0, inset)
        case let .alternating(wavelength, depth):
            let envelope = smoothstep(0, wavelength / 2, u) * smoothstep(0, wavelength / 2, span - u)
            let wave = sin(2 * .pi * u / wavelength)
            return (depth * pow(max(0, wave), 2) * envelope, depth * pow(max(0, -wave), 2) * envelope)
        case let .whoops(wavelength, depth):
            let envelope = smoothstep(0, wavelength / 2, u) * smoothstep(0, wavelength / 2, span - u)
            let pinch = depth * pow(sin(.pi * u / wavelength), 2) * envelope
            return (pinch, pinch)
        case let .teeth(side, spacing, depth):
            guard spacing > 0 else { return (0, 0) }
            let phase = (u / spacing).truncatingRemainder(dividingBy: 1)
            // The face takes `toothFace` along, steep enough to hit nose first
            // but never a single-sample cliff a fast ship could tunnel past.
            let face = min(0.5, toothFace / spacing)
            let shape = phase < face ? phase / face : (1 - phase) / (1 - face)
            // The last tooth fades so the piece never ends on a step.
            let inset = depth * shape * smoothstep(0, spacing, span - u)
            return side == .left ? (inset, 0) : (0, inset)
        }
    }

    private static func bermEnvelope(at u: Double, along span: Double) -> Double {
        guard span > 0 else { return 0 }
        return smoothstep(0, span * 0.2, u) * smoothstep(0, span * 0.2, span - u)
    }

    /// The cyan center berm is shorter than the outer rail berm, concentrated on the apex middle 60%
    /// of the turn so pilots have room to dive in, transfer across ruts, or skip the corner.
    private static func centerBermEnvelope(at u: Double, along span: Double) -> Double {
        guard span > 0 else { return 0 }
        let start = span * 0.20
        let end = span * 0.80
        guard u >= start && u <= end else { return 0 }
        let trimmedSpan = end - start
        let localU = u - start
        return smoothstep(0, trimmedSpan * 0.25, localU) * smoothstep(0, trimmedSpan * 0.25, trimmedSpan - localU)
    }

    /// Arc length a tooth's square face spans.
    public static let toothFace = 0.05
    /// Samples either side of the last known one that placement searches.
    public static let placementWindow = 32

    /// Validates whether a blueprint satisfies all mathematical constraints to form a closed loop.
    /// Returns nil if valid, or a descriptive message if invalid.
    public static func validate(blueprint: TrackBlueprint) -> String? {
        let pieces = blueprint.pieces
        guard pieces.count >= 3 else {
            return "Track needs at least 3 pieces"
        }
        let probe = Self.lay(pieces, flex: [0, 0])
        guard probe.flexDirections.count == 2 else {
            return "Needs exactly 2 flex straights to close (currently \(probe.flexDirections.count))"
        }
        let turns = (probe.heading / (2 * .pi)).rounded()
        let deg = (probe.heading * 180 / .pi).rounded()
        guard abs(probe.heading - turns * 2 * .pi) < 1e-4 else {
            return "Pieces must turn whole laps (currently \(Int(deg))°, needs \(Int(turns * 360))°)"
        }
        let first = probe.flexDirections[0]
        let second = probe.flexDirections[1]
        let determinant = first.x * second.y - first.y * second.x
        guard abs(determinant) > 0.2 else {
            return "Flex straights are too close to parallel"
        }
        let gap = -probe.end
        let a = (gap.x * second.y - gap.y * second.x) / determinant
        let b = (first.x * gap.y - first.y * gap.x) / determinant
        guard a > 0.05 && b > 0.05 else {
            return String(format: "Loop cannot close with positive lengths (flex A: %.2f, B: %.2f)", a, b)
        }
        return nil
    }

    /// Returns whether the blueprint can be solved into valid closed track geometry.
    public static func canSolve(blueprint: TrackBlueprint) -> Bool {
        validate(blueprint: blueprint) == nil
    }

    public init(blueprint: TrackBlueprint) {
        let pieces = blueprint.pieces
        let probe = Self.lay(pieces, flex: [0, 0])
        precondition(probe.flexDirections.count == 2, "\(blueprint.id): needs exactly two flex straights")
        // Whole turns only, so the start line carries no kink. One lap left is
        // a plain circuit; a figure eight turns none, a loop-back turns two.
        let turns = (probe.heading / (2 * .pi)).rounded()
        precondition(abs(probe.heading - turns * 2 * .pi) < 1e-6, "\(blueprint.id): pieces must turn whole laps")
        let first = probe.flexDirections[0]
        let second = probe.flexDirections[1]
        let determinant = first.x * second.y - first.y * second.x
        precondition(abs(determinant) > 0.2, "\(blueprint.id): flex straights must not be parallel")
        let gap = -probe.end
        let a = (gap.x * second.y - gap.y * second.x) / determinant
        let b = (first.x * gap.y - first.y * gap.x) / determinant
        precondition(a > 0.05 && b > 0.05, "\(blueprint.id): loop cannot close (flex \(a), \(b))")
        let laid = Self.lay(pieces, flex: [a, b])

        // Catmull-Rom through the control points, wrapped, so the start line
        // carries no kink.
        let controls = laid.points
        let controlCount = controls.count
        var points: [SIMD2<Double>] = []
        points.reserveCapacity(controlCount * Self.samplesPerSegment)
        for index in 0 ..< controlCount {
            let p0 = controls[(index - 1 + controlCount) % controlCount]
            let p1 = controls[index]
            let p2 = controls[(index + 1) % controlCount]
            let p3 = controls[(index + 2) % controlCount]
            for step in 0 ..< Self.samplesPerSegment {
                let t = Double(step) / Double(Self.samplesPerSegment)
                let t2 = t * t
                let t3 = t2 * t
                let c0: SIMD2<Double> = p1 * 2
                let c1: SIMD2<Double> = (p2 - p0) * t
                let c2: SIMD2<Double> = (p0 * 2 - p1 * 5 + p2 * 4 - p3) * t2
                let c3: SIMD2<Double> = (p1 * 3 - p2 * 3 + p3 - p0) * t3
                points.append((c0 + c1 + c2 + c3) * 0.5)
            }
        }

        let count = points.count
        var samples: [Sample] = []
        var segments: [Double] = []
        samples.reserveCapacity(count)
        segments.reserveCapacity(count)
        var running = 0.0
        for index in 0 ..< count {
            let previous = points[(index - 1 + count) % count]
            let next = points[(index + 1) % count]
            var tangent = next - previous
            let length = simd_length(tangent)
            tangent = length > 1e-9 ? tangent / length : SIMD2(1, 0)
            samples.append(Sample(
                point: points[index],
                tangent: tangent,
                normal: SIMD2(-tangent.y, tangent.x),
                arcLength: running
            ))
            let segment = simd_distance(points[index], next)
            segments.append(segment)
            running += segment
        }

        var keys: [(at: Double, width: Double)] = []
        for (index, piece) in pieces.enumerated() {
            let bounds = laid.bounds[index]
            let ease = min(Self.widthEase / 2, (bounds.end - bounds.start) / 2)
            keys.append((bounds.start + ease, piece.halfWidth))
            keys.append((bounds.end - ease, piece.endHalfWidth ?? piece.halfWidth))
        }
        var left: [Double] = []
        var right: [Double] = []
        var bermLeft = Array(repeating: 0.0, count: count)
        var bermRight = bermLeft
        var bankLeft = bermLeft
        var bankRight = bermLeft
        left.reserveCapacity(count)
        right.reserveCapacity(count)
        for (index, sample) in samples.enumerated() {
            let s = sample.arcLength / running * laid.length
            let base = Self.baseWidth(at: s, keys: keys, length: laid.length)
            var inLeft = 0.0
            var inRight = 0.0
            if let slot = laid.bounds.firstIndex(where: { s >= $0.start && s < $0.end }),
               let warble = pieces[slot].warble {
                let bounds = laid.bounds[slot]
                if case let .berm(side, depth) = warble, depth > 0 {
                    let strength = Self.bermEnvelope(at: s - bounds.start, along: bounds.end - bounds.start)
                    if side == .left { bermLeft[index] = strength } else { bermRight[index] = strength }
                }
                (inLeft, inRight) = Self.kick(warble, at: s - bounds.start, along: bounds.end - bounds.start)
                if case .berm = warble {
                    bankLeft[index] = inLeft
                    bankRight[index] = inRight
                    inLeft = 0
                    inRight = 0
                }
            }
            left.append(base - inLeft)
            right.append(base - inRight)
        }

        var curvature = Array(repeating: 0.0, count: count)
        for index in 0 ..< count {
            var ahead = index
            var walked = 0.0
            while walked < 0.06 {
                walked += segments[ahead]
                ahead = (ahead + 1) % count
            }
            let a = samples[index].tangent
            let b = samples[ahead].tangent
            curvature[index] = atan2(a.x * b.y - a.y * b.x, simd_dot(a, b)) / max(walked, 1e-9)
        }
        Self.pinchInsideWalls(left: &left, right: &right, samples: samples, segments: segments)
        // Smooth only banked furniture, always inside the safe rail. A local
        // minimum followed by a smaller averaging window stays below the cap
        // while removing the spline's tiny curvature ripples from the bank.
        func banked(_ widths: [Double], inset: [Double], strength: [Double]) -> [Double] {
            guard strength.contains(where: { $0 > 0 }) else { return widths }
            let radius = 12
            let low = widths.indices.map { i in
                (-radius ... radius).map { widths[(i + $0 + count) % count] }.min()!
            }
            return widths.indices.map { i in
                guard strength[i] > 0 else { return widths[i] }
                let smooth = (-6 ... 6).reduce(0.0) { $0 + low[(i + $1 + count) % count] } / 13
                return max(Self.pinchFloor, widths[i] * (1 - strength[i]) + smooth * strength[i] - inset[i])
            }
        }
        left = banked(left, inset: bankLeft, strength: bermLeft)
        right = banked(right, inset: bankRight, strength: bermRight)

        // Each run of raised pieces ramps up over its first stretch and back
        // down over its last, wrapping past the line.
        var height = Array(repeating: 0.0, count: count)
        let raised = pieces.map(\.raised)
        if !raised.contains(false) {
            height = Array(repeating: 1.0, count: count)
        } else if raised.contains(true) {
            let n = pieces.count
            for first in 0 ..< n where raised[first] && !raised[(first - 1 + n) % n] {
                var last = first
                while raised[(last + 1) % n] { last += 1 }
                let start = laid.bounds[first].start
                let end = laid.bounds[last % n].end + (last >= n ? laid.length : 0)
                let ramp = min(Self.rampLength, (end - start) / 2)
                for index in 0 ..< count {
                    let s = samples[index].arcLength / running * laid.length
                    for u in [s, s + laid.length] where u >= start && u <= end {
                        let up = Self.smoothstep(start, start + ramp, u) * (1 - Self.smoothstep(end - ramp, end, u))
                        height[index] = max(height[index], up)
                    }
                }
            }
        }

        id = blueprint.id
        name = blueprint.name
        blurb = blueprint.blurb
        self.blueprint = blueprint
        self.samples = samples
        segmentLength = segments
        totalLength = running
        leftWidth = left
        rightWidth = right
        self.curvature = curvature
        self.height = height
        self.bermLeft = bermLeft
        self.bermRight = bermRight
        var centerBerm = Array(repeating: 0.0, count: count)
        for (index, sample) in samples.enumerated() {
            let s = sample.arcLength / running * laid.length
            if let slot = laid.bounds.firstIndex(where: { s >= $0.start && s < $0.end }),
               let warble = pieces[slot].warble,
               case let .berm(_, depth) = warble, depth > 0 {
                let bounds = laid.bounds[slot]
                centerBerm[index] = Self.centerBermEnvelope(at: s - bounds.start, along: bounds.end - bounds.start)
            }
        }
        self.centerBerm = centerBerm
        let scale = running / laid.length
        pieceSpans = laid.bounds.map { ($0.start * scale) ... ($0.end * scale) }
    }

    /// Share of a corner's radius the inside wall may use, bend included.
    /// Past 1 the wall runs backwards and folds; 0.8 keeps it well clear.
    public static let pinchShare = 0.8
    /// How steeply a pinch closes in and opens out: width per unit along.
    public static let pinchSlope = 0.6
    /// A pinch never squeezes a lane thinner than this, rail to centre.
    public static let pinchFloor = 0.06

    /// A corner tighter than the lane is wide would fold its inside wall back
    /// on itself. Instead the inside wall hugs in at the apex, the way a real
    /// hairpin narrows, and the outside wall keeps its line. The cap eases in
    /// and out along the track so the pinched wall carries no kink.
    static func pinchInsideWalls(
        left: inout [Double],
        right: inout [Double],
        samples: [Sample],
        segments: [Double]
    ) {
        let count = samples.count
        guard count > 2 else { return }
        // Local bend per segment, signed, positive left.
        var bend = Array(repeating: 0.0, count: count)
        for index in 0 ..< count {
            let a = samples[index].tangent
            let b = samples[(index + 1) % count].tangent
            bend[index] = atan2(a.x * b.y - a.y * b.x, simd_dot(a, b)) / max(segments[index], 1e-9)
        }
        // Worst bend within a short window, so a spline wobble can't slip past.
        let window = 3
        var capLeft = Array(repeating: Double.infinity, count: count)
        var capRight = Array(repeating: Double.infinity, count: count)
        for index in 0 ..< count {
            var leftBend = 0.0
            var rightBend = 0.0
            for offset in -window ... window {
                let k = bend[(index + offset + count) % count]
                leftBend = max(leftBend, k)
                rightBend = max(rightBend, -k)
            }
            if leftBend > 1e-9 { capLeft[index] = max(pinchFloor, pinchShare / leftBend - bendCap) }
            if rightBend > 1e-9 { capRight[index] = max(pinchFloor, pinchShare / rightBend - bendCap) }
        }
        ease(&capLeft, segments: segments)
        ease(&capRight, segments: segments)
        for index in 0 ..< count {
            left[index] = min(left[index], capLeft[index])
            right[index] = min(right[index], capRight[index])
        }
    }

    /// Limits how fast a cap may change along the loop, only ever lowering it.
    private static func ease(_ cap: inout [Double], segments: [Double]) {
        let count = cap.count
        for _ in 0 ..< 2 {
            for step in 1 ... count {
                let index = step % count
                let previous = (index - 1 + count) % count
                cap[index] = min(cap[index], cap[previous] + pinchSlope * segments[previous])
            }
            for step in stride(from: count - 1, through: 0, by: -1) {
                let next = (step + 1) % count
                cap[step] = min(cap[step], cap[next] + pinchSlope * segments[step])
            }
        }
    }

    /// The first sample at or past `arcLength`.
    public func sampleIndex(atArcLength arcLength: Double) -> Int {
        let wrapped = arcLength.truncatingRemainder(dividingBy: totalLength)
        let target = wrapped < 0 ? wrapped + totalLength : wrapped
        return samples.firstIndex { $0.arcLength >= target } ?? 0
    }

    // MARK: Width and rails

    public func halfWidth(_ side: RailSide, index: Int, deformation: RailDeformation? = nil) -> Double {
        let base = side == .left ? leftWidth[index] : rightWidth[index]
        return base + (deformation?.amount(side, at: index) ?? 0)
    }

    public func halfWidth(_ side: RailSide, at placement: Placement, deformation: RailDeformation? = nil) -> Double {
        let next = (placement.sampleIndex + 1) % samples.count
        return halfWidth(side, index: placement.sampleIndex, deformation: deformation) * (1 - placement.t)
            + halfWidth(side, index: next, deformation: deformation) * placement.t
    }

    /// The narrower of the two unbent rails at a sample.
    public func minimumHalfWidth(at index: Int) -> Double {
        min(leftWidth[index], rightWidth[index])
    }

    public var narrowestHalfWidth: Double { zip(leftWidth, rightWidth).map { min($0, $1) }.min() ?? 0 }
    public var widestHalfWidth: Double { zip(leftWidth, rightWidth).map { min($0, $1) }.max() ?? 0 }

    public func railPoint(_ side: RailSide, index: Int, deformation: RailDeformation? = nil) -> SIMD2<Double> {
        let sample = samples[index]
        return sample.point + sample.normal * (side.sign * halfWidth(side, index: index, deformation: deformation))
    }

    /// The rail on one side as a closed polyline.
    public func rail(_ side: RailSide, deformation: RailDeformation? = nil) -> [SIMD2<Double>] {
        samples.indices.map { railPoint(side, index: $0, deformation: deformation) }
    }

    /// Unit normal of the rail's own segment, pointing off the track. On a
    /// kicker or a dent this leans away from the centreline's normal, which
    /// is what throws a ship across the lane.
    public func railOutward(_ side: RailSide, at placement: Placement, deformation: RailDeformation? = nil) -> SIMD2<Double> {
        let a = railPoint(side, index: placement.sampleIndex, deformation: deformation)
        let b = railPoint(side, index: (placement.sampleIndex + 1) % samples.count, deformation: deformation)
        let edge = b - a
        let length = simd_length(edge)
        guard length > 1e-9 else { return placement.normal * side.sign }
        let direction = edge / length
        return SIMD2(-direction.y, direction.x) * side.sign
    }

    // MARK: Placement

    /// Where a ship is relative to the track. `offset` is signed: positive is
    /// left of the direction of travel.
    public struct Placement: Equatable, Sendable {
        public var closest: SIMD2<Double>
        public var tangent: SIMD2<Double>
        public var normal: SIMD2<Double>
        public var offset: Double
        /// How far round the lap, 0 at the start line and 1 back at it.
        public var progress: Double
        /// The segment the ship is over: this sample to the next.
        public var sampleIndex: Int
        public var t: Double
    }

    /// Nearest point on the centreline. Given the sample the ship was over
    /// last tick, only the road either side of it is searched: where two
    /// stretches of track run close, a ship near the rail must not snap onto
    /// the neighbouring one and bank or lose a lap.
    public func placement(of position: SIMD2<Double>, near hint: Int? = nil) -> Placement {
        let count = samples.count
        let window = Self.placementWindow
        if let hint, count > window * 2 + 1 {
            let windowed = nearest(to: position, from: hint - window, through: hint + window)
            var drift = ((windowed.sampleIndex - hint) % count + count) % count
            if drift > count / 2 { drift -= count }
            if abs(drift) < window { return windowed }
            // Lost track of it: look everywhere, but never jump off a bridge
            // onto the road underneath, or up onto one from below.
            return nearest(to: position, from: 0, through: count - 1, level: hasBridges ? isRaised(hint) : nil)
        }
        return nearest(to: position, from: 0, through: count - 1)
    }

    func nearest(to position: SIMD2<Double>, from lower: Int, through upper: Int, level: Bool? = nil) -> Placement {
        let count = samples.count
        var bestIndex = 0
        var bestT = 0.0
        var bestClosest = samples[0].point
        var bestDistanceSquared = Double.greatestFiniteMagnitude
        for k in lower ... upper {
            let index = (k % count + count) % count
            if let level, isRaised(index) != level { continue }
            let start = samples[index].point
            let edge = samples[(index + 1) % count].point - start
            let lengthSquared = simd_length_squared(edge)
            var t = 0.0
            if lengthSquared > 1e-12 {
                t = min(1, max(0, simd_dot(position - start, edge) / lengthSquared))
            }
            let closest = start + edge * t
            let distanceSquared = simd_length_squared(position - closest)
            if distanceSquared < bestDistanceSquared {
                bestDistanceSquared = distanceSquared
                bestIndex = index
                bestT = t
                bestClosest = closest
            }
        }
        let start = samples[bestIndex]
        let end = samples[(bestIndex + 1) % count]
        var tangent = simd_mix(start.tangent, end.tangent, SIMD2(repeating: bestT))
        let tangentLength = simd_length(tangent)
        tangent = tangentLength > 1e-9 ? tangent / tangentLength : start.tangent
        let normal = SIMD2(-tangent.y, tangent.x)
        let arc = start.arcLength + segmentLength[bestIndex] * bestT
        return Placement(
            closest: bestClosest,
            tangent: tangent,
            normal: normal,
            offset: simd_dot(position - bestClosest, normal),
            progress: totalLength > 0 ? arc / totalLength : 0,
            sampleIndex: bestIndex,
            t: bestT
        )
    }

    /// The sample `distance` further round the lap, or back if negative.
    public func index(from start: Int, advancing distance: Double) -> Int {
        let count = samples.count
        var index = (start % count + count) % count
        var walked = 0.0
        if distance >= 0 {
            while walked + segmentLength[index] <= distance {
                walked += segmentLength[index]
                index = (index + 1) % count
            }
        } else {
            while walked < -distance {
                index = (index - 1 + count) % count
                walked += segmentLength[index]
            }
        }
        return index
    }

    // MARK: Grid

    public var startLine: (SIMD2<Double>, SIMD2<Double>) {
        (railPoint(.left, index: 0), railPoint(.right, index: 0))
    }

    public struct GridSlot: Equatable, Sendable {
        public var position: SIMD2<Double>
        public var heading: Double
        public var sampleIndex: Int
    }

    /// Two abreast behind the line, front row first, the right-hand column
    /// staggered back a little so nobody launches into a door.
    public func gridSlot(_ slot: Int, shipRadius: Double) -> GridSlot {
        let row = slot / 2
        let column = slot % 2
        let back = 0.16 + 0.24 * Double(row) + (column == 1 ? 0.06 : 0)
        let index = index(from: 0, advancing: -back)
        let sample = samples[index]
        let room = max(0, minimumHalfWidth(at: index) - shipRadius - 0.012)
        let lateral = (column == 0 ? 1.0 : -1.0) * min(room, 0.09)
        return GridSlot(
            position: sample.point + sample.normal * lateral,
            heading: atan2(sample.tangent.y, sample.tangent.x),
            sampleIndex: index
        )
    }

    // MARK: Building

    private struct Laid {
        var points: [SIMD2<Double>] = []
        var bounds: [(start: Double, end: Double)] = []
        var end = SIMD2<Double>(0, 0)
        var heading = 0.0
        var flexDirections: [SIMD2<Double>] = []
        var length = 0.0
    }

    private static func lay(_ pieces: [TrackBlueprint.Piece], flex: [Double]) -> Laid {
        var laid = Laid()
        var position = SIMD2<Double>(0, 0)
        var heading = 0.0
        var distance = 0.0
        for piece in pieces {
            let start = distance
            switch piece.shape {
            case .straight, .flex:
                let direction = SIMD2(cos(heading), sin(heading))
                var length = 0.0
                if case let .straight(fixed) = piece.shape {
                    length = fixed
                } else {
                    let slot = laid.flexDirections.count
                    laid.flexDirections.append(direction)
                    length = slot < flex.count ? flex[slot] : 0
                }
                let cuts = max(1, Int((length / controlSpacing).rounded(.up)))
                for cut in 0 ..< cuts {
                    laid.points.append(position + direction * (length * Double(cut) / Double(cuts)))
                }
                position += direction * length
                distance += length
            case let .arc(radius, degrees):
                let sweep = degrees * .pi / 180
                let length = abs(sweep) * radius
                let turn: Double = sweep >= 0 ? 1 : -1
                let centre = position + SIMD2(-sin(heading), cos(heading)) * (radius * turn)
                let cuts = max(1, Int((length / controlSpacing).rounded(.up)))
                for cut in 0 ..< cuts {
                    let angle = heading + sweep * Double(cut) / Double(cuts)
                    laid.points.append(centre + SIMD2(sin(angle), -cos(angle)) * (radius * turn))
                }
                heading += sweep
                position = centre + SIMD2(sin(heading), -cos(heading)) * (radius * turn)
                distance += length
            }
            laid.bounds.append((start, distance))
        }
        laid.end = position
        laid.heading = heading
        laid.length = distance
        return laid
    }

    private static func baseWidth(at s: Double, keys: [(at: Double, width: Double)], length: Double) -> Double {
        let wrapped = s < keys[0].at ? s + length : s
        for index in keys.indices {
            let from = keys[index]
            let to: (at: Double, width: Double) = index + 1 < keys.count
                ? keys[index + 1]
                : (keys[0].at + length, keys[0].width)
            if wrapped >= from.at, wrapped <= to.at {
                return from.width + (to.width - from.width) * smoothstep(from.at, to.at, wrapped)
            }
        }
        return keys[0].width
    }

    static func smoothstep(_ edge0: Double, _ edge1: Double, _ x: Double) -> Double {
        guard edge1 > edge0 else { return x >= edge1 ? 1 : 0 }
        let t = min(1, max(0, (x - edge0) / (edge1 - edge0)))
        return t * t * (3 - 2 * t)
    }
}
