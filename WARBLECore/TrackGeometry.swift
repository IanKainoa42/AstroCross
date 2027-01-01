import Foundation
import simd

/// The track as a line down the middle with width to each rail, solved into
/// points at evenly spaced arc lengths. All the physics runs against this.
///
/// Rails start out parallel at `leftWidth` and `rightWidth`. Mid-race collisions
/// push them outward via `RailDeformation`, which is added to base width via
/// `halfWidth(_:index:deformation:)`.
/// A fork's alternate path between split and join, solved once at lay time.
public struct ResolvedFork: Equatable, Sendable {
    public let splitArc: Double
    public let joinArc: Double
    public let samples: [TrackGeometry.Sample]
    public let segmentLength: [Double]
    public let totalLength: Double
    public let halfWidth: Double
    /// Which side of the main road it leaves by: 1 left, -1 right.
    public var side: Double = 1
    /// How far along it the two roads stop being one floor, and where they
    /// become one again. Between the two it is a road of its own.
    public var mouthIn = 0.0
    public var mouthOut = 0.0
    /// Its own arc where the built pieces end and the run back to the
    /// rejoin begins; 0 when it was not built from pieces.
    public var built = 0.0
    /// Per sample, 0...1: how far it has climbed to bridge a road it crosses.
    public var lift: [Double] = []
    /// Per sample: the main-road sample it bridges over, or -1.
    public var over: [Int] = []

    /// Per sample: how far along the main road's own stretch (from the split)
    /// this point of the side road counts as. Beside the main road, by the
    /// mouths, it is the main road's own figure, so a ship changing roads
    /// there keeps its place on the lap; between them it runs evenly.
    public var into: [Double] = []

    /// Road 2 of a Y as a whole lap of its own (`TrackBlueprint+Y.swift`);
    /// empty for an older fork, which wears the main road's features.
    public var roads: [TrackGeometry] = []
    public var road: TrackGeometry? { roads.first }
    /// Each main-road sample's own on road 2's lap, and the other way round.
    public var roadIndex: [Int] = []
    public var mainIndex: [Int] = []
    /// Where on road 2's lap `samples` begins.
    public var first = 0
    /// Samples that lie on another road with no way to bridge it, and why.
    public var blocked: [Bool] = []
    public var problem: String?

    /// The main-stretch distance for the side road's own arc.
    public func into(at arc: Double, span: Double) -> Double {
        guard into.count == samples.count, samples.count > 1, totalLength > 1e-9 else { return arc / max(totalLength, 1e-9) * span }
        let k = min(samples.count - 2, samples.lastIndex { $0.arcLength <= arc } ?? 0)
        let edge = segmentLength[k]
        let t = edge > 1e-9 ? min(1, max(0, (arc - samples[k].arcLength) / edge)) : 0
        return into[k] + (into[k + 1] - into[k]) * t
    }

    /// The side road's own arc for a distance along the main stretch.
    public func arc(atInto distance: Double, span: Double) -> Double {
        guard into.count == samples.count, samples.count > 1, span > 1e-9 else { return distance / max(span, 1e-9) * totalLength }
        let k = min(samples.count - 2, into.lastIndex { $0 <= distance } ?? 0)
        let gap = into[k + 1] - into[k]
        let t = gap > 1e-9 ? min(1, max(0, (distance - into[k]) / gap)) : 0
        return samples[k].arcLength + segmentLength[k] * t
    }

