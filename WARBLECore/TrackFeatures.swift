import Foundation
import simd

extension TrackGeometry {
    /// One slope pad laid on the samples: how much of it each sample is under.
    public struct PadField: Equatable, Sendable {
        public var weights: [Double]
        public var centre: Int
        public var across: Double
        public var half: Double
        public var radians: Double
        public var depth: Double
        /// Set when the pad pulls one fixed way, in world axes.
        public var world: SIMD2<Double>?
        /// A time warp bunker's strength, 0...1; zero on a slope pad.
        public var warp: Double = 0
        /// Which laps a time warp is live on (`SlopePad.turn`). Nil: all.
        public var turn: Int?

        /// Whether it is live for a ship that has finished `lap` laps.
        public func isLive(lap: Int) -> Bool { turn.map { lap % 2 == $0 } ?? true }
    }

    /// One inside berm laid on the samples: how strong it is at each, and
    /// where it runs across the road.
    public struct InsideLane: Equatable, Sendable {
        public var strength: [Double]
        public var offset: [Double]
        /// How thick the berm's rut is at each sample, a share of the stock
        /// `0.35` of the half width. Empty: stock everywhere.
        public var thickness: [Double] = []

        /// Thickness share at a sample, 1 where it is stock.
        public func thickness(at index: Int) -> Double {
            thickness.indices.contains(index) ? thickness[index] : 1
        }
    }

    public struct RhythmPocket: Equatable, Sendable {
        public var rhythm: Int
        public var pocket: Int
        public var side: RailSide
        public var sampleIndex: Int
    }

    /// A pocket's throw: riding `side`, leaving it launches the ship off
    /// the lip at `pitch` (radians off the road, away from `side`), turned
    /// `strength` of the way there. `landing` is the next pocket's pin, the
    /// bottom of that valley. The ship is set down halfway down the face.
    public struct Toss: Equatable, Sendable {
        public var side: RailSide
        public var landing: Int
        public var landingSide: RailSide
        public var strength: Double
        public var pitch: Double
        /// A ride-line cutout's throw. Its exit closes gently, so the
        /// engine measures leaving the rail on one continuous reading.
        public var ride = false
    }

    /// A solid block: every point within `radius` of its spine, a line
    /// down the road at the block's place across it.
    public struct Block: Equatable, Sendable {
        public var spine: [SIMD2<Double>]
        public var radius: Double
        /// The sample under its middle, and how far along the lap it
        /// reaches each way from there.
        public var sampleIndex: Int
        public var reach: Double
        /// Where its middle sits across the road, like `Placement.offset`.
        public var offset: Double
        public var raised: Bool
        /// Which level it stands on (`TrackGeometry.tier`).
        public var tier: Int = 0
        /// Which of the blueprint's islands it is.
        public var island: Int

        /// The nearest point on the spine to `position`.
        public func closest(to position: SIMD2<Double>) -> SIMD2<Double> {
            guard var best = spine.first else { return position }
            var bestDistance = simd_length_squared(position - best)
            for index in spine.indices.dropLast() {
                let start = spine[index]
                let edge = spine[index + 1] - start
                let lengthSquared = simd_length_squared(edge)
                let t = lengthSquared > 1e-12 ? min(1, max(0, simd_dot(position - start, edge) / lengthSquared)) : 0
                let point = start + edge * t
                let distance = simd_length_squared(position - point)
                if distance < bestDistance {
                    best = point
                    bestDistance = distance
                }
            }
            return best
        }
    }

    // MARK: Feature Queries

    /// Where pad `pad` reaches across the road at sample `index`: its right
    /// and left edges, or nil where the patch is not.
    public func padEdges(_ pad: Int, at index: Int) -> (right: SIMD2<Double>, left: SIMD2<Double>)? {
        guard pads.indices.contains(pad), samples.indices.contains(index), pads[pad].weights[index] > 0.5 else { return nil }
        let field = pads[pad]
        func at(_ across: Double) -> SIMD2<Double> {
            samples[index].point + samples[index].normal * offset(across: max(-1, min(1, across)), at: index)
        }
        return (at(field.across - field.half), at(field.across + field.half))
    }

    /// The direction pad `pad` pulls at sample `index`, unit length, in world axes.
    public func padDirection(_ pad: Int, at index: Int) -> SIMD2<Double> {
        guard pads.indices.contains(pad), samples.indices.contains(index) else { return .zero }
        if let world = pads[pad].world { return world }
        let r = pads[pad].radians
        return samples[index].tangent * cos(r) + samples[index].normal * sin(r)
    }

    /// A pad's patch on the map: the corners of its outline, in order.
    public func padOutline(_ pad: Int) -> [SIMD2<Double>] {
        guard pads.indices.contains(pad) else { return [] }
        let field = pads[pad]
        let count = samples.count
        guard let gap = (0 ..< count).first(where: { field.weights[$0] <= 0.5 }) else { return [] }
        let run = (1 ... count).map { (gap + $0) % count }.filter { field.weights[$0] > 0.5 }
        func edge(_ across: Double) -> [SIMD2<Double>] {
            run.map { samples[$0].point + samples[$0].normal * offset(across: max(-1, min(1, across)), at: $0) }
        }
        return edge(field.across - field.half) + edge(field.across + field.half).reversed()
    }

    /// The pull of every slope pad under a ship at `offset` from the
    /// centreline of sample `index`, a share of `slopePull`, in world axes.
    public func padPull(at index: Int, offset: Double) -> SIMD2<Double> {
        var pull = SIMD2<Double>(0, 0)
        guard !pads.isEmpty, samples.indices.contains(index) else { return pull }
        let across = self.across(offset: offset, at: index)
        let sample = samples[index]
        for pad in pads where pad.warp == 0 {
            let along = pad.weights[index]
            guard along > 0 else { continue }
            let side = 1 - Self.smoothstep(max(0, pad.half - 0.2), pad.half, abs(across - pad.across))
            guard side > 0 else { continue }
            let felt = along * side * min(TrackBlueprint.slopeMaxDepth, pad.depth)
            pull += (pad.world ?? sample.normal * sin(pad.radians) + sample.tangent * cos(pad.radians)) * felt
        }
        return pull
    }

    /// How hard the time warp bunkers under a ship at `offset` from the
    /// centreline of sample `index` hold it, 0...1: the strongest pocket
    /// it is in, easing off over the pocket's soft edge. `lap` is how many
    /// laps that ship has finished: some pockets take turns.
    public func warp(at index: Int, offset: Double, lap: Int) -> Double {
        guard !pads.isEmpty, samples.indices.contains(index) else { return 0 }
        var felt = 0.0
        var across: Double?
        for pad in pads where pad.warp > 0 && pad.isLive(lap: lap) {
            let along = pad.weights[index]
            guard along > 0 else { continue }
            let here = across ?? self.across(offset: offset, at: index)
            across = here
            let side = 1 - Self.smoothstep(max(0, pad.half - 0.2), pad.half, abs(here - pad.across))
            felt = max(felt, along * side * min(1, pad.warp))
        }
        return felt
    }

