import Foundation
import WARBLECore
import simd

// MARK: - The surface

/// How high the road is at any sample and offset. The simulation stores
/// decks as heights but slopes, berms and hills as pulls, so this turns each
/// pull into the shape that would cause it. The gains are how tall things
/// look, not how they race.
struct Race3DSurface: Sendable {
    let track: TrackGeometry
    /// One ship radius, the yardstick for every height here.
    let unit: Double
    var base: [Double]
    /// The bridge level each sample is drawn at.
    var level: [Int] = []
    /// Road 2 of a fork's Y, if there is one, and the other road through the
    /// Y's throats (`joinFork`).
    var second: [Race3DSurface] = []
    var beside: [Beside?] = []
    private(set) var left: [Double]
    private(set) var right: [Double]
    private var bowlLeft: [(foot: Double, depth: Double, strength: Double, deck: Double)?]
    private var bowlRight: [(foot: Double, depth: Double, strength: Double, deck: Double)?]
    /// How steep each berm's face is drawn, from the builder's Slope. Under
    /// 100% the face is lower. No face may pass 45 degrees (a steeper one
    /// turns its back on a 45 degree camera), so over 100% the curve at the
    /// foot shortens instead (`bendLeft`): at 200% the face is a straight 45
    /// degree wall from the floor, about half as tall again (Ian 2026-12-28:
    /// "I wish that it changed the slope like it says it would").
    private var steepLeft: [Double] = [], steepRight: [Double] = []
    private var bendLeft: [Double] = [], bendRight: [Double] = []
    /// Where an edge is open (bumpers off), 0...1 eased along the lap: the
    /// last hull's width of road rises to a low rough rim there.
    private var rimLeft: [Double] = [], rimRight: [Double] = []
    private var hull = 0.0
    static let rimHeight = 0.55
    static let bend = (stock: 0.6, least: 0.1)
    /// How deep and how wide each inside berm's slot is cut, by lane and
    /// sample, both in world units; no width, no slot.
    private var slots: [[(depth: Double, half: Double)]] = []
    /// Each slope pad's tilt, eased in from the flat road at both ends.
    private var padEnds: [[Double]]
    /// 0...1 up the ramp against each rail (`RailSide` order): kickers, teeth and jumps.
    private(set) var ramps: [[Double]]
    private var toothed: [[Bool]]
    /// The cross slope, eased along the road so a slope does not start as a step.
    private(set) var cross: [Double]

    /// Rise of one bridge level, in ship radii.
    static let tierLift = 3.2
    /// Road tilt per unit of slope pull (rise over run).
    static let crossGrade = 0.3
    static let padGrade = 0.3
    /// Every track is tall (Ian 2026-12-25: "if you could see the slope
    /// visibly, you don't need arrows"): slopes and pads down the road really
    /// lower it, on walls to the ground. This is the steepest grade per unit
    /// of pull. A track with long slopes gets less, so its lap stays within
    /// `tallRange` ship radii.
    static let tallGrade = 0.45
    static let tallRange = 30.0
    /// The numbers off Ian's dial-in sheet (2026-12-26), in ship radii. An
    /// outside berm's face curves up to 65 degrees and ends in a short
    /// straight wall; it is as tall as it is deep allows, 7.9 at the most.
    static let bermHeight = 9.5
    /// The lip rail: level with the race floor, at the top of every berm.
    static let lipRail = (width: 1.05, height: 0.05)
    /// How far a jumping hull lies along the face's own line (65 degrees).
    static let airLean = 0.8 * 45 * Double.pi / 180
    /// An inside berm is a thin cut in the floor: its depth and half width.
    static let slotDepth = 0.05
    static let slotHalf = 0.125
    static let slotLip = 0.04
    static let hillHeight = 3.5
    static let bankHeight = 2.9
    /// A spine's faces, how sharply they curve up, and the bar on top; the
    /// ramps against a jump's rail, and the low kerb along bunker teeth.
    static let spineHeight = 4.0
    static let spineCurve = 2.7
    static let spineBar = 0.1
    static let jumpRamp = (height: 1.6, width: 1.2)
    static let toothRamp = (height: 0.1, width: 0.6)
    /// Air a deck keeps over the road it crosses, slab included, in ship
    /// radii: the slab is 1.1 thick and a ship stands about 1.2 tall.
    static let clearance = 2.8