    /// True where it is a road of its own, clear of the main road's floor.
    public func apart(at arc: Double) -> Bool { arc > mouthIn && arc < mouthOut }
}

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
    /// Sprint strength 0...1 per sample: how far toward full race-clock speed
    /// this road eases. Straights and sweepers paint greener and run faster;
    /// tight corners stay bare. Baked from curvature, fixed per track.
    public let sprintZone: [Double]
    /// Samples inside a hairpin's bowl, where a rail facing back
    /// against the run is the end wall, not a tooth.
    public let inHairpin: [Bool]
    /// A hairpin's outside half is a hill: which way it pushes (positive
    /// toward the left rail, so a left hairpin's right side), faded in and
    /// out at the bowl's ends. `TrackEngine.settle` pulls a ship on it
    /// toward the inside and takes away its drift grip there.
    public let hairpinHill: [Double]
    /// A bank turn's outside bank, signed like `hairpinHill`: full from the
    /// way in to the tip, gone a third of the way out. `TrackEngine.settle`
    /// shoves a ship on it toward the inside and spins its nose up the slope.
    public let bankTurn: [Double]
    /// Where each blueprint piece starts and ends, in arc length.
    public let pieceSpans: [ClosedRange<Double>]
    /// The sample each piece begins at.
    let pieceSamples: [Int]
    /// How far up a bridge each sample is: 0 on the ground, 1 on the deck
    /// (or any deck above it -- `deck` says which).
    public let height: [Double]
    /// Each sample's level in tiers: 0 on the ground, 1 on a bridge, 2 on a
    /// bridge over a bridge, ramps in between. See `stackTiers`.
    public let deck: [Double]
    /// Every spot where stretches of the lap cross, with the tier each takes.
    public let crossings: [Crossing]
    /// Bank strength on each rail, independent of the inset depth.
    public let bermLeft: [Double]
    public let bermRight: [Double]
    /// Builder-tuned hold and spring on painted berms, per sample.
    public let bermHoldLeft: [Double]
    public let bermHoldRight: [Double]
    public let bermSquishLeft: [Double]
    public let bermSquishRight: [Double]
    /// Builder-tuned bowl steepness (share, -1 = stock) and bowl face width
    /// (share of the half width, -1 = the race tuning's), per sample.
    public let bermSlopeLeft: [Double]
    public let bermSlopeRight: [Double]
    public let bermBowlLeft: [Double]
    public let bermBowlRight: [Double]
    /// How fully each rail's berm has formed at each sample (1 but toward
    /// the flared ends of a berm given a flare): the bowl's face thickness
    /// is scaled by it, so a flared berm grows out of the rail.
    public let bermFormLeft: [Double]
    public let bermFormRight: [Double]
    /// How far bunker teeth push each rail in at each sample (0 off teeth).
    /// A berm across the road is laid as if they were not there (Ian
    /// 2026-12-27: teeth notched the berm facing them).
    public let toothLeft: [Double]
    /// Where a guard rail stands on each edge (`TrackBlueprint.guardRails`).
    public let guardLeft: [Bool]
    public let guardRight: [Bool]
    public let toothRight: [Double]
    /// Builder-set flat top deck (the Hold slider's share, 0...1.5) on
    /// painted berms, per sample; 0 or below where there is no deck.
    public let bermDeckLeft: [Double]
    public let bermDeckRight: [Double]
    /// Cross-road bank strength of each outside berm.
    public let bermBank: [Double]
    /// Raised center berm ridge strength along the inside line of corners.
    public let centerBerm: [Double]
    /// How hard a gravity slope pulls a ship across the road here, a share
    /// of `slopePull`: positive toward the left rail, negative the right.
    public let slope: [Double]
    /// And down the road: positive onward, negative back.
    public let slopeAlong: [Double]
    /// The blueprint's slope pads as laid on the road.
    public let pads: [PadField]
    /// How far each rail's handles were held short of what they asked,
    /// measured from the rail the track has with no handles: positive where a push was cut back (it leaned too
    /// steep, would have met another stretch, or would fold a corner),
    /// negative where a pull was let out (it leaned too steep, or reached
    /// `pinchFloor`). The builder shows a handle's asked and got from this.
    public let heldLeft: [Double]
    public let heldRight: [Double]
    /// The handles the rhythm sections laid for their pockets, for the
    /// builder to draw; their shape moves with the sliders, their pins by hand.
    public let rhythmHandles: [TrackBlueprint.RailHandle]
    /// Each pocket as laid: which rhythm, which of its pins, and the rail
    /// it bulged -- in lap order within each rhythm.
    public let rhythmPockets: [RhythmPocket]
    /// Where the cyan inside berm runs across the road at each sample,
    /// signed like `Placement.offset`: 0 down the middle.
    public let centerOffset: [Double]
    /// The half width an inside berm is laid across and grabs over at each
    /// sample: the pieces' own widths, before bunker teeth, kickers, rail
    /// handles or pinched inside walls, so neither its line nor its rut
    /// follows the rail's shape.
    public let lineWidth: [Double]
    /// Every inside berm on its own, so two can run side by side: the
    /// painted one down the middle first, then each drawn line.
    /// `centerBerm`/`centerOffset` are the strongest of them at a sample.
    public internal(set) var insideLanes: [InsideLane]
    /// Where leaving a pocket's berm throws a ship, sample by sample.
    public let toss: [Toss?]
    /// The curve each jump flies, keyed by the sample of the pocket it lands
    /// in (`Toss.landing`). See `TossCurve`.
    public private(set) var tossCurves: [Int: TossCurve] = [:]
    /// The same curves in lap order, so an engine tick visits them the same way every time.
    public private(set) var tossCurveList: [TossCurve] = []
    /// The solid blocks on the road.
    public let blocks: [Block]
    /// Centre spine berm faces (0 off the road) at each sample.
    public let spineFace: [Double]
    /// Half-width of the grind rail on a spine top, in track units.
    public let spineGrind: [Double]
    /// Lateral half-width of the spine mound at each sample.
    public let spineReach: [Double]
    /// Where the spine centre runs across the road at each sample.
    public let spineOffset: [Double]
    /// Optional fork detours solved from the blueprint.
    public let forks: [ResolvedFork]

    /// Route selection is deliberately single-fork until every consumer can
    /// carry a route identity through the split and join.
    public static let maximumSupportedForks = 1
    /// The pilot-drawn ride lines, one array per line in blueprint order:
    /// how much of it lies at each sample (0 off it) and where it runs,
    /// signed like `Placement.offset`. A line that did not lay is all 0.
    /// They never pull a ship (Ian 2026-12-06); a saved `pull` is ignored.
    public let rideStrengths: [[Double]]
    public let rideOffsets: [[Double]]
    /// How far the ride lines opened each rail out at each sample (the
    /// widest line wins); empty with no line.
    let rideOpenLeft: [Double]
    let rideOpenRight: [Double]
    /// The rails before the ride line cut the road back, for the builder
    /// to ghost what was cut. Equal to the widths with no cut.
    public let uncutLeft: [Double]
    public let uncutRight: [Double]
    /// A line was drawn, pull or not: the builder and the race show it.
    public var hasRideLine: Bool { rideStrengths.contains { $0.contains { $0 > 0 } } }
    /// Each cutout the ride line opened past a rail: a jump, ridden from
    /// `start` through its deepest point `peak` to `end`.
    public struct RideCutout: Equatable, Sendable {
        public var side: RailSide
        public var start: Int
        public var peak: Int
        public var end: Int
        public var depth: Double
    }
    public let rideCutouts: [RideCutout]
    /// One solved 3D Supercross mound crest along the lap.
    public struct MoundCrest: Equatable, Sendable {
        public var section: Int
        public var mound: Int
        public var sampleIndex: Int
        public var arcLength: Double
        public var height: Double
        public var plateau: Double
        public var startArc: Double
        public var endArc: Double
        public var lipArc: Double
    }
    /// Vertical Supercross mound height above the base road at each sample,
    /// in ship radii. Zero off rhythm sections.
    public let moundHeight: [Double]
    /// Along-road slope of the Supercross mounds at each sample, in ship
    /// radii per track unit (positive climbing takeoff, negative descending landing).
    public let moundSlope: [Double]
    /// True where a sample sits on a flat tabletop plateau.
    public let moundPlateau: [Bool]
    /// Index into `moundCrests` of the mound owning each sample (-1 off mounds).
    public let moundOwner: [Int]
    /// Every solved 3D Supercross mound crest on the track.
    public let moundCrests: [MoundCrest]
    public var hasSupercrossMounds: Bool { !moundCrests.isEmpty }
    let jumpZones: [[JumpZone]]
    /// The pieces this track was solved from. Kept so renderers read the
    /// warbles off the track they are drawing instead of looking the
    /// blueprint back up by id, which silently misses custom tracks.
    public let blueprint: TrackBlueprint
    /// The scenery this track draws when its blueprint was never dressed,
    /// worked out once here rather than on every frame that draws it.
    public private(set) var autoScenery = Scenery()
    /// What the track looks like past its rails: as painted, or as picked.
    public var scenery: Scenery { blueprint.scenery ?? autoScenery }

    /// Where a spot sits across the road, as -1 (right rail) to 1 (left rail).
    public func across(offset: Double, at index: Int) -> Double {
        let width = offset >= 0 ? leftWidth[index] : rightWidth[index]
        return width > 1e-9 ? max(-1, min(1, offset / width)) : 0
    }

    /// The offset from the centreline of a place set `across` the road.
    public func offset(across: Double, at index: Int) -> Double {
        across * (across >= 0 ? leftWidth[index] : rightWidth[index])
    }

    /// `across`, measured on the road before a ride line cut it: the scale a
    /// ride line is drawn and laid on.
    public func uncutAcross(offset: Double, at index: Int) -> Double {
        let width = offset >= 0 ? uncutLeft[index] : uncutRight[index]
        return width > 1e-9 ? max(-1, min(1, offset / width)) : 0
    }

    /// Where a spot sits across the road a drawn inside line is laid on
    /// (`lineWidth`), -1...1.
    public func insideLineAcross(offset: Double, at index: Int) -> Double {
        let width = lineWidth.indices.contains(index) ? lineWidth[index] : 0
        return width > 1e-9 ? max(-1, min(1, offset / width)) : 0
    }

    /// The offset from the centreline of a drawn inside line's `across`.
    public func insideLineOffset(across: Double, at index: Int) -> Double {
        across * (lineWidth.indices.contains(index) ? lineWidth[index] : 0)
    }

    /// The offset of a place set `across` the uncut road.
    public func uncutOffset(across: Double, at index: Int) -> Double {
        across * (across >= 0 ? uncutLeft[index] : uncutRight[index])
    }

    /// Pockets for one rhythm in lap flight order -- pin numbers, toss links,
    /// and `layTosses` all use this order, not raw sample index.
    public func rhythmPocketsInLapOrder(_ rhythm: Int) -> [RhythmPocket] {
        rhythmPockets.filter { $0.rhythm == rhythm }
    }

    /// Arc length a bridge takes to climb up or come back down.
    public static let rampLength = 0.5

    /// On the deck rather than the ground: past halfway up the ramp.
    public func isRaised(_ index: Int) -> Bool { deck[index] >= 0.5 }

    /// Which level a sample is on: the nearest whole tier.
    public func tier(_ index: Int) -> Int { Int((deck[index] + 0.5).rounded(.down)) }

    /// The highest level on the lap.
    public var topTier: Int { Int(((deck.max() ?? 0) + 0.5).rounded(.down)) }

    public var hasBridges: Bool { deck.contains { $0 > 0 } && deck.contains { $0 < 1 } }

    /// Crossings the builder should flag: levels that could not be separated.
    public var unsafeCrossings: [Crossing] { crossings.filter { $0.problem != nil } }

    /// Two spots on the lap can touch: the same level, or so close along the
    /// lap that they are one stretch of road halfway up a ramp.
    public func sameLevel(_ a: Int, _ b: Int) -> Bool {
        if abs(deck[a] - deck[b]) < 0.5 { return true }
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

    /// Where on the lap a spot sits, in arc length. Nil for a piece the
    /// track does not have.
    public func arcLength(of spot: TrackBlueprint.Spot) -> Double? {
        guard pieceSpans.indices.contains(spot.piece) else { return nil }
        let span = pieceSpans[spot.piece]
        return span.lowerBound + (span.upperBound - span.lowerBound) * min(1, max(0, spot.along))
    }

    /// The spot at an arc length round the lap.
    public func spot(atArcLength arcLength: Double) -> TrackBlueprint.Spot {
        let wrapped = arcLength.truncatingRemainder(dividingBy: totalLength)
        let target = wrapped < 0 ? wrapped + totalLength : wrapped
        let piece = pieceSpans.firstIndex { target >= $0.lowerBound && target < $0.upperBound } ?? max(0, pieceSpans.count - 1)
        guard pieceSpans.indices.contains(piece) else { return TrackBlueprint.Spot(piece: 0, along: 0) }
        let span = pieceSpans[piece]
        let length = span.upperBound - span.lowerBound
        return TrackBlueprint.Spot(piece: piece, along: length > 0 ? min(1, max(0, (target - span.lowerBound) / length)) : 0)
    }

    /// Samples either side of the last known one that placement searches.
    public static let placementWindow = 32

    /// Validates whether a blueprint satisfies all mathematical constraints to form a closed loop.
    /// Returns nil if valid, or a descriptive message if invalid.
    public static func validate(blueprint: TrackBlueprint) -> String? {
        let pieces = blueprint.pieces
        guard pieces.count >= 3 else {
            return "Track needs at least 3 pieces"
        }
        if let problem = blueprint.forkProblem { return problem }
        // The lap by road 2 was closed by road 1's.
        if blueprint.loop != nil { return nil }
        let probe = Self.lay(pieces, flex: [0, 0])
        guard probe.flexDirections.count == 2 else {
            return "Needs exactly 2 flex straights to close (currently \(probe.flexDirections.count))"
        }
        let turns = (probe.heading / (2 * .pi)).rounded()
        let deg = (probe.heading * 180 / .pi).rounded()
        guard abs(probe.heading - turns * 2 * .pi) < 1e-6 else {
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

    /// Whether an open list of pieces has sane dimensions and a total arc length
    /// an online shared course is allowed to tessellate (main loop and fork alternates).
    public static func reasonablePieceRun(_ pieces: [TrackBlueprint.Piece]) -> Bool {
        var length = 0.0
        for piece in pieces {
            guard (0.05...10).contains(piece.halfWidth),
                  (0.05...10).contains(piece.endHalfWidth ?? piece.halfWidth) else { return false }
            switch piece.warble {
            case let .alternating(period, _), let .whoops(period, _), let .teeth(_, period, _):
                guard period >= 0.01 else { return false }
            default: break
            }
            switch piece.shape {
            case .flex: continue
            case let .straight(run):
                guard run >= 0.01 else { return false }
                length += run
            case let .arc(radius, degrees):
                guard radius >= 0.01, abs(degrees) >= 0.01 else { return false }
                length += radius * abs(degrees) * .pi / 180
            case .bankTurn, .hairpin:
                length += .pi * (piece.halfWidth + hairpinGap)
            case .split, .merge:
                length += yBend(halfWidth: piece.halfWidth).length
            }
        }
        return (1...250).contains(length)
    }

    /// Max polyline points while laying a fork alternate (defense in depth).
    static let forkAlternatePointLimit = 2_000

    /// A piece of a track that will not close, laid where it falls.
    public struct SketchPiece: Sendable {
        public var points: [SIMD2<Double>]
        public var halfWidth: Double
        public var isFlex: Bool
    }

    /// A blueprint that will not close, laid end to end anyway so the
    /// builder can still show what is wrong with it. The flex straights take
    /// whatever lengths bring the end nearest the start, clamped to a sliver
    /// when the loop cannot close; the gap from `end` back to the origin is
    /// what is left to fix.
    public static func sketch(blueprint: TrackBlueprint) -> (pieces: [SketchPiece], end: SIMD2<Double>) {
        let pieces = blueprint.pieces
        let probe = lay(pieces, flex: Array(repeating: 0, count: pieces.count))
        var flex = Array(repeating: 1.0, count: probe.flexDirections.count)
        if probe.flexDirections.count == 2 {
            let first = probe.flexDirections[0]
            let second = probe.flexDirections[1]
            let determinant = first.x * second.y - first.y * second.x
            if abs(determinant) > 1e-3 {
                let gap = -probe.end
                let a = (gap.x * second.y - gap.y * second.x) / determinant
                let b = (first.x * gap.y - first.y * gap.x) / determinant
                flex = [min(8, max(0.15, a)), min(8, max(0.15, b))]
            }
        }
        let laid = lay(pieces, flex: flex)
        let sketched = pieces.indices.map { index -> SketchPiece in
            let from = laid.pieceStarts[index]
            let to = index + 1 < pieces.count ? laid.pieceStarts[index + 1] : laid.points.count
            let tail = index + 1 < pieces.count ? laid.points[to] : laid.end
            var isFlex = false
            if case .flex = pieces[index].shape { isFlex = true }
            return SketchPiece(points: Array(laid.points[from ..< to]) + [tail], halfWidth: pieces[index].halfWidth, isFlex: isFlex)
        }
        return (sketched, laid.end)
    }

    public init(blueprint: TrackBlueprint) {
        let blueprint = blueprint.bareAtFork()
        let pieces = blueprint.pieces
        let laid: Laid
        if let loop = blueprint.loop {
            laid = Self.lay(pieces, flex: loop.flex, loop: loop)
        } else {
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
            laid = Self.lay(pieces, flex: [a, b])
        }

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
            let tapers: Bool
            tapers = piece.shape.uTurnLeft == nil
            keys.append((bounds.end - ease, tapers ? piece.endHalfWidth ?? piece.halfWidth : piece.halfWidth))
        }
        // Handles and painted berms, in laid units round the lap.
        func laidArc(_ spot: TrackBlueprint.Spot) -> Double? {
            guard laid.bounds.indices.contains(spot.piece) else { return nil }
            let bounds = laid.bounds[spot.piece]
            return bounds.start + (bounds.end - bounds.start) * min(1, max(0, spot.along))
        }
        // Rhythm sections lay their own handles on top of the
        // pilot's: a pocket on its rail, and with a chicane the other rail
        // pulled in opposite it.
        let rhythm = Self.layRhythms(blueprint.rhythms, arc: laidArc, length: laid.length) { Self.baseWidth(at: $0, keys: keys, length: laid.length) }
        let allHandles = blueprint.handles + rhythm.handles
        // The pilot's handles are symmetric; a jump's pocket may have its
        // own landing and takeoff walls.
        let walls = blueprint.handles.map { _ in (landing: 1.0, takeoff: 1.0) } + rhythm.walls
        let marks = RailSide.allCases.map { side in
            (zip(allHandles, walls)
                .filter { $0.0.side == side }
                .compactMap { handle, wall -> Mark? in
                    let reach = Self.handleReach(for: handle.offset, asked: handle.reach)
                    return laidArc(handle.at).map { (at: $0, offset: handle.offset, reach: reach * wall.landing, exit: reach * wall.takeoff) }
                }
                + rhythm.chicanes.filter { $0.side == side }.map { (at: $0.at, offset: $0.offset, reach: $0.reach, exit: $0.reach) })
                .sorted { $0.at < $1.at }
        }
        let stretches = Self.bermRuns(blueprint.migratingPieceBerms().berms, arc: laidArc, length: laid.length)
        // Painted inside berms hold like a rail berm does, easing in over
        // `bermLead`; a track without any painted takes the drawn ones.
        // Slopes ease in like berms, each on its own: where two overlap,
        // the stronger pulls.
        func sample(atLaidArc s: Double) -> Int {
            var target = s / laid.length * running
            target = target.truncatingRemainder(dividingBy: running)
            if target < 0 { target += running }
            return samples.firstIndex { $0.arcLength >= target } ?? 0
        }
        let slopeRuns = blueprint.slopes.map { stretch -> (runs: [BermRun], radians: Double, world: SIMD2<Double>?) in
            let radians = stretch.pullAngle * .pi / 180
            var world: SIMD2<Double>?
            if stretch.fixed == true, let from = laidArc(stretch.from), var to = laidArc(stretch.to) {
                if to <= from { to += laid.length }
                let middle = samples[sample(atLaidArc: from + (to - from) / 2)]
                world = middle.normal * sin(radians) + middle.tangent * cos(radians)
            }
            return (runs: Self.bermRuns([stretch], arc: laidArc, length: laid.length), radians: radians, world: world)
        }
        let insideRuns = blueprint.insideBerms.map { Self.bermRuns($0.map { TrackBlueprint.BermStretch(side: .left, from: $0.from, to: $0.to, depth: 1, bowl: $0.bowl, flare: $0.flare) }, arc: laidArc, length: laid.length) }
        // What each rail's handles ask for, and what they get to lean.
        let asked = marks.map { marks in
            samples.map { Self.railShape(marks, at: $0.arcLength / running * laid.length, length: laid.length) }
        }
        let pulled = asked.map { Self.leaningAtMost($0, segments: segments) }
        // Where a chicane pulls a rail, it may come in past `pinchFloor`.
        let floors = RailSide.allCases.map { side in
            let chicanes = rhythm.chicanes.filter { $0.side == side }.map { (at: $0.at, offset: $0.offset, reach: $0.reach, exit: $0.reach) }.sorted { $0.at < $1.at }
            return samples.map { sample in
                Self.railShape(chicanes, at: sample.arcLength / running * laid.length, length: laid.length) < -1e-6 ? Self.chicaneFloor : Self.pinchFloor
            }
        }

        var left: [Double] = []
        var right: [Double] = []
        // The rails without any handle at all: a fix never takes back more
        // than a handle gave.
        var naturalLeft: [Double] = []
        var naturalRight: [Double] = []
        var bermLeft = Array(repeating: 0.0, count: count)
        var bermRight = bermLeft
        var bermHoldLeft = Array(repeating: -1.0, count: count)
        var bermHoldRight = bermHoldLeft
        var bermSquishLeft = bermLeft
        var bermSquishRight = bermLeft
        var bermSlopeLeft = bermHoldLeft
        var bermSlopeRight = bermHoldLeft
        var bermBowlLeft = bermHoldLeft
        var bermBowlRight = bermHoldLeft
        var bermFormLeft = Array(repeating: 1.0, count: count)
        var bermFormRight = bermFormLeft
        var toothLeft = Array(repeating: 0.0, count: count)
        var toothRight = toothLeft
        var bermDeckLeft = bermLeft
        var bermDeckRight = bermLeft
        var insideThickness = bermFormLeft
        var bermBank = bermLeft
        var centerBerm = bermLeft
        var slopeAcross = bermLeft
        var slopeAlong = bermLeft
        var slopeFelt = bermLeft
        // Across the road, -1...1, for drawn lines; widths are known later.
        var centerAcross = bermLeft
        let laidLines = blueprint.insideLines.compactMap { line in
            Self.layLine(line, arc: laidArc, length: laid.length, curve: line.curve == true, handles: line.handles).map { (laid: $0, width: line.width) }
        }
        let lines = laidLines.map(\.laid)
        // The road a drawn line is laid across: the pieces' own widths,
        // before bunker teeth, kickers, rail handles or pinched inside
        // walls, so a line keeps its own shape beside them (Ian,
        // 2026-12-20: inside berms "should definitely be independent").
        var lineBase = Array(repeating: 0.0, count: count)
        var paintedLane = bermLeft
        var lineStrength = lines.map { _ in bermLeft }
        var lineAcross = lineStrength
        left.reserveCapacity(count)
        right.reserveCapacity(count)
        for (index, sample) in samples.enumerated() {
            let s = sample.arcLength / running * laid.length
            let base = Self.baseWidth(at: s, keys: keys, length: laid.length)
            lineBase[index] = base
            var inLeft = 0.0
            var inRight = 0.0
            if let slot = laid.bounds.firstIndex(where: { s >= $0.start && s < $0.end }),
               let warble = pieces[slot].warble {
                let bounds = laid.bounds[slot]
                if case .berm = warble {
                    // Read as a painted stretch, below.
                } else {
                    (inLeft, inRight) = Self.kick(warble, style: pieces[slot].toothStyle, at: s - bounds.start, along: bounds.end - bounds.start)
                    if case let .teeth(_, spacing, _) = warble, spacing > 0 {
                        // Teeth come last (Ian 2026-12-28: "they should have
                        // the least priority"): a tooth that any berm on its
                        // rail reaches, or comes within half a tooth of, is
                        // not there at all. Whole teeth only: fading them
                        // under the berm left one sawn-off stub at its end.
                        let first = bounds.start + floor(max(0, s - bounds.start) / spacing) * spacing
                        func berm(_ side: RailSide) -> Double {
                            (0 ... 8).reduce(0) { most, step in
                                let at = first + spacing * (Double(step) / 4 - 0.5)
                                return stretches.reduce(most) { $1.side == side ? max($0, Self.bermRun($1, at: at, length: laid.length).strength) : $0 }
                            }
                        }
                        if berm(.left) > 0.02 { inLeft = 0 }
                        if berm(.right) > 0.02 { inRight = 0 }
                        toothLeft[index] = inLeft; toothRight[index] = inRight
                    }
                }
            }
            let shapedLeft = pulled[RailSide.left.rawValue][index]
            let shapedRight = pulled[RailSide.right.rawValue][index]
            left.append(max(floors[RailSide.left.rawValue][index], base + shapedLeft - inLeft))
            right.append(max(floors[RailSide.right.rawValue][index], base + shapedRight - inRight))
            naturalLeft.append(max(Self.pinchFloor, base - inLeft))
            naturalRight.append(max(Self.pinchFloor, base - inRight))
            for run in stretches {
                if let form = Self.bermForm(run, at: s, length: laid.length) {
                    if run.side == .left { bermFormLeft[index] = form } else { bermFormRight[index] = form }
                }
                let felt = Self.bermRun(run, at: s, length: laid.length)
                if run.side == .left {
                    bermLeft[index] = max(bermLeft[index], felt.strength)
                    if felt.strength > 0.01 {
                        bermHoldLeft[index] = max(bermHoldLeft[index], max(0, run.hold))
                        bermSquishLeft[index] = 0
                        bermSlopeLeft[index] = max(bermSlopeLeft[index], run.slope)
                        bermBowlLeft[index] = max(bermBowlLeft[index], run.bowl)
                        bermDeckLeft[index] = max(bermDeckLeft[index], run.deck)
                    }
                } else {
                    bermRight[index] = max(bermRight[index], felt.strength)
                    if felt.strength > 0.01 {
                        bermHoldRight[index] = max(bermHoldRight[index], max(0, run.hold))
                        bermSquishRight[index] = 0
                        bermSlopeRight[index] = max(bermSlopeRight[index], run.slope)
                        bermBowlRight[index] = max(bermBowlRight[index], run.bowl)
                        bermDeckRight[index] = max(bermDeckRight[index], run.deck)
                    }
                }
                if insideRuns == nil {
                    centerBerm[index] = max(centerBerm[index], felt.center)
                    paintedLane[index] = centerBerm[index]
                }
            }
            for slope in slopeRuns {
                for run in slope.runs {
                    let felt = Self.bermRun(run, at: s, length: laid.length).strength * min(TrackBlueprint.slopeMaxDepth, run.depth)
                    guard felt > slopeFelt[index] else { continue }
                    slopeFelt[index] = felt
                    if let world = slope.world {
                        slopeAcross[index] = felt * simd_dot(world, samples[index].normal)
                        slopeAlong[index] = felt * simd_dot(world, samples[index].tangent)
                    } else {
                        slopeAcross[index] = felt * sin(slope.radians)
                        slopeAlong[index] = felt * cos(slope.radians)
                    }
                }
            }
            for run in insideRuns ?? [] {
                // Painting copies the drawn Silk berm's whole swell, so a
                // painted run swells Silk over its span (Ian 2026-12-06: the
                // painted ones were still flat-topped plateaus).
                let felt = Self.paintedBerm(run, at: s, length: laid.length)
                if felt > 0, run.bowl > 0, felt >= centerBerm[index] { insideThickness[index] = run.bowl }
                centerBerm[index] = max(centerBerm[index], felt)
                paintedLane[index] = centerBerm[index]
            }
            for (number, line) in lines.enumerated() {
                guard let felt = Self.lineHold(line, at: s, length: laid.length) else { continue }
                lineStrength[number][index] = felt.strength
                lineAcross[number][index] = felt.across
                guard felt.strength >= centerBerm[index] else { continue }
                centerBerm[index] = felt.strength
                centerAcross[index] = felt.across
            }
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
        for index in 0 ..< count {
            let outside: RailSide = curvature[index] >= 0 ? .right : .left
            // A straight has no outside, so a berm there is a plain banked
            // rail, not a bowl: the bank fades in with the corner.
            let corner = Self.smoothstep(0.05, 0.25, abs(curvature[index]))
            bermBank[index] = corner * (outside == .left ? bermLeft[index] : bermRight[index])
        }
        let unpinchedLeft = left
        let unpinchedRight = right
        Self.pinchInsideWalls(left: &left, right: &right, samples: samples, segments: segments)
        var inHairpin = Array(repeating: false, count: count)
        var hairpinTurns = Array(repeating: 0, count: count)
        var hairpinHill = Array(repeating: 0.0, count: count)
        var bankTurn = Array(repeating: 0.0, count: count)
        Self.squareHairpins(laid.hairpins, left: &left, right: &right, unpinchedLeft: unpinchedLeft, unpinchedRight: unpinchedRight, samples: samples, running: running, length: laid.length, inHairpin: &inHairpin, turns: &hairpinTurns, hill: &hairpinHill, bank: &bankTurn)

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

        // Where three stretches cross, or two bridges, stack them apart.
        // Walls pushed out by handles don't count: `clearRails` pulls those back
        // off any road on the same level.
        // Where road 2 meets another road it bridges over it (`ResolvedFork`),
        // so its lap keeps the levels it was given.
        let stacked = blueprint.loop != nil ? (deck: height, crossings: []) : Self.stackTiers(
            height: height, samples: samples,
            left: (0 ..< count).map { min(left[$0], naturalLeft[$0]) },
            right: (0 ..< count).map { min(right[$0], naturalRight[$0]) },
            length: running
        )
        let deck = stacked.deck
        height = deck.map { min(1, $0) }

        var heldLeft = Array(repeating: 0.0, count: count)
        var heldRight = heldLeft
        if !allHandles.isEmpty || !rhythm.chicanes.isEmpty {
            let unpinchedLeft = naturalLeft
            let unpinchedRight = naturalRight
            Self.pinchInsideWalls(left: &naturalLeft, right: &naturalRight, samples: samples, segments: segments)
            Self.squareHairpins(laid.hairpins, left: &naturalLeft, right: &naturalRight, unpinchedLeft: unpinchedLeft, unpinchedRight: unpinchedRight, samples: samples, running: running, length: laid.length, inHairpin: &inHairpin, turns: &hairpinTurns, hill: &hairpinHill, bank: &bankTurn)
            Self.clearRails(
                left: &left, right: &right,
                naturalLeft: naturalLeft, naturalRight: naturalRight,
                samples: samples, segments: segments, height: deck, length: running
            )
            // What each rail's handles asked for, less how far it moved.
            for index in 0 ..< count {
                heldLeft[index] = asked[RailSide.left.rawValue][index] - (left[index] - naturalLeft[index])
                heldRight[index] = asked[RailSide.right.rawValue][index] - (right[index] - naturalRight[index])
            }
        }

        // The ride lines: where each runs, and the road it cuts away outside
        // a corridor round it. Never in a hairpin or bank turn, and never
        // over the grid, where the field lines up abreast. Where several
        // lines open the same rail, the widest opening wins.
        let uncutLeft = left
        let uncutRight = right
        var rideStrengths: [[Double]] = []
        var rideOffsets: [[Double]] = []
        var openedLeft: [Double] = []
        var openedRight: [Double] = []
        if !blueprint.rideLines.isEmpty {
            let spare = Self.gridBack(TrackEngine.maximumRivals) * Self.gridScale(length: running) + 0.25
            var openLeft = Array(repeating: 0.0, count: count)
            var openRight = openLeft
            for ride in blueprint.rideLines {
                var strength = Array(repeating: 0.0, count: count)
                var offsets = strength
                defer { rideStrengths.append(strength); rideOffsets.append(offsets) }
                guard let line = Self.layLine(TrackBlueprint.InsideLine(points: ride.points), arc: laidArc, length: laid.length, limit: TrackBlueprint.rideOvershoot, smoothing: Self.rideSmoothing, curve: ride.curve == true, handles: ride.handles) else { continue }
                // Where the line runs past a rail, that rail opens out round
                // it, smoothed along the lap so the bulge eases in like the track.
                var lineLeft = Array(repeating: 0.0, count: count)
                var lineRight = lineLeft
                for index in 0 ..< count {
                    let s = samples[index].arcLength / running * laid.length
                    guard let felt = Self.lineHold(line, at: s, length: laid.length) else { continue }
                    strength[index] = felt.strength
                    let offset = felt.across * (felt.across >= 0 ? uncutLeft[index] : uncutRight[index])
                    offsets[index] = offset
                    guard !inHairpin[index], bankTurn[index] == 0 else { continue }
                    lineLeft[index] = felt.strength * max(0, offset + Self.rideRoom - uncutLeft[index])
                    lineRight[index] = felt.strength * max(0, -offset + Self.rideRoom - uncutRight[index])
                }
                lineLeft = Self.easedAlongLap(lineLeft, samples: samples, length: running)
                lineRight = Self.easedAlongLap(lineRight, samples: samples, length: running)
                for index in 0 ..< count {
                    openLeft[index] = max(openLeft[index], lineLeft[index])
                    openRight[index] = max(openRight[index], lineRight[index])
                }
            }
            openedLeft = openLeft
            openedRight = openRight
            for index in 0 ..< count {
                left[index] += openLeft[index]
                right[index] += openRight[index]
            }
            // A cutting line trims the road to its corridor. Under two
            // cutting lines the road keeps the wider of the two trims.
            let opened = (left, right)
            var trimmed: (left: Double, right: Double)?
            for index in 0 ..< count {
                trimmed = nil
                guard !inHairpin[index], bankTurn[index] == 0 else { continue }
                let arc = samples[index].arcLength
                for (number, ride) in blueprint.rideLines.enumerated() where ride.cut {
                    let share = rideStrengths[number][index]
                        * Self.smoothstep(0.3, 0.6, arc)
                        * Self.smoothstep(spare, spare + 0.4, running - arc)
                    guard share > 0 else { continue }
                    let offset = rideOffsets[number][index]
                    let l = opened.0[index] - share * max(0, opened.0[index] - max(Self.pinchFloor, offset + Self.rideCorridor))
                    let r = opened.1[index] - share * max(0, opened.1[index] - max(Self.pinchFloor, -offset + Self.rideCorridor))
                    trimmed = (max(trimmed?.left ?? l, l), max(trimmed?.right ?? r, r))
                }
                if let trimmed {
                    left[index] = trimmed.left
                    right[index] = trimmed.right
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
        self.inHairpin = inHairpin
        sprintZone = Self.sprintZones(curvature: curvature, segments: segments)
        self.hairpinHill = hairpinHill
        self.bankTurn = bankTurn
        self.height = height
        self.deck = deck
        crossings = stacked.crossings
        // A hairpin's outside wall is one wide berm: it carries the ship round
        // without driving it (`TrackEngine.strike` drops the berm's drive there).
        for index in 0 ..< count where hairpinTurns[index] != 0 {
            if hairpinTurns[index] > 0 { bermRight[index] = 1 } else { bermLeft[index] = 1 }
        }
        slope = slopeAcross
        self.slopeAlong = slopeAlong
        self.heldLeft = heldLeft
        self.heldRight = heldRight
        rhythmHandles = rhythm.handles
        let scale = running / laid.length
        pieceSpans = laid.bounds.map { ($0.start * scale) ... ($0.end * scale) }
        func sample(atLaid s: Double) -> Int {
            var target = (s * scale).truncatingRemainder(dividingBy: running)
            if target < 0 { target += running }
            return samples.firstIndex { $0.arcLength >= target } ?? 0
        }
        rhythmPockets = rhythm.pockets.map {
            RhythmPocket(rhythm: $0.rhythm, pocket: $0.pocket, side: $0.side, sampleIndex: sample(atLaid: $0.at))
        }
        // A drawn line is laid across `lineBase`, not the rails, so teeth,
        // kickers and handles never bend it. It only gives way where a
        // wall actually stands across it.
        func offsets(_ across: [Double]) -> [Double] {
            (0 ..< count).map { index in
                let a = across[index]
                let want = a * lineBase[index]
                return a >= 0 ? min(want, uncutLeft[index]) : max(want, -uncutRight[index])
            }
        }
        self.rideStrengths = rideStrengths
        self.rideOffsets = rideOffsets
        rideOpenLeft = openedLeft
        rideOpenRight = openedRight
        self.uncutLeft = uncutLeft
        self.uncutRight = uncutRight
        lineWidth = lineBase
        centerOffset = offsets(centerAcross)
        insideLanes = [InsideLane(strength: paintedLane, offset: Array(repeating: 0, count: count), thickness: insideThickness.contains(where: { $0 != 1 }) ? insideThickness : [])]
            + zip(zip(lineStrength, lineAcross), laidLines).map { pair, line in
                let width = line.width.map { min(TrackBlueprint.InsideLine.widthRange.upperBound, max(TrackBlueprint.InsideLine.widthRange.lowerBound, $0)) }
                return InsideLane(strength: pair.0, offset: offsets(pair.1), thickness: width.map { Array(repeating: $0, count: count) } ?? [])
            }
        var tosses = Self.layTosses(
            pockets: rhythm.pockets,
            rhythms: blueprint.rhythms,
            samples: samples,
            left: left,
            right: right,
            running: running,
            laidLength: laid.length,
            sampleAtLaid: sample(atLaid:)
        )
        let ridden = Self.layRideTosses(samples: samples, left: left, right: right, uncutLeft: uncutLeft, uncutRight: uncutRight, length: running)
        for (index, ride) in ridden.tosses.enumerated() where tosses[index] == nil {
            tosses[index] = ride
        }
        // Resolve conflicts after every source of berms, including legacy
        // tracks, hairpins and user edits. Keep the opposite rail usable.
        let zones = Self.layJumpZones(pockets: rhythm.pockets, cutouts: ridden.cutouts, landing: blueprint.rideLanding(at:),
                                      tosses: tosses, samples: samples, scale: scale, length: running)
        jumpZones = zones
        for i in samples.indices {
            let leftJump = zones[RailSide.left.rawValue][i] != .clear
            let rightJump = zones[RailSide.right.rawValue][i] != .clear
            if leftJump { bermLeft[i] = 0 }
            if rightJump { bermRight[i] = 0 }
            if curvature[i] >= 0 ? rightJump : leftJump { bermBank[i] = 0 }
        }
        self.bermLeft = bermLeft
        self.bermRight = bermRight
        self.bermHoldLeft = bermHoldLeft
        self.bermHoldRight = bermHoldRight
        self.bermSquishLeft = bermSquishLeft
        self.bermSquishRight = bermSquishRight
        self.bermSlopeLeft = bermSlopeLeft
        self.bermSlopeRight = bermSlopeRight
        self.bermBowlLeft = bermBowlLeft
        self.bermBowlRight = bermBowlRight
        self.bermFormLeft = bermFormLeft
        self.bermFormRight = bermFormRight
        self.toothLeft = toothLeft
        let guardRuns = Self.bermRuns(blueprint.guardRails, arc: laidArc, length: laid.length)
        let guards = [RailSide.left, .right].map { side in
            samples.map { sample in
                let s = sample.arcLength / running * laid.length
                return guardRuns.contains { $0.side == side && ($0.ring || (s >= $0.start && s <= $0.end) || s + laid.length <= $0.end) }
            }
        }
        guardLeft = guards[0]
        guardRight = guards[1]
        self.toothRight = toothRight
        self.bermDeckLeft = bermDeckLeft
        self.bermDeckRight = bermDeckRight
        self.bermBank = bermBank
        self.centerBerm = centerBerm
        rideCutouts = ridden.cutouts
        toss = tosses
        let solidIslands = blueprint.islands.filter { !$0.isSpine }
        blocks = Self.layBlocks(
            solidIslands,
            arc: laidArc,
            samples: samples,
            left: uncutLeft,
            right: uncutRight,
            height: deck,
            scale: scale,
            sampleAtLaid: sample(atLaid:)
        )
        var spineFace = Array(repeating: 0.0, count: count)
        var spineGrind = Array(repeating: 0.0, count: count)
        var spineReach = Array(repeating: 0.0, count: count)
        var spineOffset = Array(repeating: 0.0, count: count)
        for island in blueprint.islands where island.isSpine {
            guard let mid = laidArc(island.at) else { continue }
            let half = max(0.02, island.length / 2)
            let lead = min(Self.bermLead, half * 0.45)
            let extent = half + lead
            let face = min(2, max(0, island.faceSlope ?? 1))
            // The flat top is a share of the spine's own width (it was sized
            // off the road and covered all of it); the faces run out past it.
            let grind = Self.spineTop(island)
            let lateralHalf = Self.spineHalf(island)
            let across = max(-1, min(1, island.across))
            for sample in samples.indices {
                var along = samples[sample].arcLength / running * laid.length
                along -= laid.length * (along / laid.length).rounded()
                var gap = along - mid
                gap -= laid.length * (gap / laid.length).rounded()
                guard abs(gap) <= extent else { continue }
                let u = gap + extent
                let envelope = Self.paintedBermEnvelope(at: u, along: 2 * extent)
                guard envelope > 0 else { continue }
                let felt = face * envelope
                let widthAt = across >= 0 ? left[sample] : right[sample]
                let offset = across * widthAt
                if felt >= spineFace[sample] {
                    spineOffset[sample] = offset
                }
                spineFace[sample] = max(spineFace[sample], felt)
                spineGrind[sample] = max(spineGrind[sample], grind * envelope)
                spineReach[sample] = max(spineReach[sample], min(lateralHalf, 0.85 * widthAt) * envelope)
            }
        }
        self.spineFace = spineFace
        self.spineGrind = spineGrind
        self.spineReach = spineReach
        self.spineOffset = spineOffset
        pieceSamples = laid.pieceStarts.map { $0 * Self.samplesPerSegment }
        if let range = blueprint.forkRange, blueprint.loop == nil, let lap = blueprint.secondRoad, let second = lap.forkRange {
            self.forks = [Self.secondRoad(TrackGeometry(blueprint: lap), fork: range, second: second, main: samples, pieceSamples: pieceSamples, left: left, right: right, running: running)]
        } else if blueprint.loop != nil {
            self.forks = []
        } else {
        self.forks = Self.resolveForks(blueprint.forks, main: samples, segments: segments, running: running, laidArc: laidArc, laidLength: laid.length, pieceStarts: laid.bounds,
                                        roadHalfWidth: blueprint.pieces.first?.halfWidth ?? 0.5)
        }
        pads = Self.layPads(
            blueprint.pads,
            arc: laidArc,
            samples: samples,
            running: running,
            laidLength: laid.length
        )
        let laidMounds = Self.laySupercrossMounds(
            blueprint.supercrossRhythms,
            arc: laidArc,
            samples: samples,
            running: running,
            laidLength: laid.length,
            sampleAtLaid: sample(atLaid:)
        )
        moundHeight = laidMounds.height
        moundSlope = laidMounds.slope
        moundPlateau = laidMounds.plateau
        moundOwner = laidMounds.owner
        moundCrests = laidMounds.crests
        autoScenery = Scenery.generated(for: self)
        closeCutsAtIslands()
        if !blueprint.rhythms.isEmpty {
            tossCurves = TrackEngine.layTossCurves(on: self)
            tossCurveList = tossCurves.sorted { $0.key < $1.key }.map(\.value)
        }
    }

    /// Share of a corner's radius the inside wall may use, bend included.
    /// Past 1 the wall runs backwards and folds; 0.8 keeps it well clear.
    public static let pinchShare = 0.8
    /// How steeply a pinch closes in and opens out: width per unit along.
    public static let pinchSlope = 0.6
    /// A pinch never squeezes a lane thinner than this, rail to centre.
    public static let pinchFloor = 0.06
    /// Road a cut ride line keeps either side of itself.
    public static let rideCorridor = 0.16
    /// Road an opened rail keeps past the ride line: a hull's width, so a
    /// ship flying the line rides the cutout's rail and is thrown off it.
    public static let rideRoom = 0.05
    /// How far either way a ride stroke is smoothed before it opens the
    /// rail: light, so the cutout follows the stroke; `easedAlongLap` then
    /// eases the opened rail like the track.
    public static let rideSmoothing = 0.12
    /// How far either way each pass eases an opened rail along the lap.
    public static let rideEase = 0.08

    /// A cutout must open the rail at least this far to count as a jump.
    public static let rideJumpFloor = 0.03
    /// How far ahead the next cutout may sit and still be the landing.
    public static let rideJumpReach = 2.0

    /// Every cutout a ride line opens is a jump (Ian, 2026-12-05: "those
    /// cutout pieces should be the jumps"): a ship riding its rail is
    /// thrown off the way out, at the steepest the rail climbs back in,
    /// harder the deeper the cutout, toward the next cutout ahead (or the
    /// far side of the road just past it when none is near).
    static func layRideTosses(samples: [Sample], left: [Double], right: [Double], uncutLeft: [Double], uncutRight: [Double], length: Double) -> (tosses: [Toss?], cutouts: [RideCutout]) {
        let count = samples.count
        var tosses = [Toss?](repeating: nil, count: count)
        typealias Cutout = RideCutout
        var cutouts: [Cutout] = []
        for side in [RailSide.left, .right] {
            let open = (0 ..< count).map { side == .left ? left[$0] - uncutLeft[$0] : right[$0] - uncutRight[$0] }
            guard let quiet = open.indices.first(where: { open[$0] < rideJumpFloor }) else { continue }
            var current: Cutout?
            for step in 1 ... count {
                let index = (quiet + step) % count
                if open[index] >= rideJumpFloor {
                    if current == nil { current = Cutout(side: side, start: index, peak: index, end: index, depth: 0) }
                    current!.end = index
                    if open[index] > current!.depth {
                        current!.peak = index
                        current!.depth = open[index]
                    }
                } else if let done = current {
                    cutouts.append(done)
                    current = nil
                }
            }
        }
        cutouts.sort { samples[$0.peak].arcLength < samples[$1.peak].arcLength }
        func ahead(_ from: Int, _ to: Int) -> Double {
            var run = samples[to].arcLength - samples[from].arcLength
            if run < 0 { run += length }
            return run
        }
        for (number, cutout) in cutouts.enumerated() {
            let rail = cutout.side == .left ? left : right
            let uncut = cutout.side == .left ? uncutLeft : uncutRight
            var pitch = 0.0
            var index = cutout.peak
            while index != cutout.end {
                let next = (index + 1) % count
                var run = samples[next].arcLength - samples[index].arcLength
                if run <= 0 { run += length }
                pitch = max(pitch, atan2(rail[index] - rail[next], run))
                index = next
            }
            let others = cutouts.indices.filter { $0 != number }.map { cutouts[$0] }
            let next = others.min { ahead(cutout.peak, $0.peak) < ahead(cutout.peak, $1.peak) }
            let landing: Int
            let landingSide: RailSide
            if let next, ahead(cutout.peak, next.peak) <= rideJumpReach {
                landing = next.peak
                landingSide = next.side
            } else {
                var at = cutout.end
                repeat { at = (at + 1) % count }
                while at != cutout.end && ahead(cutout.end, at) < 0.6
                landing = at
                landingSide = cutout.side == .left ? .right : .left
            }
            let dig = min(1, cutout.depth / max(uncut[cutout.peak], 0.05))
            let toss = Toss(side: cutout.side, landing: landing, landingSide: landingSide,
                            strength: min(1, 0.35 + 0.65 * dig), pitch: min(maxTossPitch, pitch), ride: true)
            // The whole closing face is available, including short, steep cutouts.
            let through = ahead(cutout.peak, cutout.end)
            index = cutout.peak
            while ahead(cutout.peak, index) <= through {
                if tosses[index] == nil { tosses[index] = toss }
                index = (index + 1) % count
                if index == cutout.peak { break }
            }
        }
        return (tosses, cutouts)
    }

    /// `values` widened by the blur's reach, then averaged three times over
    /// `rideEase` of lap either way, wrapping past the line. The widening
    /// keeps the eased rail at least as far out as asked everywhere; the
    /// three-deep box blur is near a bell, so the opening starts and ends
    /// with no corner in it.
    static func easedAlongLap(_ values: [Double], samples: [Sample], length: Double) -> [Double] {
        guard values.contains(where: { $0 > 0 }) else { return values }
        let count = values.count
        func pass(_ input: [Double], reach: Double, _ combine: ([Double]) -> Double) -> [Double] {
            (0 ..< count).map { index in
                var window = [input[index]]
                for direction in [-1, 1] {
                    var step = 1
                    while step < count / 2 {
                        let other = (index + direction * step + count) % count
                        var gap = abs(samples[other].arcLength - samples[index].arcLength)
                        gap = min(gap, length - gap)
                        guard gap <= reach else { break }
                        window.append(input[other])
                        step += 1
                    }
                }
                return combine(window)
            }
        }
        var current = pass(values, reach: 3 * rideEase) { $0.max() ?? 0 }
        for _ in 0 ..< 3 {
            current = pass(current, reach: rideEase) { $0.reduce(0, +) / Double($0.count) }
        }
        return current
    }

    /// Whether the ride line opened `side`'s rail out at a sample.
    public func rideOpens(_ side: RailSide, at index: Int) -> Bool {
        let open = side == .left ? rideOpenLeft : rideOpenRight
        return open.indices.contains(index) && open[index] > 0.005
    }

    /// How close a full chicane pulls its rail to the centreline: under a
    /// ship's radius, so no ship threads the middle between two pockets.
    public static let chicaneFloor = 0.02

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

    /// A rail a handle pushed out far enough to meet another stretch of the
    /// lap stops short of it, leaving `railClearance` and room for both to
    /// bend. Only the push is taken back, shared between the two walls by how
    /// far each was pushed -- never the track's own width -- and the stop
    /// eases in along the rail like a pinch, so it carries no kink.
    static func clearRails(
        left: inout [Double],
        right: inout [Double],
        naturalLeft: [Double],
        naturalRight: [Double],
        samples: [Sample],
        segments: [Double],
        height: [Double],
        length: Double
    ) {
        let count = samples.count
        let pushLeft = (0 ..< count).map { max(0, left[$0] - naturalLeft[$0]) }
        let pushRight = (0 ..< count).map { max(0, right[$0] - naturalRight[$0]) }
        let pushed = (0 ..< count).filter { pushLeft[$0] > 0 || pushRight[$0] > 0 }
        guard !pushed.isEmpty else { return }
        let room = railClearance + 2 * bendCap
        let widest = max(left.max() ?? 0, right.max() ?? 0)
        var capLeft = Array(repeating: Double.infinity, count: count)
        var capRight = capLeft
        func cap(_ index: Int, left isLeft: Bool, to width: Double) {
            if isLeft { capLeft[index] = min(capLeft[index], width) } else { capRight[index] = min(capRight[index], width) }
        }
        for i in pushed {
            let reach = max(left[i], right[i]) + widest + room
            for j in 0 ..< count where j != i {
                let gap = samples[j].point - samples[i].point
                let squared = simd_length_squared(gap)
                guard squared < reach * reach, squared > 1e-18 else { continue }
                let along = abs(samples[j].arcLength - samples[i].arcLength)
                guard min(along, length - along) > sameStretch else { continue }
                // A bridge deck over the road below is meant to cross it.
                guard abs(height[i] - height[j]) < 0.99 else { continue }
                let distance = squared.squareRoot()
                let toward = gap / distance
                // Each stretch reaches out only with the wall facing the
                // other, and only as far as that wall sticks out towards it.
                let a = simd_dot(toward, samples[i].normal)
                let b = -simd_dot(toward, samples[j].normal)
                let wallI = a >= 0 ? left[i] : right[i]
                let wallJ = b >= 0 ? left[j] : right[j]
                let pushI = a >= 0 ? pushLeft[i] : pushRight[i]
                let pushJ = b >= 0 ? pushLeft[j] : pushRight[j]
                let need = abs(a) * wallI + abs(b) * wallJ + room - distance
                let give = abs(a) * pushI + abs(b) * pushJ
                guard need > 0, give > 1e-12 else { continue }
                let share = min(1, need / give)
                if pushI > 0 { cap(i, left: a >= 0, to: wallI - share * pushI) }
                if pushJ > 0 { cap(j, left: b >= 0, to: wallJ - share * pushJ) }
            }
        }
        ease(&capLeft, segments: segments)
        ease(&capRight, segments: segments)
        for index in 0 ..< count {
            left[index] = min(left[index], max(capLeft[index], naturalLeft[index]))
            right[index] = min(right[index], max(capRight[index], naturalRight[index]))
        }
    }

    /// Limits how fast a cap may change along the loop, only ever lowering it.
    static func ease(_ cap: inout [Double], segments: [Double], slope: Double = pinchSlope) {
        let count = cap.count
        for _ in 0 ..< 2 {
            for step in 1 ... count {
                let index = step % count
                let previous = (index - 1 + count) % count
                cap[index] = min(cap[index], cap[previous] + slope * segments[previous])
            }
            for step in stride(from: count - 1, through: 0, by: -1) {
                let next = (step + 1) % count
                cap[step] = min(cap[step], cap[next] + slope * segments[step])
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

    /// Reconstruct the last settled width with the same interpolation as
    /// the current tick. Snapping only one end can skip the lip crossing.
    func previousRailGap(of ship: CarState, side: RailSide, deformation: RailDeformation) -> Double {
        let i = ship.sampleIndex
        let width = halfWidth(side, index: i, deformation: deformation)
        let gap = width - side.sign * ship.railOffset
        guard segmentLength[i] > 0 else { return gap }
        let t = min(1, max(0, (ship.lastProgress * totalLength - samples[i].arcLength) / segmentLength[i]))
        let next = halfWidth(side, index: (i + 1) % samples.count, deformation: deformation)
        return gap + (next - width) * t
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
    public func railOutward(
        _ side: RailSide,
        at placement: Placement,
        deformation: RailDeformation? = nil
    ) -> SIMD2<Double> {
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
    ///
    /// A `window` narrower than `placementWindow` is for marches that move a
    /// sample or two a step (the beam's `clearRun`, cast by every bot every
    /// tick): it tests a handful of segments instead of 65, and widens to the
    /// standard window, then the whole track, the moment the hint is behind.
    public func placement(of position: SIMD2<Double>, near hint: Int? = nil, window: Int = TrackGeometry.placementWindow) -> Placement {
        let count = samples.count
        let window = max(1, min(window, Self.placementWindow))
        if let hint, count > window * 2 + 1 {
            let windowed = nearest(to: position, from: hint - window, through: hint + window)
            var drift = ((windowed.sampleIndex - hint) % count + count) % count
            if drift > count / 2 { drift -= count }
            if abs(drift) < window { return windowed }
            if window < Self.placementWindow { return placement(of: position, near: hint) }
            // Lost track of it: look everywhere, but never jump off a bridge
            // onto the road underneath, or up onto one from below.
            return nearest(to: position, from: 0, through: count - 1, level: hasBridges ? tier(hint) : nil)
        }
        return nearest(to: position, from: 0, through: count - 1)
    }

    func nearest(to position: SIMD2<Double>, from lower: Int, through upper: Int, level: Int? = nil) -> Placement {
        let count = samples.count
        var bestIndex = 0
        var bestT = 0.0
        var bestClosest = samples[0].point
        var bestDistanceSquared = Double.greatestFiniteMagnitude
        for k in lower ... upper {
            let index = (k % count + count) % count
            if let level, tier(index) != level { continue }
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

    /// Ships per grid row.
    public static let gridColumns = 4
    /// Track units from the start line back to pole. Was 0.16 (Ian,
    /// 2026-12-20: "We should start way further back").
    /// 0.54 since b207 (Ian 2026-12-27: the race is slower, "bring in that
    /// starting lineup about 10%"); the gap likewise, from 0.55.
    public static let gridSetback = 0.54
    /// Track units from one ship on the grid to the next one behind it, at
    /// the front. The old grid put a ship every 0.25 (a quarter of its 1.0
    /// row); this is 2.2 times that, so the field starts strung out
    /// instead of crammed.
    public static let gridGap = 0.495
    /// How much longer each gap is than the one in front of it, as a share
    /// of `gridGap`: the gaps open up toward the back, where the last
    /// race's winner starts, from 2.2x the old gap at the front to 3x
    /// behind a full field (Ian, 2026-12-20: "The winner, who should be in
    /// the back, should have bigger gaps ... There should be 2 to 3 times
    /// more distance between each racer").
    public static let gridGapGrowth = 0.04
    /// The most of a lap a full grid may take up. A short track packs the
    /// whole grid in proportionally so the back of it never wraps round
    /// toward the first corner.
    public static let gridLapShare = 0.4

    /// How far behind the line `slot` sits on a lap long enough not to
    /// squeeze the grid.
    public static func gridBack(_ slot: Int) -> Double {
        let k = Double(max(0, slot))
        return gridSetback + gridGap * (k + gridGapGrowth * k * (k - 1) / 2)
    }

    /// The share of the full grid spacing a lap `length` long has room for:
    /// 1 on all but the shortest tracks.
    static func gridScale(length: Double) -> Double {
        let full = gridBack(TrackEngine.maximumRivals)
        return full > 0 ? min(1, gridLapShare * length / full) : 1
    }

    /// How far behind the line `slot` sits on this track.
    public func gridDistance(_ slot: Int) -> Double {
        Self.gridBack(slot) * Self.gridScale(length: totalLength)
    }

    public struct GridSlot: Equatable, Sendable {
        public var position: SIMD2<Double>
        public var heading: Double
        public var sampleIndex: Int
    }

    /// Four abreast behind the line, front row first, in echelon: every
    /// slot its own gap further back than the one before (`gridBack`), so
    /// every ship has clear road off its nose and the order off the line is
    /// never a tie.
    /// The lanes spread across most of the road (Ian, 2026-10-28: "more
    /// space to start") and pinch in where a road is narrow.
    public func gridSlot(_ slot: Int, shipRadius: Double) -> GridSlot {
        let columns = Self.gridColumns
        let column = slot % columns
        let index = index(from: 0, advancing: -gridDistance(slot))
        let sample = samples[index]
        let room = max(0, minimumHalfWidth(at: index) - shipRadius - 0.012)
        // Lanes evenly across ±spread, left to right: 0.75, 0.25, -0.25, -0.75.
        let lane = 1 - (2 * Double(column) + 1) / Double(columns)
        let lateral = lane * min(room, 0.32)
        return GridSlot(
            position: sample.point + sample.normal * lateral,
            heading: atan2(sample.tangent.y, sample.tangent.x),
            sampleIndex: index
        )
    }

    // MARK: Building

    struct Laid {
        var points: [SIMD2<Double>] = []
        var bounds: [(start: Double, end: Double)] = []
        var end = SIMD2<Double>(0, 0)
        var heading = 0.0
        var flexDirections: [SIMD2<Double>] = []
        var length = 0.0
        /// Where each piece's points begin in `points`.
        var pieceStarts: [Int] = []
        var hairpins: [Hairpin] = []
        /// Where each piece lets out, and which way.
        var ends: [(point: SIMD2<Double>, heading: Double)] = []
    }

    /// A hairpin as laid: the tip of its dividing wall, the way in, which
    /// way it turns, and how far the box's walls stand from the tip.
    struct Hairpin {
        var start: Double
        var end: Double
        var tip: SIMD2<Double>
        /// Along the way in.
        var along: SIMD2<Double>
        /// From the tip out to the way in's centreline.
        var out: SIMD2<Double>
        /// Positive left.
        var turn: Double
        /// Tip to each outside wall: the centreline radius plus the lane.
        var reach: Double
        /// A bank turn rather than a hill hairpin.
        var bank = false
    }

    /// Half the dividing wall's thickness: each lane's inside rail stands
    /// this far off the middle of the wall. Room for both sides to dent
    /// (`bendCap` each) without the wall going through itself.
    public static let hairpinGap = 0.06
    /// How far past each end of a hairpin its inside rail is kept unpinched,
    /// so the dividing wall runs straight into the tip.
    static let hairpinMargin = 0.6

    /// Rounds a hairpin off: the inside rail keeps its full width round the
    /// tip, so it wraps the wall's end, and the outside rail stays a full lane
    /// off the centreline, a smooth bowl the ship is swept round. `turns`
    /// records which way each hairpin sample bends (the outside is the other rail).
    static func squareHairpins(
        _ hairpins: [Hairpin],
        left: inout [Double],
        right: inout [Double],
        unpinchedLeft: [Double],
        unpinchedRight: [Double],
        samples: [Sample],
        running: Double,
        length: Double,
        inHairpin: inout [Bool],
        turns: inout [Int],
        hill: inout [Double],
        bank: inout [Double]
    ) {
        for pin in hairpins {
            for (index, sample) in samples.enumerated() {
                let s = sample.arcLength / running * length
                var gap = s - (pin.start + pin.end) / 2
                gap -= length * (gap / length).rounded()
                let half = (pin.end - pin.start) / 2
                guard abs(gap) <= half + hairpinMargin else { continue }
                if pin.turn > 0 { left[index] = unpinchedLeft[index] } else { right[index] = unpinchedRight[index] }
                guard abs(gap) <= half else {
                    // The outside rail eases back to whatever the next bend
                    // pinches it to: let go at the hairpin's last sample, it
                    // stepped in all at once, a crease across the road (Ian
                    // 2026-12-28: "weird crinkles in the map").
                    let hold = 1 - smoothstep(0, hairpinMargin, abs(gap) - half)
                    if pin.turn > 0 {
                        right[index] += (unpinchedRight[index] - right[index]) * hold
                    } else {
                        left[index] += (unpinchedLeft[index] - left[index]) * hold
                    }
                    continue
                }
                inHairpin[index] = true
                turns[index] = pin.turn > 0 ? 1 : -1
                let sign: Double = pin.turn > 0 ? 1 : -1
                let along = gap / max(half, 1e-9)
                if pin.bank {
                    bank[index] = sign * smoothstep(-1.0, -0.75, along) * (1 - smoothstep(0.0, 0.35, along))
                } else {
                    hill[index] = sign * (1 - smoothstep(0.7, 1.0, abs(along)))
                }
                if pin.turn > 0 { right[index] = unpinchedRight[index] } else { left[index] = unpinchedLeft[index] }
            }
        }
    }

    static func lay(_ pieces: [TrackBlueprint.Piece], flex: [Double], loop: SecondLoop? = nil) -> Laid {
        var laid = Laid()
        var position = SIMD2<Double>(0, 0)
        var heading = 0.0
        var distance = 0.0
        func straight(_ length: Double) {
            let direction = SIMD2(cos(heading), sin(heading))
            let cuts = max(1, Int((length / controlSpacing).rounded(.up)))
            for cut in 0 ..< cuts {
                laid.points.append(position + direction * (length * Double(cut) / Double(cuts)))
            }
            position += direction * length
            distance += length
        }
        func arc(_ radius: Double, _ sweep: Double) {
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
        for piece in pieces {
            let start = distance
            laid.pieceStarts.append(laid.points.count)
            switch piece.shape {
            case .straight, .flex:
                if case let .straight(fixed) = piece.shape {
                    straight(fixed)
                } else {
                    let slot = laid.flexDirections.count
                    laid.flexDirections.append(SIMD2(cos(heading), sin(heading)))
                    straight(slot < flex.count ? flex[slot] : 0)
                }
            case let .arc(radius, degrees):
                arc(radius, degrees * .pi / 180)
            case let .split(left):
                // Aside, then straight again. Road 1 goes away from road 2.
                let bend = yBend(halfWidth: piece.halfWidth), way = (left != (loop != nil) ? -1.0 : 1.0) * bend.sweep
                arc(bend.radius, way)
                arc(bend.radius, -way)
            case let .merge(left):
                let bend = yBend(halfWidth: piece.halfWidth), way = (left != (loop != nil) ? 1.0 : -1.0) * bend.sweep
                if let loop {
                    // Road 2's own pieces end wherever they were built to end:
                    // run from there to the mouth of the Y.
                    let along = SIMD2(cos(loop.heading), sin(loop.heading))
                    let aside = SIMD2(-along.y, along.x) * (way > 0 ? 1.0 : -1.0)
                    let mouth = loop.end - along * bend.run - aside * bend.aside
                    for part in run(from: position, heading: heading, to: mouth, heading: loop.heading, radius: max(0.8, piece.halfWidth * 1.7)) {
                        if part.sweep == 0 { straight(part.length) } else { arc(part.length / abs(part.sweep), part.sweep) }
                    }
                    position = mouth
                    heading = loop.heading
                }
                arc(bend.radius, way)
                arc(bend.radius, -way)
            case .hairpin, .bankTurn:
                let left = piece.shape.uTurnLeft ?? true
                let radius = piece.halfWidth + hairpinGap
                let turn: Double = left ? 1 : -1
                let sweep = Double.pi * turn
                let length = Double.pi * radius
                let along = SIMD2(cos(heading), sin(heading))
                let centre = position + SIMD2(-sin(heading), cos(heading)) * (radius * turn)
                let cuts = max(1, Int((length / controlSpacing).rounded(.up)))
                for cut in 0 ..< cuts {
                    let angle = heading + sweep * Double(cut) / Double(cuts)
                    laid.points.append(centre + SIMD2(sin(angle), -cos(angle)) * (radius * turn))
                }
                laid.hairpins.append(Hairpin(
                    start: start, end: start + length, tip: centre, along: along,
                    out: (position - centre) / radius, turn: turn, reach: radius + piece.halfWidth,
                    bank: { if case .bankTurn = piece.shape { true } else { false } }()
                ))
                heading += sweep
                position = centre + SIMD2(sin(heading), -cos(heading)) * (radius * turn)
                distance += length
            }
            laid.bounds.append((start, distance))
            laid.ends.append((position, heading))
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

    /// |bend| blurred along the road (a Gaussian of `sprintBlur` track units,
    /// as three box passes) and stretched so 1 is this track's straightest
    /// stretch and 0 its sharpest bend. The blur is the fade: the clock
    /// starts opening a couple of seconds before a straight and starts
    /// closing a couple of seconds before the bend, and a short straight
    /// between bends never reaches the top (Ian 2026-12-03: "a long fade in
    /// and a long fade out... smooth across the entire lap").
    static let sprintBlur = 1.5
    /// The blurred map is stretched by a square root, so turns spread out
    /// along the clock: the sharpest bend still bottoms at `cornerClock`, but
    /// a mild bend slows only a little and a medium one about halfway (Ian
    /// 2026-12-03: "that gradient needs to be spread among the turns too";
    /// linear, most turns sat within a few points of the floor).
    static let sprintContrast = 0.5

    static func sprintZones(curvature: [Double], segments: [Double]) -> [Double] {
        let count = curvature.count
        guard count > 2 else { return Array(repeating: 1, count: count) }
        let lap = segments.reduce(0, +)
        let reach = min(sprintBlur, lap / 16)
        var bend = curvature.map(abs)
        for _ in 0 ..< 3 { bend = boxBlur(bend, segments: segments, reach: reach) }
        let lo = bend.min() ?? 0
        let hi = bend.max() ?? 0
        let span = hi - lo
        guard span > 1e-5 else { return Array(repeating: 1, count: count) }
        return bend.map { pow(1 - min(1, max(0, ($0 - lo) / span)), sprintContrast) }
    }

    /// Length-weighted mean of `values` within `reach` either side along a
    /// closed lap.
    static func boxBlur(_ values: [Double], segments: [Double], reach: Double) -> [Double] {
        let count = values.count
        guard count > 2, reach > 0 else { return values }
        // Three laps end to end, so every window is a plain slice.
        var at = [Double](repeating: 0, count: 3 * count + 1)
        var mass = [Double](repeating: 0, count: 3 * count + 1)
        var weight = [Double](repeating: 0, count: 3 * count + 1)
        for k in 0 ..< 3 * count {
            let i = k % count
            let w = max(segments[i], 1e-9)
            at[k + 1] = at[k] + w
            mass[k + 1] = mass[k] + values[i] * w
            weight[k + 1] = weight[k] + w
        }
        func firstAt(_ position: Double) -> Int {
            var low = 0, high = 3 * count
            while low < high {
                let mid = (low + high) / 2
                if at[mid] < position { low = mid + 1 } else { high = mid }
            }
            return low
        }
        var out = values
        for i in 0 ..< count {
            let k = i + count
            let centre = at[k]
            let from = min(k, firstAt(centre - reach))
            let to = max(k + 1, firstAt(centre + reach))
            out[i] = (mass[to] - mass[from]) / max(weight[to] - weight[from], 1e-12)
        }
        return out
    }

    static func smoothstep(_ edge0: Double, _ edge1: Double, _ x: Double) -> Double {
        guard edge1 > edge0 else { return x >= edge1 ? 1 : 0 }
        let t = min(1, max(0, (x - edge0) / (edge1 - edge0)))
        return t * t * (3 - 2 * t)
    }
}