    /// Whether pad `pad` is a time warp bunker.
    public func isWarp(_ pad: Int) -> Bool {
        pads.indices.contains(pad) && pads[pad].warp > 0
    }

    /// How fully an outside berm has formed at a sample, 0...1: below 1
    /// only toward the ends of a berm given a flare.
    public func bermForm(_ side: RailSide, at index: Int) -> Double {
        let values = side == .left ? bermFormLeft : bermFormRight
        return values.indices.contains(index) ? values[index] : 1
    }

    public func berm(_ side: RailSide, at index: Int) -> Double {
        let values = side == .left ? bermLeft : bermRight
        return values.indices.contains(index) ? values[index] : 0
    }

    public func bermHoldScale(_ side: RailSide, at index: Int) -> Double {
        let values = side == .left ? bermHoldLeft : bermHoldRight
        guard values.indices.contains(index), berm(side, at: index) > 0, values[index] >= 0 else { return 1 }
        return values[index]
    }

    /// A painted berm's bowl steepness share at a sample (1 = stock).
    public func bermSlopeScale(_ side: RailSide, at index: Int) -> Double {
        let values = side == .left ? bermSlopeLeft : bermSlopeRight
        guard values.indices.contains(index), berm(side, at: index) > 0, values[index] >= 0 else { return 1 }
        return values[index]
    }

    /// A painted berm's flat top deck share (the Hold slider, 0...1.5) at
    /// a sample; 0 where there is no deck.
    public func bermDeck(_ side: RailSide, at index: Int) -> Double {
        let values = side == .left ? bermDeckLeft : bermDeckRight
        guard values.indices.contains(index), berm(side, at: index) > 0 else { return 0 }
        return max(0, values[index])
    }

    /// A painted berm's bowl width share at a sample, nil for the tuning's.
    public func bermBowlWidth(_ side: RailSide, at index: Int) -> Double? {
        let values = side == .left ? bermBowlLeft : bermBowlRight
        guard values.indices.contains(index), berm(side, at: index) > 0, values[index] > 0 else { return nil }
        return values[index]
    }

    public func bermSquish(_ side: RailSide, at index: Int) -> Double {
        let values = side == .left ? bermSquishLeft : bermSquishRight
        guard values.indices.contains(index), berm(side, at: index) > 0 else { return 0 }
        return values[index]
    }

    /// Inside a painted berm, merges and all -- where a berm is drawn. Its
    /// hold eases on past the painted ends, and drawing that too ran the
    /// line over whatever came next, the finish line included.
    public func isBermed(_ side: RailSide, at index: Int) -> Bool {
        berm(side, at: index) >= 0.99
    }

    public func slope(at index: Int) -> Double {
        slope.indices.contains(index) ? slope[index] : 0
    }

    public func slopeAlong(at index: Int) -> Double {
        slopeAlong.indices.contains(index) ? slopeAlong[index] : 0
    }

    /// A slope's pull here as a direction on the map, as long as its share
    /// of `slopePull`. Zero off every slope.
    public func slopeVector(at index: Int) -> SIMD2<Double> {
        guard samples.indices.contains(index) else { return .zero }
        return samples[index].normal * slope(at: index) + samples[index].tangent * slopeAlong(at: index)
    }

    public func centerBerm(at index: Int) -> Double {
        centerBerm.indices.contains(index) ? centerBerm[index] : 0
    }

    public func centerOffset(at index: Int) -> Double {
        centerOffset.indices.contains(index) ? centerOffset[index] : 0
    }

    /// Where the cyan inside berm is drawn at a sample.
    public func insideBermPoint(at index: Int) -> SIMD2<Double> {
        samples[index].point + samples[index].normal * centerOffset(at: index)
    }

    /// Whether the drawn cyan rut of `lane` runs from `index` on to `next`: the
    /// sample is on the rut (strength above 0.05) and so is the one it reaches.
    /// Past a rut's end the lane's offset stays at its default 0, so a segment
    /// drawn on to a sample with no strength can shoot straight across to the
    /// centreline. A fading tail (strength above 0 but at or under 0.05) keeps
    /// its offset and is still drawn to, as before.
    public func drawsInsideBermSegment(lane: Int, from index: Int, to next: Int) -> Bool {
        let strength = insideLanes[lane].strength
        guard strength.indices.contains(index), strength.indices.contains(next) else { return false }
        return strength[index] > 0.05 && strength[next] > 0
    }

    /// Where one lane's inside berm is drawn at a sample.
    public func insideBermPoint(lane: Int, at index: Int) -> SIMD2<Double> {
        samples[index].point + samples[index].normal * insideLanes[lane].offset[index]
    }

    /// Which way the inside berm runs at a sample: down the road, leaning
    /// with the line where it crosses it.
    public func insideBermDirection(at index: Int) -> SIMD2<Double> {
        let next = (index + 1) % samples.count
        return insideDirection(index, lean: centerOffset(at: next) - centerOffset(at: index))
    }

    /// A cut never runs into an island: it holds a ship by the nose, so it
    /// would carry one straight into the block and pin it there (Bristler).
    /// It closes far enough short for a ship to steer round.
    mutating func closeCutsAtIslands() {
        for block in blocks {
            let clear = block.radius + 1.5 * Self.racingRadius
            for lane in insideLanes.indices {
                let blocked = samples.indices.filter { i in
                    let at = samples[i].point + samples[i].normal * insideLanes[lane].offset[i]
                    return sameLevel(i, block.sampleIndex) && simd_distance(block.closest(to: at), at) < clear
                }
                guard !blocked.isEmpty else { continue }
                for i in samples.indices where insideLanes[lane].strength[i] > 0 {
                    let gap = blocked.map { other -> Double in
                        let apart = abs(samples[i].arcLength - samples[other].arcLength)
                        return min(apart, totalLength - apart)
                    }.min()!
                    insideLanes[lane].strength[i] *= Self.smoothstep(0.35, 0.9, gap)
                }
            }
        }
    }

    /// Which way one lane's inside berm runs at a sample.
    public func insideBermDirection(lane: Int, at index: Int) -> SIMD2<Double> {
        let next = (index + 1) % samples.count
        let offset = insideLanes[lane].offset
        return insideDirection(index, lean: offset[next] - offset[index])
    }

    private func insideDirection(_ index: Int, lean: Double) -> SIMD2<Double> {
        let direction = samples[index].tangent + samples[index].normal * (lean / max(segmentLength[index], 1e-9))
        let length = simd_length(direction)
        return length > 1e-9 ? direction / length : samples[index].tangent
    }

    /// The inside berm nearest a place across the road at a sample, of
    /// those holding there: which lane, how strong, and where it runs.
    public func insideLane(near offset: Double, at index: Int) -> (lane: Int, strength: Double, offset: Double)? {
        var best: (lane: Int, strength: Double, offset: Double)?
        for (number, lane) in insideLanes.enumerated() where lane.strength.indices.contains(index) && lane.strength[index] > 0.05 {
            let at = lane.offset[index]
            if best.map({ abs(at - offset) < abs($0.offset - offset) }) ?? true {
                best = (number, lane.strength[index], at)
            }
        }
        return best
    }