    init(track: TrackGeometry, configuration: TrackConfiguration) {
        self.track = track
        unit = configuration.shipRadius
        let count = track.samples.count
        left = (0 ..< count).map { track.halfWidth(.left, index: $0) }
        right = (0 ..< count).map { track.halfWidth(.right, index: $0) }

        // Decks are real heights. A slope down the road is a grade: add it
        // up round the lap, then take out the drift so the lap closes.
        let total = max(track.totalLength, 1e-9)
        var along = Array(repeating: 0.0, count: count)
        var sum = 0.0
        // Pulls switch on at a sample; a road that did was a fold across the
        // track. Eased over a few ship lengths, like the cross slope below.
        let spacing = max(1e-6, track.totalLength / Double(max(1, count)))
        let reach = max(1, Int((configuration.shipRadius * 4 / spacing).rounded()))
        func eased(_ values: [Double]) -> [Double] {
            var out = values
            for _ in 0 ..< 2 {
                let source = out
                for i in 0 ..< count {
                    var total = 0.0
                    for k in -reach ... reach { total += source[((i + k) % count + count) % count] }
                    out[i] = total / Double(2 * reach + 1)
                }
            }
            return out
        }
        let pulls = eased((0 ..< count).map { i in
            var pull = track.slopeAlong.indices.contains(i) ? track.slopeAlong[i] : 0
            // A pad lowers the whole road by the share of its pull that
            // points down it; the rest stays a tilted patch (`height`).
            for (index, pad) in track.pads.enumerated() where pad.warp == 0 && pad.weights[i] > 0 {
                pull += pad.weights[i] * pad.depth * simd_dot(track.padDirection(index, at: i), track.samples[i].tangent)
            }
            return max(-2, min(2, pull))
        })
        for i in 0 ..< count {
            along[i] = sum
            sum -= pulls[i] * track.segmentLength[i]
        }
        // The lap ends at the height it began: climb back evenly all the way.
        along = (0 ..< count).map { along[$0] - sum * track.samples[$0].arcLength / total }
        let range = ((along.max() ?? 0) - (along.min() ?? 0)) / configuration.shipRadius
        let grade = min(Self.tallGrade, Self.tallRange / max(range, 1e-9))
        base = (0 ..< count).map { i in
            let deck = track.deck.indices.contains(i) ? track.deck[i] : 0
            return deck * Self.tierLift * configuration.shipRadius + along[i] * grade
        }

        func bowl(_ side: RailSide, _ i: Int) -> (foot: Double, depth: Double, strength: Double, deck: Double)? {
            guard let profile = TrackEngine.bowlProfile(side: side, index: i, track: track, configuration: configuration) else { return nil }
            return (profile.foot, max(profile.depth, 1e-6), min(1, track.berm(side, at: i)), profile.deck)
        }
        bowlLeft = (0 ..< count).map { bowl(.left, $0) }
        bowlRight = (0 ..< count).map { bowl(.right, $0) }
        cross = eased((0 ..< count).map { max(-2, min(2, track.slope.indices.contains($0) ? track.slope[$0] : 0)) })
        // A berm grows out of the road along its length too; a berm only a
        // few samples long would otherwise stand up as a fin.
        func grown(_ bowls: [(foot: Double, depth: Double, strength: Double, deck: Double)?]) -> [(foot: Double, depth: Double, strength: Double, deck: Double)?] {
            let strength = eased(bowls.map { $0?.strength ?? 0 })
            // The blur is still half way up where a berm simply stops, so
            // bring each end down to the road itself.
            // Long, so no berm ends in a shoulder (Ian 2026-12-26: "everything
            // should taper").
            let ends = Self.taper(bowls.map { $0 != nil }, reach: reach * 5)
            return bowls.indices.map { i in bowls[i].map { ($0.foot, $0.depth, min($0.strength, strength[i]) * ends[i], $0.deck) } }
        }
        let slopes = [RailSide.left, .right].map { side in eased((0 ..< count).map { min(TrackBlueprint.BermStretch.slopeMost, max(0.2, track.bermSlopeScale(side, at: $0))) }) }
        steepLeft = slopes[0].map { min(1, $0) }
        steepRight = slopes[1].map { min(1, $0) }
        func bends(_ slope: [Double]) -> [Double] {
            slope.map { Self.bend.stock - (Self.bend.stock - Self.bend.least) * min(1, max(0, $0 - 1)) }
        }
        hull = configuration.shipRadius
        let rims = [RailSide.left, .right].map { side in
            eased((0 ..< count).map { configuration.openEdges && configuration.edgeRim > 0 && TrackEngine.edgeIsOpen(side, at: $0, track: track) ? 1.0 : 0 })
        }
        rimLeft = rims[0]
        rimRight = rims[1]
        bendLeft = bends(slopes[0])
        bendRight = bends(slopes[1])
        bowlLeft = grown(bowlLeft)
        bowlRight = grown(bowlRight)
        slots = track.insideLanes.map { Self.slots($0, on: track, unit: configuration.shipRadius) }
        padEnds = track.pads.map { Self.taper($0.weights.map { $0 > 0.001 }, reach: reach * 3) }
        let masks = TrackScene.kickers(on: track)
        toothed = masks.teeth
        ramps = RailSide.allCases.map { side in
            let s = side.rawValue
            let on = (0 ..< count).map { masks.teeth[s][$0] || masks.jumps[s][$0] || masks.bumps[s][$0] }
            return Self.taper(on, reach: reach * 4)
        }
        if track.topTier > 0 { clearBridges() }
        level = (0 ..< count).map { track.tier($0) }
        joinFork(configuration: configuration)
    }