    public enum JumpZone: Equatable, Sendable {
        case clear, approach, landing(Double, turn: Double), pad

        /// Keep the landing gentle even when the brush is angled forward.
        var drive: Double {
            if case .landing(_, let turn) = self { return turn }
            return self == .pad ? 1 : 0
        }

        /// Nil outside the strip. Zero points straight off the wall.
        public var lean: Double? {
            switch self {
            case .clear, .approach: return nil
            case .landing(let blend, let turn): return blend + (1 - blend) * turn
            case .pad: return 1
            }
        }
    }

    public func jumpZone(_ side: RailSide, at index: Int) -> JumpZone {
        jumpZones[side.rawValue][index]
    }

    public func overlapsJump(_ side: RailSide, from: Double, to: Double) -> Bool {
        samples.indices.contains { i in
            let s = samples[i].arcLength
            let inside = from <= to ? (s >= from && s <= to) : (s >= from || s <= to)
            return inside && jumpZone(side, at: i) != .clear
        }
    }

    static func layJumpZones(pockets: [LaidRhythm.Pocket], cutouts: [RideCutout], landing: (Int) -> Double, tosses: [Toss?],
                             samples: [Sample], scale: Double, length: Double) -> [[JumpZone]] {
        var zones = Array(repeating: Array(repeating: JumpZone.clear, count: samples.count), count: 2)
        func reserve(_ side: RailSide, _ i: Int, _ zone: JumpZone) {
            let current = zones[side.rawValue][i]
            if current == .clear || (zone.lean != nil && (current.lean == nil || zone.drive > current.drive)) {
                zones[side.rawValue][i] = zone
            }
        }
        for pocket in pockets {
            let half = pocket.halfWidth * scale
            for i in samples.indices {
                var gap = samples[i].arcLength - pocket.at * scale
                gap -= length * (gap / length).rounded()
                if gap >= -half - 0.3 && gap <= (pocket.exitReach + bermLead) * scale {
                    // Keep the landing cushion on the incoming side of the pin.
                    if gap < -half || gap > pocket.exitReach * scale {
                        reserve(pocket.side, i, .approach)
                    } else if gap > 1e-8 {
                        reserve(pocket.side, i, .pad)
                    } else {
                        reserve(pocket.side, i, .landing(pocket.blend, turn: 0))
                    }
                }
            }
        }
        for (number, cutout) in cutouts.enumerated() {
            let blend = landing(number)
            var i = cutout.start
            // Only the actual toss span below leans forward.
            while true {
                reserve(cutout.side, i, .landing(blend, turn: 0))
                if i == cutout.end { break }
                i = (i + 1) % samples.count
            }
            i = cutout.start
            var remaining = 0.3
            for _ in samples.indices {
                let previous = (i + samples.count - 1) % samples.count
                remaining -= samples[i].arcLength - samples[previous].arcLength + (i == 0 ? length : 0)
                if remaining < 0 { break }
                reserve(cutout.side, previous, .approach)
                i = previous
            }
        }
        for (i, toss) in tosses.enumerated() {
            if let toss { reserve(toss.side, i, .pad) }
        }
        return zones
    }

    public func toss(at index: Int) -> Toss? {
        toss.indices.contains(index) ? toss[index] : nil
    }

    /// Where an inside berm is drawn, as arc-length runs round the lap,
    /// wrapping past the line. Whether painted or drawn down a rail berm.
    /// `above` 0.5 is where it shows; a hair above 0 is its whole swell.
    public func insideBermRuns(above floor: Double = 0.5) -> [(start: Double, end: Double)] {
        let count = samples.count
        guard count > 0 else { return [] }
        // Only copy the centre lane. The strongest lane also includes
        // hand-drawn lines, which would leave a duplicate after deletion.
        let centre = insideLanes[0].strength
        func on(_ index: Int) -> Bool { centre[index] >= floor }
        if !centre.contains(where: { $0 < floor }) { return [(0, totalLength)] }
        guard let first = (0 ..< count).first(where: { on($0) && !on(($0 - 1 + count) % count) }) else { return [] }
        var runs: [(start: Double, end: Double)] = []
        var index = first
        var seen = 0
        while seen < count {
            if on(index) {
                let start = samples[index].arcLength
                while on((index + 1) % count), seen < count {
                    index = (index + 1) % count
                    seen += 1
                }
                runs.append((start, samples[index].arcLength))
            }
            index = (index + 1) % count
            seen += 1
        }
        return runs
    }

    // MARK: Kickers, Handles, and Painted Berms

    /// Arc length a tooth's square face spans.
    public static let toothFace = 0.05

    /// How far a warble presses each rail in, `u` along a piece `span` long.
    /// Both ends ease in over half a wavelength, so a kicker never starts on a step.
    /// `style` shapes bunker teeth; nil is the classic zigzag.
    public static func kick(_ warble: TrackBlueprint.Warble, style: TrackBlueprint.ToothStyle? = nil, at u: Double, along span: Double) -> (left: Double, right: Double) {
        switch warble {
        case .berm:
            // A berm holds, it never presses: its line is the rail's.
            return (0, 0)
        case .alternating, .whoops:
            // Kickers are gone (Ian 2026-12-26: "completely get rid of
            // kickers"). The cases stay so saved tracks still open.
            return (0, 0)
        case let .teeth(side, spacing, depth):
            guard spacing > 0 else { return (0, 0) }
            let shape = toothShape(style ?? .zigzag, at: max(0, u), spacing: spacing)
            // The last tooth fades so the piece never ends on a step.
            let inset = depth * shape * smoothstep(0, spacing, span - u)
            return side == .left ? (inset, 0) : (0, inset)
        }
    }

    /// One bunker's tooth profile at `u` along its piece, as a share of the
    /// warble's depth. Every face takes at least `toothFace` along, steep
    /// enough to hit nose first but never a single-sample cliff a fast
    /// ship could tunnel past.
    static func toothShape(_ style: TrackBlueprint.ToothStyle, at u: Double, spacing: Double) -> Double {
        let phase = (u / spacing).truncatingRemainder(dividingBy: 1)
        let face = min(0.5, toothFace / spacing)
        switch style {
        case .zigzag:
            return phase < face ? phase / face : (1 - phase) / (1 - face)
        case .spikes:
            // A thin, even spike, then flat road to the next.
            let width = min(1, max(2.2 * face, 0.42))
            guard phase < width else { return 0 }
            let t = phase / width
            return 1.3 * (1 - abs(2 * t - 1))
        case .claws:
            // A quick, rounded strike, then a long tail that curls back in.
            let strike = min(0.5, max(face, 0.14))
            if phase < strike { return 1.15 * sin(.pi / 2 * phase / strike) }
            return 1.15 * pow((1 - phase) / (1 - strike), 2.4)
        case .saw:
            // Twice the teeth, shallower; each still keeps a full face.
            let half = spacing / 2
            let sub = (u / half).truncatingRemainder(dividingBy: 1)
            let sawFace = min(0.5, toothFace / half)
            return 0.65 * (sub < sawFace ? sub / sawFace : (1 - sub) / (1 - sawFace))
        case .crystals:
            // Faceted gems, a big one then a small one.
            let rise = min(0.3, max(face, 0.16))
            let facets: [(Double, Double)] = [(0, 0), (rise, 0.72), (rise + 0.14, 1), (0.52, 0.78), (0.76, 0.3), (1, 0)]
            var value = 0.0
            for index in 1 ..< facets.count where phase <= facets[index].0 || index == facets.count - 1 {
                let (x0, y0) = facets[index - 1], (x1, y1) = facets[index]
                let t = x1 > x0 ? min(1, max(0, (phase - x0) / (x1 - x0))) : 1
                value = y0 + (y1 - y0) * t
                break
            }
            let big = Int((u / spacing).rounded(.down)).isMultiple(of: 2)
            return value * (big ? 1.15 : 0.7)
        }
    }

    /// The cyan inside berm's rise along its corner: "Silk" (look sheet 2C,
    /// Ian 2026-12-06) -- the middle 80%, swelling and settling on quintic
    /// ramps each 47% of that, so it has no flat top and no corner anywhere.
    static func centerBermEnvelope(at u: Double, along span: Double) -> Double {
        guard span > 0 else { return 0 }
        let start = span * 0.10
        let end = span * 0.90
        guard u >= start && u <= end else { return 0 }
        let trimmedSpan = end - start
        let localU = u - start
        let ramp = trimmedSpan * 0.47
        return smootherstep(0, ramp, localU) * smootherstep(0, ramp, trimmedSpan - localU)
    }

    /// A painted inside berm's rise: the same Silk swell over the whole
    /// painted span, untrimmed, since painting copies the drawn berm's whole
    /// swell -- so a painted copy is the drawn one, not a plateau.
    static func paintedBermEnvelope(at u: Double, along span: Double, flare: Double = 0) -> Double {
        guard span > 0, u >= 0, u <= span else { return 0 }
        let ramp = span * (flare > 0 ? flare : 0.47)
        return smootherstep(0, ramp, u) * smootherstep(0, ramp, span - u)
    }

    /// One painted inside berm run at `s`, wrapping past the line.
    static func paintedBerm(_ run: BermRun, at s: Double, length: Double) -> Double {
        if run.ring { return 1 }
        let span = run.end - run.start
        var felt = 0.0
        for u in [s - length, s, s + length] where u >= run.start && u <= run.end {
            felt = max(felt, paintedBermEnvelope(at: u - run.start, along: span, flare: run.flare))
        }
        return felt
    }

    /// How fully an outside berm run with a flare has formed at `s`: a
    /// smootherstep up over `flare` of its length from each end. 1 on a
    /// run without one, nil where the run is not.
    static func bermForm(_ run: BermRun, at s: Double, length: Double) -> Double? {
        guard run.flare > 0 else { return nil }
        if run.ring { return 1 }
        let span = run.end - run.start
        let reach = max(1e-6, run.flare * span)
        var form: Double?
        for u in [s - length, s, s + length] where u >= run.start - bermLead && u <= run.end + bermLead {
            let f = smootherstep(0, reach, u - run.start) * smootherstep(0, reach, run.end - u)
            form = max(form ?? 0, f)
        }
        return form
    }

    static func smootherstep(_ edge0: Double, _ edge1: Double, _ x: Double) -> Double {
        guard edge1 > edge0 else { return x >= edge1 ? 1 : 0 }
        let t = min(1, max(0, (x - edge0) / (edge1 - edge0)))
        return t * t * t * (t * (t * 6 - 15) + 10)
    }

    /// How far along the lap a small handle's pull reaches before the rail
    /// is back to the piece's own width; a big pull reaches further. Two
    /// handles closer than this on the same rail blend straight into each other.
    public static let handleReach = 1.2
    /// The steepest a handle leans its rail out of line, width per unit
    /// along. Steeper is a step a ship gets snapped past rather than a
    /// wall it hits, so a steeper pull is eased back to this.
    public static let handleLean = 1.0
    /// Least room a pushed-out rail leaves the rail of another stretch of
    /// the lap, over and above the bend each may take.
    public static let railClearance = 0.08
    /// Road closer than this along the lap is one stretch: a corner's walls
    /// are kept apart by `pinchInsideWalls`, not by `clearRails`.
    static let sameStretch = 1.2

    /// How far one handle's pull reaches: `handleReach`, or the reach the
    /// handle asks for, or further for a pull big enough that its rail
    /// would otherwise lean past `handleLean`.
    static func handleReach(for offset: Double, asked: Double? = nil) -> Double {
        max(asked ?? handleReach, abs(offset) * 1.6 / handleLean)
    }
    /// Two painted berms on the same rail with less than this between them
    /// run as one, so the hold never lets go and grabs again between them.
    public static let bermJoin = 0.6
    /// Arc length the berm's hold eases in over before a painted stretch
    /// starts and out over after it ends. A berm never moves the rail --
    /// its line is the rail's, shaped by the handles -- so this is the only
    /// thing about it with an end to feel.
    public static let bermLead = 0.15
    /// The steepest a lip throws, off the road (60°).
    public static let maxTossPitch = Double.pi / 3

    static let bermDepth = TrackBlueprint.bermDepth

    /// A painted berm in laid units, merged with its neighbours.
    struct BermRun {
        var side: RailSide
        var start: Double
        var end: Double
        var depth: Double
        var hold = 1.0
        var squish = 0.0
        /// Bowl steepness share (1 = stock).
        var slope = 1.0
        /// Bowl face width share of the half width; below zero, the tuning's.
        var bowl = -1.0
        /// Share of the run each end takes to form; zero is stock.
        var flare = 0.0
        /// Top deck share (the Hold slider), 0 = no deck.
        var deck = 0.0
        /// All the way round.
        var ring = false
    }