    /// No rim stands across a Y's throat: each road keeps only its outer one.
    mutating func clearRims() {
        for i in rimLeft.indices where beside[i] != nil {
            if innerSide(i) == .left { rimLeft[i] *= 1 - Self.smoothstep(0, unit * 0.6, -outside(i, left[i])) }
            else { rimRight[i] *= 1 - Self.smoothstep(0, unit * 0.6, -outside(i, -right[i])) }
        }
    }

    /// Slopes add up to real height, and nothing in the simulation keeps a
    /// long downhill from running a deck into the road it crosses (Meollow's
    /// was 22 radii under it). Wherever two levels overlap, ease the upper
    /// road up and the lower one down over a long swell until the deck clears.
    private mutating func clearBridges() {
        let count = track.samples.count
        let cell = 0.4
        struct Cell: Hashable { var x: Int, y: Int }
        func key(_ p: SIMD2<Double>) -> Cell { Cell(x: Int((p.x / cell).rounded(.down)), y: Int((p.y / cell).rounded(.down))) }
        // Every road spot, by place, a few across each sample.
        var spots: [Cell: [Int]] = [:]
        for i in stride(from: 0, to: count, by: 2) {
            let sample = track.samples[i]
            var seen: Set<Cell> = []
            for k in 0 ... 6 {
                let offset = -right[i] + (left[i] + right[i]) * Double(k) / 6
                if seen.insert(key(sample.point + sample.normal * offset)).inserted {
                    spots[key(sample.point + sample.normal * offset), default: []].append(i)
                }
            }
        }
        // What each overlap asks: base[upper] - base[lower] of at least `need`.
        struct Pair: Hashable { var upper: Int, lower: Int }
        var asks: [Pair: (upper: Int, lower: Int, need: Double)] = [:]
        for i in stride(from: 0, to: count, by: 3) where track.tier(i) > 0 {
            let sample = track.samples[i]
            for k in 0 ... 6 {
                let offset = -right[i] + (left[i] + right[i]) * Double(k) / 6
                let spot = sample.point + sample.normal * offset
                var local: Double?
                for j in spots[key(spot)] ?? [] where track.tier(j) < track.tier(i) {
                    let gap = spot - track.samples[j].point
                    guard abs(simd_dot(gap, track.samples[j].tangent)) <= track.segmentLength[j] * 1.2 else { continue }
                    let under = simd_dot(gap, track.samples[j].normal)
                    guard under < left[j], under > -right[j], separation(i, j) > 0.6 else { continue }
                    let here = local ?? (road(i, offset) - base[i])
                    local = here
                    let need = Self.clearance * unit + height(j, under) - base[j] - here
                    let pair = Pair(upper: i / 8, lower: j / 8)
                    if need > asks[pair]?.need ?? -.infinity { asks[pair] = (i, j, need) }
                }
            }
        }
        let list = asks.values.sorted { ($0.upper, $0.lower) < ($1.upper, $1.lower) }
        func swell(_ centre: Int, by amount: Double, width: Double) {
            base[centre] += amount
            for way in [1, -1] {
                var i = centre, run = 0.0
                while true {
                    let next = (i + way + count) % count
                    run += track.segmentLength[way > 0 ? i : next]
                    guard run < width, next != centre else { break }
                    base[next] += amount * (0.5 + 0.5 * cos(.pi * run / width))
                    i = next
                }
            }
        }
        for _ in 0 ..< 80 {
            var worst = 0.0
            for ask in list {
                let short = ask.need - (base[ask.upper] - base[ask.lower])
                guard short > 0.02 * unit else { continue }
                worst = max(worst, short)
                let width = max(0.4, min(5, 0.45 * separation(ask.upper, ask.lower)))
                swell(ask.upper, by: short * 0.52, width: width)
                swell(ask.lower, by: -short * 0.52, width: width)
            }
            if worst == 0 { break }
        }
    }