    static func bermRuns(
        _ stretches: [TrackBlueprint.BermStretch],
        arc: (TrackBlueprint.Spot) -> Double?,
        length: Double
    ) -> [BermRun] {
        guard length > 0 else { return [] }
        var runs: [BermRun] = []
        for side in RailSide.allCases {
            var spans: [BermRun] = stretches.filter { $0.side == side && $0.depth > 0 }.compactMap { stretch in
                guard var start = arc(stretch.from), var end = arc(stretch.to), abs(end - start) > 1e-6 else { return nil }
                if start >= length { start -= length }
                if end >= length { end -= length }
                if end <= start { end += length }
                return BermRun(side: side, start: start, end: end, depth: stretch.depth, hold: stretch.feltPull, squish: stretch.feltSquish, slope: max(0, stretch.feltSlope), bowl: stretch.bowl ?? -1, flare: max(0, min(0.5, stretch.flare ?? 0)), deck: stretch.feltDeck)
            }
            spans.sort { $0.start < $1.start }
            var merged: [BermRun] = []
            for span in spans {
                if var last = merged.last, span.start <= last.end + bermJoin {
                    last.end = max(last.end, span.end)
                    last.depth = max(last.depth, span.depth)
                    last.hold = max(last.hold, span.hold)
                    last.squish = max(last.squish, span.squish)
                    last.slope = max(last.slope, span.slope)
                    last.bowl = max(last.bowl, span.bowl)
                    last.flare = max(last.flare, span.flare)
                    last.deck = max(last.deck, span.deck)
                    merged[merged.count - 1] = last
                } else {
                    merged.append(span)
                }
            }
            // Across the line, the last run may reach round into the first.
            if merged.count > 1, let first = merged.first, let last = merged.last, last.end + bermJoin >= first.start + length {
                merged[merged.count - 1].end = max(last.end, first.end + length)
                merged[merged.count - 1].depth = max(last.depth, first.depth)
                merged[merged.count - 1].hold = max(last.hold, first.hold)
                merged[merged.count - 1].squish = max(last.squish, first.squish)
                merged[merged.count - 1].slope = max(last.slope, first.slope)
                merged[merged.count - 1].bowl = max(last.bowl, first.bowl)
                merged[merged.count - 1].flare = max(last.flare, first.flare)
                merged[merged.count - 1].deck = max(last.deck, first.deck)
                merged.removeFirst()
            }
            for index in merged.indices where merged[index].end - merged[index].start >= length - bermJoin {
                merged[index].ring = true
            }
            runs += merged
        }
        return runs
    }

    /// One berm run at `s`: how hard it holds a ship (`strength`, easing in
    /// just past both ends), and the cyan center berm on the inside line.
    static func bermRun(_ run: BermRun, at s: Double, length: Double) -> (strength: Double, center: Double) {
        if run.ring {
            let u = (s - run.start).truncatingRemainder(dividingBy: length)
            return (1, centerBermEnvelope(at: u < 0 ? u + length : u, along: length))
        }
        let span = run.end - run.start
        let lead = min(bermLead, span / 10)
        var felt = (strength: 0.0, center: 0.0)
        for u in [s - length, s, s + length] where u >= run.start - lead && u <= run.end + lead {
            let strength = smoothstep(run.start - lead, run.start, u) * (1 - smoothstep(run.end, run.end + lead, u))
            let center = u >= run.start && u <= run.end ? centerBermEnvelope(at: u - run.start, along: span) : 0
            felt.strength = max(felt.strength, strength)
            felt.center = max(felt.center, center)
        }
        return felt
    }

    /// How far a rail's handles move it at `s`: the handle behind and the
    /// handle ahead, each easing out over its own reach or the gap between
    /// them, whichever is shorter -- so close handles blend into one line
    /// and far ones each leave a bump. `marks` is sorted, in laid units.
    /// `reach` is how far a mark eases back before it (the way a ship
    /// comes in), `exit` how far after it (the way a ship leaves); the two
    /// differ only on a jump given its own takeoff or landing steepness.
    typealias Mark = (at: Double, offset: Double, reach: Double, exit: Double)

    static func railShape(_ marks: [Mark], at s: Double, length: Double) -> Double {
        guard let first = marks.first, let last = marks.last else { return 0 }
        let ahead = marks.first { $0.at >= s } ?? (first.at + length, first.offset, first.reach, first.exit)
        let behind = marks.last { $0.at < s } ?? (last.at - length, last.offset, last.reach, last.exit)
        let gap = ahead.at - behind.at
        guard gap > 1e-9 else { return ahead.offset }
        return behind.offset * (1 - smoothstep(0, min(gap, behind.exit), s - behind.at))
            + ahead.offset * (1 - smoothstep(0, min(gap, ahead.reach), ahead.at - s))
    }

    /// A rail's pull eased so the rail leans no steeper than `handleLean`,
    /// only ever giving pull back: a push comes in, a pull lets out. Two
    /// handles set close together with far-apart pulls meet part way.
    static func leaningAtMost(_ pull: [Double], segments: [Double]) -> [Double] {
        guard pull.contains(where: { $0 != 0 }) else { return pull }
        var out = pull.map { max(0, $0) }
        ease(&out, segments: segments, slope: handleLean)
        // A pull eases out from where the push ends, not from zero, so the
        // rail leans no steeper where one turns into the other.
        var inward = zip(pull, out).map { $1 > 0 ? -$1 : max(0, -$0) }
        ease(&inward, segments: segments, slope: handleLean)
        return zip(out, inward).map { $0 - max(0, $1) }
    }

    // MARK: Rhythms and Inside Lines

    /// A rhythm's pockets in the order flown, as indices into `pockets`,
    /// with each one's arc length, unwrapped so they only climb.
    public func lapOrder(of rhythm: TrackBlueprint.Rhythm) -> [(pocket: Int, at: Double)] {
        var placed: [(pocket: Int, at: Double)] = rhythm.pockets.enumerated().compactMap { index, spot in
            arcLength(of: spot).map { (index, $0) }
        }
        guard placed.count >= 2 else { return placed }
        placed.sort { $0.at < $1.at }
        var widest = (gap: placed[0].at + totalLength - placed[placed.count - 1].at, next: 0)
        for index in 1 ..< placed.count where placed[index].at - placed[index - 1].at > widest.gap {
            widest = (placed[index].at - placed[index - 1].at, index)
        }
        return Array(placed[widest.next...]) + placed[..<widest.next].map { ($0.pocket, $0.at + totalLength) }
    }

    /// A copy of the rhythm with every pocket shifted forward along the lap
    /// by its span (last minus first in lap order), so the duplicate lands
    /// just down the road with the same spacing and feel.
    public func duplicating(_ rhythm: TrackBlueprint.Rhythm) -> TrackBlueprint.Rhythm {
        let order = lapOrder(of: rhythm)
        guard order.count >= 2,
              let first = order.first,
              let last = order.last else { return rhythm }
        let shift = max(0.5, last.at - first.at)
        var copy = rhythm
        copy.pockets = rhythm.pockets.compactMap { pin in
            arcLength(of: pin).map { spot(atArcLength: $0 + shift) }
        }
        guard copy.pockets.count >= 2 else { return rhythm }
        return copy
    }

    /// The same rhythm with `count` pockets: new ones go after the last,
    /// spaced as the rest are; dropped ones come off the end.
    public func resizing(_ rhythm: TrackBlueprint.Rhythm, to count: Int) -> TrackBlueprint.Rhythm {
        let count = min(4, max(2, count))
        var copy = rhythm
        var order = lapOrder(of: rhythm)
        guard order.count >= 2 else { return copy }
        while order.count > count {
            copy.removePocket(at: order.removeLast().pocket)
            order = lapOrder(of: copy)
        }
        let spacing = (order[order.count - 1].at - order[0].at) / Double(order.count - 1)
        var last = order[order.count - 1].at
        while copy.pockets.count < count {
            last += max(0.2, spacing)
            copy.pockets.append(spot(atArcLength: last))
        }
        return copy
    }

    /// A rhythm as laid: pocket handles and berms, and any chicane pulls,
    /// in laid units. Each rhythm's pockets go in lap order, starting after
    /// the widest gap between them, so one that straddles the line still
    /// reads front to back and its sides alternate the way it is flown.
    struct LaidRhythm {
        struct Pocket {
            var rhythm: Int
            var pocket: Int
            var side: RailSide
            var at: Double
            var halfWidth: Double
            var exitReach: Double
            var blend: Double
        }
        var handles: [TrackBlueprint.RailHandle] = []
        /// Each handle's landing (in) and takeoff (out) reach scales, one
        /// per handle: 1 is the stock symmetric pocket.
        var walls: [(landing: Double, takeoff: Double)] = []
        var chicanes: [(side: RailSide, at: Double, offset: Double, reach: Double)] = []
        var pockets: [Pocket] = []
    }

    static func layRhythms(_ rhythms: [TrackBlueprint.Rhythm], arc: (TrackBlueprint.Spot) -> Double?, length: Double, width: (Double) -> Double) -> LaidRhythm {
        var laid = LaidRhythm()
        guard length > 0 else { return laid }
        for (number, rhythm) in rhythms.enumerated() {
            var placed: [(pocket: Int, at: Double)] = rhythm.pockets.enumerated().compactMap { index, spot in
                arc(spot).map { (index, $0) }
            }
            guard placed.count >= 2 else { continue }
            placed.sort { $0.at < $1.at }
            // Start after the widest gap, round the line if need be.
            var widest = (gap: placed[0].at + length - placed[placed.count - 1].at, next: 0)
            for index in 1 ..< placed.count where placed[index].at - placed[index - 1].at > widest.gap {
                widest = (placed[index].at - placed[index - 1].at, index)
            }
            let ordered = placed[widest.next...] + placed[..<widest.next].map { ($0.pocket, $0.at + length) }
            let working = rhythm
            for (order, pocket) in ordered.enumerated() {
                let side = working.side(ofPocket: order)
                let other: RailSide = side == .left ? .right : .left
                let spot = working.pockets[pocket.pocket]
                let shape = working.pocketShape(atLapOrder: order)
                let depth = shape.depth
                let half = max(0.05, shape.width / 2)
                var reach = half
                // Smooth blending into the neighbouring pocket is for rhythms
                // the builder aims. Every other rhythm (all built-in tracks)
                // keeps the handle reach it has always had, so online tracks
                // fly as they did on build 128.
                if working.throwAims?.isEmpty == false {
                    if order > 0 {
                        let gap = pocket.at - ordered[order - 1].at
                        reach = max(reach, gap * 0.48)
                    }
                    if order + 1 < ordered.count {
                        let gap = ordered[order + 1].at - pocket.at
                        reach = max(reach, gap * 0.48)
                    }
                    reach = min(reach, max(0.5, half * 4))
                }
                laid.handles.append(TrackBlueprint.RailHandle(side: side, at: spot, offset: depth, reach: reach))
                // A steeper wall is a shorter one.
                laid.walls.append((landing: 1 / working.landingSteepness, takeoff: 1 / working.takeoffSteepness))
                laid.pockets.append(.init(rhythm: number, pocket: pocket.pocket, side: side, at: pocket.at, halfWidth: half,
                                            exitReach: handleReach(for: depth, asked: reach) / working.takeoffSteepness,
                                            blend: working.landingBlend(for: pocket.pocket)))
                if working.chicane > 0 {
                    // A share of the way from the rail's own line to `chicaneFloor`.
                    let at = pocket.at.truncatingRemainder(dividingBy: length)
                    let pull = min(1, working.chicane) * max(0, width(at) - chicaneFloor)
                    laid.chicanes.append((other, at, -pull, handleReach(for: pull, asked: reach)))
                }
            }
        }
        return laid
    }

    /// A drawn line in laid units: points in the order flown, each a
    /// place along the lap and across the road. Points that double back
    /// against the stroke are dropped, so the line runs one way.
    struct LaidLine {
        var points: [(at: Double, across: Double)]
    }

    static func layLine(_ line: TrackBlueprint.InsideLine, arc: (TrackBlueprint.Spot) -> Double?, length: Double, limit: Double = 1, smoothing: Double = lineSmoothing, curve: Bool = false, handles: [TrackBlueprint.RideLine.Handle]? = nil) -> LaidLine? {
        var points: [(at: Double, across: Double)] = line.points.compactMap { point in
            arc(point.at).map { ($0, max(-limit, min(limit, point.across))) }
        }
        guard points.count >= 2, length > 0 else { return nil }
        // Unwrap round the lap, each step the short way.
        for index in 1 ..< points.count {
            var step = (points[index].at - points[index - 1].at).truncatingRemainder(dividingBy: length)
            if step > length / 2 { step -= length }
            if step < -length / 2 { step += length }
            points[index].at = points[index - 1].at + step
        }
        // Handles only count while they line up one for one with the anchors.
        var arms = handles.flatMap { $0.count == points.count ? $0 : nil }
        // Drawn against the run, it reads the other way round.
        if points[points.count - 1].at < points[0].at {
            points.reverse()
            arms = nil   // anchors are stored forward; a reversed set's arms mean nothing
        }
        var kept = [points[0]]
        var keptArms = arms.map { [$0[0]] }
        for (index, point) in points.enumerated().dropFirst() where point.at > kept[kept.count - 1].at + 1e-6 {
            kept.append(point)
            keptArms?.append(arms![index])
        }
        guard kept.count >= 2, kept[kept.count - 1].at - kept[0].at > 0.05 else { return nil }
        return LaidLine(points: curve ? curved(kept, handles: keptArms).map { ($0.at, max(-limit, min(limit, $0.across))) } : smoothed(kept, over: smoothing))
    }

    /// A freehand stroke as a few anchors: Douglas-Peucker on (along,
    /// across), most important first. Each round keeps the one point whose
    /// loss would move the line most, until nothing strays more than
    /// `tolerance` of a half width or `limit` anchors are kept. The ends
    /// always stay; a peak goes in before a wobble on a flank.
    public static func anchors(of stroke: [(at: Double, across: Double)], tolerance: Double = 0.1, limit: Int = .max) -> [Int] {
        guard stroke.count > 2 else { return Array(stroke.indices) }
        func worst(_ lo: Int, _ hi: Int) -> (error: Double, at: Int) {
            let a = stroke[lo], b = stroke[hi]
            var worst = (error: 0.0, at: lo)
            for i in lo + 1 ..< hi {
                let t = (stroke[i].at - a.at) / max(b.at - a.at, 1e-9)
                let error = abs(stroke[i].across - (a.across + (b.across - a.across) * t))
                if error > worst.error { worst = (error, i) }
            }
            return worst
        }
        var keep = [0, stroke.count - 1]
        var spans = [(lo: 0, hi: stroke.count - 1, split: worst(0, stroke.count - 1))]
        while keep.count < max(2, limit),
              let pick = spans.indices.max(by: { spans[$0].split.error < spans[$1].split.error }),
              spans[pick].split.error > tolerance {
            let span = spans.remove(at: pick)
            let at = span.split.at
            keep.append(at)
            for (lo, hi) in [(span.lo, at), (at, span.hi)] where hi > lo + 1 {
                spans.append((lo, hi, worst(lo, hi)))
            }
        }
        return keep.sorted()
    }