    /// The shorter way round the lap between two samples.
    private func separation(_ a: Int, _ b: Int) -> Double {
        let gap = abs(track.samples[a].arcLength - track.samples[b].arcLength)
        return min(gap, track.totalLength - gap)
    }

    /// Height of what a ship rides at a sample, `offset` from the centreline
    /// (positive toward the left rail): the road and what stands on it.
    func height(_ i: Int, _ offset: Double) -> Double { road(i, offset) + solid(i, offset) * unit }

    /// The road alone.
    func road(_ i: Int, _ offset: Double) -> Double {
        var h = base[i]
        // A cross slope pulls toward the side that is lower.
        h -= cross[i] * offset * Self.crossGrade
        // A pad is a patch of road tilted the way it pulls.
        if !track.pads.isEmpty {
            let across = track.across(offset: offset, at: i)
            for (index, pad) in track.pads.enumerated() where pad.warp == 0 {
                let weight = pad.weights[i]
                guard weight > 0 else { continue }
                let side = 1 - Self.smoothstep(max(0, pad.half - 0.2), pad.half, abs(across - pad.across))
                guard side > 0 else { continue }
                let direction = track.padDirection(index, at: i)
                // Down the road, the road itself already falls (`base`).
                let run = simd_dot(direction, track.samples[i].normal) * (offset - track.offset(across: pad.across, at: i))
                h -= weight * padEnds[index][i] * side * min(TrackBlueprint.slopeMaxDepth, pad.depth) * Self.padGrade * run
            }
        }
        // An outside berm climbs from its foot to the rail.
        if let bowl = bowlLeft[i] {
            h += bowl.strength * steepLeft[i] * face((offset - bowl.foot) / bowl.depth, depth: bowl.depth, bend: bendLeft[i])
        }
        if let bowl = bowlRight[i] {
            h += bowl.strength * steepRight[i] * face((-offset - bowl.foot) / bowl.depth, depth: bowl.depth, bend: bendRight[i])
        }
        // An open edge's rim: up over the last hull's width.
        if rimLeft[i] > 0 {
            let t = Self.smoothstep(track.leftWidth[i] - hull * 2, track.leftWidth[i], offset)
            h += rimLeft[i] * t * Self.rimHeight * unit
        }
        if rimRight[i] > 0 {
            let t = Self.smoothstep(track.rightWidth[i] - hull * 2, track.rightWidth[i], -offset)
            h += rimRight[i] * t * Self.rimHeight * unit
        }
        // A hairpin's hill and a bank turn's bank rise toward the outside.
        h += rise(track.hairpinHill, i, offset) * Self.hillHeight * unit
        h += rise(track.bankTurn, i, offset) * Self.bankHeight * unit
        // 3D Supercross rhythm mounds span across the road.
        if track.moundHeight.indices.contains(i), track.moundHeight[i] > 0 {
            h += track.moundHeight[i] * unit
        }
        return h
    }