    /// Anchors joined by a smooth curve that passes through every one:
    /// cubic Hermite in `at`, each anchor's slope the Catmull-Rom chord of
    /// its neighbours (one-sided at the ends), resampled at `lineStep`.
    /// The automatic handle at every anchor: the Catmull-Rom slope (chord
    /// of its neighbours, one-sided at the ends), each arm a third of the
    /// gap on its side, which lays the same curve as a cubic Hermite.
    public static func autoHandles(_ points: [(at: Double, across: Double)]) -> [TrackBlueprint.RideLine.Handle] {
        let n = points.count
        return (0 ..< n).map { i in
            let a = points[max(0, i - 1)], b = points[min(n - 1, i + 1)]
            let slope = (b.across - a.across) / max(b.at - a.at, 1e-9)
            let ahead = i < n - 1 ? (points[i + 1].at - points[i].at) / 3 : (i > 0 ? (points[i].at - points[i - 1].at) / 3 : 0.1)
            let behind = i > 0 ? (points[i].at - points[i - 1].at) / 3 : ahead
            return .init(along: ahead, across: slope * ahead, back: behind)
        }
    }

    /// Longest an arm may reach along the lap, as a share of the gap to the
    /// next anchor on its side. Under 0.9 each, a segment's controls keep
    /// the curve moving forward along the lap however the two arms meet.
    public static let armReach = 0.9

    /// A smooth curve through every anchor, resampled every `lineStep`:
    /// one cubic Bezier per gap, its controls the anchors' arms (the
    /// automatic ones where `handles` is nil); a broken handle's back arm
    /// goes its own way. An arm longer than
    /// `armReach` of its gap is shortened, keeping its direction.
    public static func curved(_ points: [(at: Double, across: Double)], handles: [TrackBlueprint.RideLine.Handle]? = nil) -> [(at: Double, across: Double)] {
        guard let first = points.first, let last = points.last, points.count >= 2 else { return points }
        let arms = handles ?? autoHandles(points)
        // Out arm of anchor i and in arm of anchor i+1, as control offsets.
        func arm(_ along: Double, _ across: Double, gap: Double) -> (Double, Double) {
            let along = max(along, 1e-6)
            let scale = min(1, armReach * gap / along)
            return (along * scale, across * scale)
        }
        var curve: [(at: Double, across: Double)] = [first]
        for i in 0 ..< points.count - 1 {
            let a = points[i], b = points[i + 1]
            let gap = max(b.at - a.at, 1e-9)
            let out = arm(arms[i].along, arms[i].across, gap: gap)
            let back = arm(arms[i + 1].back, arms[i + 1].backRise, gap: gap)
            let c1 = (at: a.at + out.0, across: a.across + out.1)
            let c2 = (at: b.at - back.0, across: b.across + back.1)
            let count = max(8, Int((gap / curveStep * 3).rounded(.up)))
            for step in 1 ... count {
                let t = Double(step) / Double(count), u = 1 - t
                let w0 = u * u * u, w1 = 3 * u * u * t, w2 = 3 * u * t * t, w3 = t * t * t
                curve.append((w0 * a.at + w1 * c1.at + w2 * c2.at + w3 * b.at,
                              w0 * a.across + w1 * c1.across + w2 * c2.across + w3 * b.across))
            }
        }
        let steps = max(2, Int(((last.at - first.at) / curveStep).rounded(.up)))
        var next = 1
        return (0 ... steps).map { step in
            let at = first.at + (last.at - first.at) * Double(step) / Double(steps)
            while next < curve.count - 1, curve[next].at < at { next += 1 }
            let a = curve[next - 1], b = curve[next]
            let t = max(0, min(1, (at - a.at) / max(b.at - a.at, 1e-12)))
            return (at, a.across + (b.across - a.across) * t)
        }
    }

    /// Spacing a drawn line is resampled at before it is smoothed.
    static let lineStep = 0.04
    /// Spacing an anchored (Bezier) line is resampled at: finer than the
    /// track's own samples (about 0.016), so the curve the lap reads back
    /// never shows the straight chords between resampled points (Ian,
    /// 2026-12-20: "I still want the Bezier curves to be smoother"). Was
    /// `lineStep` (0.04).
    static let curveStep = 0.008
    /// How far either way each smoothing pass averages a drawn line.
    static let lineSmoothing = 0.3

    /// A drawn line however shakily drawn, as a smooth one: resampled evenly
    /// along the lap, then averaged three times over `lineSmoothing` either
    /// way, the window shrinking to nothing at the ends so they stay where
    /// they were drawn.
    static func smoothed(_ points: [(at: Double, across: Double)], over window: Double = lineSmoothing) -> [(at: Double, across: Double)] {
        guard let first = points.first, let last = points.last else { return points }
        let steps = max(2, Int(((last.at - first.at) / lineStep).rounded(.up)))
        var next = 1
        var across = (0 ... steps).map { step -> Double in
            let at = first.at + (last.at - first.at) * Double(step) / Double(steps)
            while next < points.count - 1, points[next].at < at { next += 1 }
            let a = points[next - 1], b = points[next]
            let t = max(0, min(1, (at - a.at) / max(b.at - a.at, 1e-9)))
            return a.across + (b.across - a.across) * t
        }
        let reach = max(1, Int((window / ((last.at - first.at) / Double(steps))).rounded()))
        for _ in 0 ..< 3 {
            var sums = [0.0]
            for value in across { sums.append(sums[sums.count - 1] + value) }
            across = across.indices.map { index in
                let r = min(reach, index, across.count - 1 - index)
                return (sums[index + r + 1] - sums[index - r]) / Double(2 * r + 1)
            }
        }
        return across.enumerated().map { step, value in
            (first.at + (last.at - first.at) * Double(step) / Double(steps), value)
        }
    }

    /// A drawn line at `s`: how hard it holds (easing in and out over
    /// `bermLead` past its ends, like a berm) and where it runs across.
    static func lineHold(_ line: LaidLine, at s: Double, length: Double) -> (strength: Double, across: Double)? {
        guard let first = line.points.first, let last = line.points.last else { return nil }
        let lead = min(bermLead, (last.at - first.at) / 10)
        for u in [s - length, s, s + length] where u >= first.at - lead && u <= last.at + lead {
            let strength = smoothstep(first.at - lead, first.at, u) * (1 - smoothstep(last.at, last.at + lead, u))
            guard strength > 0 else { continue }
            if u <= first.at { return (strength, first.across) }
            if u >= last.at { return (strength, last.across) }
            // First point at or past u (a curved line has thousands).
            var lo = 1, hi = line.points.count - 1
            while lo < hi {
                let mid = (lo + hi) / 2
                if line.points[mid].at >= u { hi = mid } else { lo = mid + 1 }
            }
            let a = line.points[lo - 1], b = line.points[lo]
            let t = (u - a.at) / max(b.at - a.at, 1e-9)
            return (strength, a.across + (b.across - a.across) * t)
        }
        return nil
    }