    // MARK: What stands on the road

    /// A spine is two outside berms back to back (Ian 2026-12-26: "the center
    /// spine should look like berms too"), meeting on a flat top flush with
    /// their lips, which is the part a ship grinds. Its height in ship radii,
    /// and how far its top and its faces reach from the middle.
    func spine(_ i: Int) -> (height: Double, top: Double, reach: Double) {
        guard track.spineFace.indices.contains(i), track.spineFace[i] > 0.02 else { return (0, 0, unit * 0.2) }
        return (Self.spineHeight * min(1, track.spineFace[i]), track.spineGrind[i], track.spineReach[i])
    }

    /// 0 at a spine's foot to 1 on its bar.
    static func spineRise(_ x: Double, top: Double, reach: Double) -> Double {
        pow(min(1, max(0, (reach - x) / max(reach - top, 1e-9))), spineCurve)
    }

    /// A berm's face, `t` 0...1 from its foot to its lip: a round curve up to
    /// 65 degrees over the first 0.88 of it, then straight wall, level past
    /// the lip. As a share of how deep it is, up to `bermHeight`.
    private func face(_ t: Double, depth: Double, bend: Double = Race3DSurface.bend.stock) -> Double {
        // 55 degrees since b198 (Ian: "lower it down 10 degrees and make it
        // taller"): a shorter curve and a longer straight wall.
        let t = min(1, max(0, t))
        // 45 degrees since b203 (Ian 2026-12-27: "lower the berm angle 10 degrees"):
        // a round arc that reaches 45 degrees at `bend`, then straight.
        let round = bend * 2.0.squareRoot(), arc = min(t, bend) / round
        let rise = round * (1 - (1 - arc * arc).squareRoot()) + max(0, t - bend) * 1.0
        return rise * min(depth, Self.bermHeight * unit / 0.6485)
    }

    /// A berm's lip across the road at a sample and the width of the flat deck
    /// past it, while the berm is tall enough to have one.
    /// How far a berm has grown at a sample, 0...1: its rail thins with it.
    func grown(_ side: RailSide, _ i: Int) -> Double {
        let strength = (side == .left ? bowlLeft[i] : bowlRight[i])?.strength ?? 0
        return Self.smoothstep(0.35, 0.95, strength)
    }

    /// Where a berm's face meets the floor, out from the middle of the road,
    /// and how wide the face is.
    func foot(_ side: RailSide, _ i: Int) -> (foot: Double, depth: Double)? {
        guard let bowl = side == .left ? bowlLeft[i] : bowlRight[i], bowl.strength > 0.35 else { return nil }
        return (bowl.foot, bowl.depth)
    }

    func lip(_ side: RailSide, _ i: Int) -> (offset: Double, deck: Double)? {
        guard let bowl = side == .left ? bowlLeft[i] : bowlRight[i], bowl.strength > 0.35 else { return nil }
        return (side.sign * (bowl.foot + bowl.depth), bowl.deck)
    }

    // MARK: What is cut into the road

    /// An inside berm's slot: cut wherever the groove holds a ship, with round
    /// an even width and ends drawn out to a point.
    private static func slots(_ lane: TrackGeometry.InsideLane, on track: TrackGeometry, unit: Double) -> [(depth: Double, half: Double)] {
        let count = track.samples.count
        let on = (0 ..< count).map { lane.strength.indices.contains($0) && lane.strength[$0] > 0.05 }
        // How far along the road each sample is from the nearer end of its slot.
        var room = on.map { $0 ? Double.infinity : 0 }
        for way in [1, -1] {
            for step in 0 ..< 2 * count {
                let i = ((way * step) % count + count) % count, back = (i - way + count) % count
                if on[i] { room[i] = min(room[i], room[back] + track.segmentLength[way > 0 ? back : i]) }
            }
        }
        return (0 ..< count).map { i in
            guard on[i] else { return (0, 0) }
            let open = smoothstep(0, unit * 4, room[i])
            return (slotDepth * unit * open, slotHalf * unit * open)
        }
    }

    func slot(_ lane: Int, _ i: Int) -> (depth: Double, half: Double) { slots[lane][i] }

    /// Whether the road is cut away at a spot.
    func isCut(_ i: Int, _ offset: Double) -> Bool {
        slots.indices.contains(where: { slots[$0][i].half > abs(offset - track.insideLanes[$0].offset[i]) })
    }

    func rampSize(_ side: RailSide, _ i: Int) -> (height: Double, width: Double) {
        toothed[side.rawValue][i] ? Self.toothRamp : Self.jumpRamp
    }

    /// The ramp against a rail, `inside` ship radii in from it, to its top
    /// just past the rail.
    func ramp(_ side: RailSide, _ i: Int, inside: Double) -> Double {
        let up = ramps[side.rawValue][i], size = rampSize(side, i)
        // A ramp narrows as it sinks, so its ends come to a point.
        let width = size.width * up
        return up > 0 ? size.height * up * min(1, max(0, (width - inside) / (width + 0.3))) : 0
    }

    /// Height over the road of whatever solid is there, in ship radii.
    func solid(_ i: Int, _ offset: Double) -> Double {
        let crest = spine(i)
        let h = crest.height > 0 ? crest.height * Self.spineRise(abs(offset - track.spineOffset[i]), top: crest.top, reach: crest.reach) : 0
        return max(h, ramp(.left, i, inside: (left[i] - offset) / unit), ramp(.right, i, inside: (offset + right[i]) / unit))
    }

    /// Where a ship's hull rests: across a hollow or against a ridge it
    /// spans from edge to edge, never sinking its wings into the sides.
    func ride(_ i: Int, _ offset: Double) -> Double {
        let lo = max(-right[i], offset - unit * 0.8), hi = min(left[i], offset + unit * 0.8)
        return max(height(i, offset), (height(i, lo) + height(i, hi)) / 2)
    }

    /// 0 at the ends of every run of `on`, easing up to 1 within `reach`
    /// samples (half the run, if it is shorter), round the lap's seam.
    static func taper(_ on: [Bool], reach: Int) -> [Double] {
        let count = on.count
        guard let gap = on.firstIndex(of: false) else { return Array(repeating: 1, count: count) }
        var out = Array(repeating: 0.0, count: count)
        var run: [Int] = []
        for step in 1 ... count {
            let i = (gap + step) % count
            if on[i] { run.append(i); continue }
            let ease = Double(min(reach, max(1, run.count / 2)))
            for (k, at) in run.enumerated() {
                out[at] = smoothstep(0, ease, Double(min(k, run.count - 1 - k)))
            }
            run = []
        }
        return out
    }

    static func smoothstep(_ a: Double, _ b: Double, _ x: Double) -> Double {
        guard b > a else { return x < a ? 0 : 1 }
        let t = min(1, max(0, (x - a) / (b - a)))
        return t * t * (3 - 2 * t)
    }