    // MARK: Laying Tosses, Islands, and Slope Pads

    /// Each pocket but the last throws toward the next, from where its
    /// berm starts to just past where it ends -- off the lip, at the
    /// steepest pitch its rail climbs back out of the pocket, so a deeper
    /// or sharper pocket throws steeper, like the lip of a jump.
    static func layTosses(
        pockets: [LaidRhythm.Pocket],
        rhythms: [TrackBlueprint.Rhythm],
        samples: [Sample],
        left: [Double],
        right: [Double],
        running: Double,
        laidLength: Double,
        sampleAtLaid: (Double) -> Int
    ) -> [Toss?] {
        let count = samples.count
        let scale = running / laidLength
        var toss = [Toss?](repeating: nil, count: count)
        var link: [Int: Int] = [:]
        for (from, to) in zip(pockets, pockets.dropFirst()) where from.rhythm == to.rhythm {
            let rhythm = rhythms[from.rhythm]
            let linkIndex = link[from.rhythm, default: 0]
            link[from.rhythm] = linkIndex + 1
            let rail = from.side == .left ? left : right
            var pitch = 0.0
            var strength = rhythm.toss
            if let aims = rhythm.throwAims, linkIndex < aims.count {
                let aim = aims[linkIndex]
                pitch = min(maxTossPitch, abs(aim.heading) * .pi / 180)
                strength = aim.strength
            } else {
                var index = sampleAtLaid(from.at)
                let lip = sampleAtLaid(from.at + from.exitReach)
                while index != lip {
                    let next = (index + 1) % count
                    var run = samples[next].arcLength - samples[index].arcLength
                    if run <= 0 { run += running }
                    pitch = max(pitch, atan2(rail[index] - rail[next], run))
                    index = next
                }
            }
            guard strength > 0 else { continue }
            let landing = sampleAtLaid(to.at)
            // Use the same outgoing reach as the rail handle, including wall steepness.
            let lipFrom = from.at + 1e-8
            let lipTo = from.at + from.exitReach
            for index in 0 ..< count {
                let s = samples[index].arcLength / scale
                for u in [s - laidLength, s, s + laidLength] where u >= lipFrom && u <= lipTo {
                    toss[index] = Toss(side: from.side, landing: landing, landingSide: to.side, strength: min(1, strength), pitch: min(maxTossPitch, pitch))
                }
            }
        }
        return toss
    }

    static func layBlocks(
        _ islands: [TrackBlueprint.Island],
        arc: (TrackBlueprint.Spot) -> Double?,
        samples: [Sample],
        left: [Double],
        right: [Double],
        height: [Double],
        scale: Double,
        sampleAtLaid: (Double) -> Int
    ) -> [Block] {
        var blocks: [Block] = []
        for (number, island) in islands.enumerated() {
            guard let at = arc(island.at) else { continue }
            let radius = max(0.02, island.width / 2)
            let spine = max(0, island.length / 2 - radius)
            let middle = sampleAtLaid(at)
            var points: [SIMD2<Double>] = []
            let steps = max(1, Int((2 * spine * scale / 0.04).rounded(.up)))
            for step in 0 ... (spine > 0 ? steps : 0) {
                let u = spine > 0 ? at - spine + 2 * spine * Double(step) / Double(steps) : at
                let index = sampleAtLaid(u)
                let across = max(-1, min(1, island.across))
                let width = across >= 0 ? left[index] : right[index]
                points.append(samples[index].point + samples[index].normal * across * width)
            }
            blocks.append(Block(
                spine: points,
                radius: radius,
                sampleIndex: middle,
                reach: spine * scale + radius,
                offset: max(-1, min(1, island.across)) * (island.across >= 0 ? left[middle] : right[middle]),
                raised: height[middle] >= 0.5,
                tier: Int((height[middle] + 0.5).rounded(.down)),
                island: number
            ))
        }
        return blocks
    }

    static func layPads(
        _ pads: [TrackBlueprint.SlopePad],
        arc: (TrackBlueprint.Spot) -> Double?,
        samples: [Sample],
        running: Double,
        laidLength: Double
    ) -> [PadField] {
        var fields: [PadField] = []
        for pad in pads {
            guard let at = arc(pad.at) else { continue }
            let half = max(0.02, pad.length / 2)
            let edge = min(half * 0.5, 0.12)
            let weights = samples.map { sample -> Double in
                var gap = abs(sample.arcLength / running * laidLength - at)
                gap = min(gap, laidLength - gap)
                return smoothstep(0, edge, half - gap)
            }
            let centre = weights.indices.max { weights[$0] < weights[$1] } ?? 0
            let radians = pad.angle * .pi / 180
            fields.append(PadField(
                weights: weights,
                centre: centre,
                across: max(-1, min(1, pad.across)),
                half: max(0.05, min(1, pad.width / 2)),
                radians: radians,
                depth: pad.depth,
                world: pad.fixed == true ? samples[centre].normal * sin(radians) + samples[centre].tangent * cos(radians) : nil,
                warp: pad.warp.map { max(0.05, min(1, $0)) } ?? 0,
                turn: pad.turn.map { abs($0) % 2 }
            ))
        }
        return fields
    }
}

/// Orthographic road surface. Deck heights are authored. Gravity arrows
/// define grades, so integrate their longitudinal component around the lap.
public struct RoadRelief: Sendable {
    public let uphill: SIMD2<Double>
    public let left: Double
    public let right: Double

    public static func profile(_ track: TrackGeometry) -> [RoadRelief] {
        let count = track.samples.count
        guard count > 0, track.totalLength > 0 else { return [] }
        let grade = track.samples.indices.map { -0.42 * track.slopeAlong(at: $0) }
        var height = Array(repeating: 0.0, count: count)
        var rise = 0.0
        for i in height.indices {
            height[i] = rise
            rise += grade[i] * track.segmentLength[i]
        }
        // Some courses only have downhill arrows. Close the seam by
        // distributing their residual height over the lap.
        for i in height.indices {
            height[i] -= rise * track.samples[i].arcLength / track.totalLength
        }
        let floor = height.min() ?? 0
        return track.samples.indices.map { i in
            let s = track.samples[i]
            let prev = (i + count - 1) % count
            let next = (i + 1) % count
            let run = max(1e-6, track.segmentLength[prev] + track.segmentLength[i])
            let deckGrade = 0.28 * (track.deck[next] - track.deck[prev]) / run
            let across = -0.52 * track.slope(at: i)
            let width = track.leftWidth[i] + track.rightWidth[i]
            let base = 0.28 * track.deck[i] + 0.24 * tanh((height[i] - floor) / 0.55)
            let bankRise = 0.34 * tanh(width * across / 0.34)
            let vector = s.tangent * (grade[i] + deckGrade) + s.normal * across
            let magnitude = simd_length(vector)
            let angle = atan(magnitude) / max(1e-8, magnitude)
            return RoadRelief(uphill: vector * angle, left: base + max(0, bankRise),
                              right: base + max(0, -bankRise))
        }
    }
}