    /// 0...1 up the outside of a hill whose push is `values[i]` (positive
    /// pushes toward the left rail, so the right side is the high one).
    private func rise(_ values: [Double], _ i: Int, _ offset: Double) -> Double {
        guard values.indices.contains(i), values[i] != 0 else { return 0 }
        let high = values[i] > 0 ? -1.0 : 1.0
        let width = high > 0 ? left[i] : right[i]
        let t = min(1, max(0, high * offset / max(width, 1e-6)))
        return abs(values[i]) * t * t
    }

    /// The surface's upward normal under a ship.
    func normal(_ i: Int, _ offset: Double) -> SIMD3<Double> {
        let count = track.samples.count
        let step = unit * 0.8
        let lo = max(-right[i], offset - step), hi = min(left[i], offset + step)
        let across = hi > lo ? (height(i, hi) - height(i, lo)) / (hi - lo) : 0
        let next = (i + 1) % count, back = (i + count - 1) % count
        let run = track.segmentLength[back] + track.segmentLength[i]
        let along = run > 1e-9 ? (height(next, offset) - height(back, offset)) / run : 0
        let sample = track.samples[i]
        let gradient = sample.normal * across + sample.tangent * along
        return simd_normalize(SIMD3(-gradient.x, -gradient.y, 1))
    }

    /// Supercross mound visual cues at a sample: warm takeoff ramp, crisp
    /// lip/crest bar, and cool mint landing downside so riders read rhythms
    /// cleanly from the 45-degree 3D camera.
    func moundFeature(_ i: Int) -> (takeoff: Double, landing: Double, crest: Double, plateau: Double) {
        guard track.moundHeight.indices.contains(i), track.moundHeight[i] > 0.02 else {
            return (0, 0, 0, 0)
        }
        let h = track.moundHeight[i]
        let slope = track.moundSlope[i]
        let plateau = track.moundPlateau[i] ? 1.0 : 0.0
        let takeoff = slope > 0.2 ? min(1, slope / 14.0) : 0
        let landing = slope < -0.2 ? min(1, -slope / 12.0) : 0
        // Bright crest bar across the peak or tabletop lips.
        let count = track.samples.count
        let next = (i + 1) % count
        let prev = (i + count - 1) % count
        let peakHere = h >= track.moundHeight[prev] - 0.04 && h >= track.moundHeight[next] - 0.04 && abs(slope) < 4.5 && plateau == 0
        let lipEdge = plateau > 0 && (!track.moundPlateau[prev] || !track.moundPlateau[next])
        let crest = (peakHere || lipEdge) ? 1.0 : 0.0
        return (takeoff, landing, crest, plateau)
    }

    /// What the road is at a spot, as how much of each feature's colour to mix in.
    func feature(_ i: Int, _ offset: Double) -> (slope: Double, berm: Double, hill: Double, bank: Double) {
        var slope = min(1, simd_length(track.slopeVector(at: i)) * 0.6)
        if !track.pads.isEmpty { slope = max(slope, min(1, simd_length(track.padPull(at: i, offset: offset)) * 0.6)) }
        var berm = 0.0
        if let bowl = bowlLeft[i] { berm = max(berm, bowl.strength * min(1, max(0, (offset - bowl.foot) / bowl.depth))) }
        if let bowl = bowlRight[i] { berm = max(berm, bowl.strength * min(1, max(0, (-offset - bowl.foot) / bowl.depth))) }
        return (slope, berm, rise(track.hairpinHill, i, offset), rise(track.bankTurn, i, offset))
    }
}


extension Race3DSurface {
    /// How much higher than the main road it is mapped to a side road stands
    /// at its own arc `arc`: it climbs to clear any road it crosses.
    func forkRise(at arc: Double, base: Double) -> Double {
        let (lift, over) = track.forkLift(at: arc)
        guard lift > 0, over >= 0, over < track.samples.count else { return 0 }
        let under = road(over, 0), need = Self.clearance * unit
        // Already a level apart: nothing to climb.
        guard abs(base - under) < need else { return 0 }
        return (under + need - base) * lift
    }
}
