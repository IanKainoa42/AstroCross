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
    private(set) var base: [Double]
    private(set) var left: [Double]
    private(set) var right: [Double]
    private var bowlLeft: [(foot: Double, depth: Double, strength: Double)?]
    private var bowlRight: [(foot: Double, depth: Double, strength: Double)?]
    private var padCentres: [SIMD2<Double>]
    /// Slopes and pads down the road really lower it, on walls to the ground.
    let isTall: Bool
    /// Each inside berm eased to nothing at its two ends.
    private var insideEnds: [[Double]]
    /// Each slope pad's tilt, eased in from the flat road at both ends.
    private var padEnds: [[Double]]
    /// The cross slope, eased along the road so a slope does not start as a step.
    private(set) var cross: [Double]

    /// Rise of one bridge level, in ship radii.
    static let tierLift = 3.2
    /// Road tilt per unit of slope pull (rise over run).
    static let crossGrade = 0.3
    static let alongGrade = 0.22
    static let padGrade = 0.3
    /// Tall tracks (Ian 2026-12-25, after 'the pads that I put down... it's got
    /// to actually lower'): the first three to fly before the rest follow.
    static let tallTracks: Set<String> = ["meollow", "croikey", "gatepick"]
    /// A tall track's steepest grade per unit of pull. A track with long
    /// slopes gets less, so its lap stays within `tallRange` ship radii: the
    /// camera rides 47 up, and a road much nearer it would fill the screen.
    static let tallGrade = 0.45
    static let tallRange = 30.0
    /// Heights of the lip of an outside berm, an inside berm's ridge, a
    /// hairpin's hill and a bank turn's bank, in ship radii.
    static let bermHeight = 1.7
    static let insideHeight = 0.5
    static let hillHeight = 1.6
    static let bankHeight = 1.3
    /// The coping of a spine down the middle of the road, in ship radii.
    static let spineHeight = 1.2
    /// Air a deck keeps over the road it crosses, slab included, in ship
    /// radii: the slab is 1.1 thick and a ship stands about 1.2 tall.
    static let clearance = 2.8

    init(track: TrackGeometry, configuration: TrackConfiguration) {
        self.track = track
        unit = configuration.shipRadius
        isTall = Self.tallTracks.contains(track.id)
        let count = track.samples.count
        left = (0 ..< count).map { track.halfWidth(.left, index: $0) }
        right = (0 ..< count).map { track.halfWidth(.right, index: $0) }

        // Decks are real heights. A slope down the road is a grade: add it
        // up round the lap, then take out the drift so the lap closes.
        let total = max(track.totalLength, 1e-9)
        var along = Array(repeating: 0.0, count: count)
        var sum = 0.0
        for i in 0 ..< count {
            along[i] = sum
            var pull = track.slopeAlong.indices.contains(i) ? track.slopeAlong[i] : 0
            // A pad lowers the whole road by the share of its pull that
            // points down it; the rest stays a tilted patch (`height`).
            if isTall {
                for (index, pad) in track.pads.enumerated() where pad.warp == 0 && pad.weights[i] > 0 {
                    pull += pad.weights[i] * pad.depth * simd_dot(track.padDirection(index, at: i), track.samples[i].tangent)
                }
            }
            sum -= max(-2, min(2, pull)) * track.segmentLength[i]
        }
        // The lap ends at the height it began: climb back evenly all the way.
        along = (0 ..< count).map { along[$0] - sum * track.samples[$0].arcLength / total }
        let range = ((along.max() ?? 0) - (along.min() ?? 0)) / configuration.shipRadius
        let grade = isTall ? min(Self.tallGrade, Self.tallRange / max(range, 1e-9)) : Self.alongGrade
        base = (0 ..< count).map { i in
            let deck = track.deck.indices.contains(i) ? track.deck[i] : 0
            return deck * Self.tierLift * configuration.shipRadius + along[i] * grade
        }

        func bowl(_ side: RailSide, _ i: Int) -> (foot: Double, depth: Double, strength: Double)? {
            guard let profile = TrackEngine.bowlProfile(side: side, index: i, track: track, configuration: configuration) else { return nil }
            return (profile.foot, max(profile.depth, 1e-6), min(1, track.berm(side, at: i)))
        }
        bowlLeft = (0 ..< count).map { bowl(.left, $0) }
        bowlRight = (0 ..< count).map { bowl(.right, $0) }
        // A slope's pull switches on at a sample; the road cannot. Ease it in
        // over a few ship lengths.
        let spacing = max(1e-6, track.totalLength / Double(max(1, count)))
        let reach = max(1, Int((configuration.shipRadius * 4 / spacing).rounded()))
        var eased = (0 ..< count).map { max(-2, min(2, track.slope.indices.contains($0) ? track.slope[$0] : 0)) }
        for _ in 0 ..< 2 {
            let source = eased
            for i in 0 ..< count {
                var total = 0.0
                for k in -reach ... reach { total += source[((i + k) % count + count) % count] }
                eased[i] = total / Double(2 * reach + 1)
            }
        }
        cross = eased
        // A berm grows out of the road along its length too; a berm only a
        // few samples long would otherwise stand up as a fin.
        func grown(_ bowls: [(foot: Double, depth: Double, strength: Double)?]) -> [(foot: Double, depth: Double, strength: Double)?] {
            var strength = bowls.map { $0?.strength ?? 0 }
            for _ in 0 ..< 2 {
                let source = strength
                for i in 0 ..< count {
                    var total = 0.0
                    for k in -reach ... reach { total += source[((i + k) % count + count) % count] }
                    strength[i] = total / Double(2 * reach + 1)
                }
            }
            // The blur is still half way up where a berm simply stops, so
            // bring each end down to the road itself.
            let ends = Self.taper(bowls.map { $0 != nil }, reach: reach * 2)
            return bowls.indices.map { i in bowls[i].map { ($0.foot, $0.depth, min($0.strength, strength[i]) * ends[i]) } }
        }
        bowlLeft = grown(bowlLeft)
        bowlRight = grown(bowlRight)
        insideEnds = track.insideLanes.map { Self.taper($0.strength.map { $0 > 0.001 }, reach: reach * 2) }
        padEnds = track.pads.map { Self.taper($0.weights.map { $0 > 0.001 }, reach: reach * 3) }
        padCentres = track.pads.map { pad in
            let i = min(max(0, pad.centre), count - 1)
            return track.samples[i].point + track.samples[i].normal * track.offset(across: pad.across, at: i)
        }
        if track.topTier > 0 { clearBridges() }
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
                    let here = local ?? (height(i, offset) - base[i])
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

    /// Height of the road surface at a sample, `offset` from the centreline
    /// (positive toward the left rail).
    func height(_ i: Int, _ offset: Double) -> Double {
        var h = base[i]
        // A cross slope pulls toward the side that is lower.
        h -= cross[i] * offset * Self.crossGrade
        // A pad is a patch of road tilted the way it pulls.
        if !track.pads.isEmpty {
            let across = track.across(offset: offset, at: i)
            let here = track.samples[i].point + track.samples[i].normal * offset
            for (index, pad) in track.pads.enumerated() where pad.warp == 0 {
                let weight = pad.weights[i]
                guard weight > 0 else { continue }
                let side = 1 - Self.smoothstep(max(0, pad.half - 0.2), pad.half, abs(across - pad.across))
                guard side > 0 else { continue }
                let direction = track.padDirection(index, at: i)
                // On a tall track the road itself already falls (`base`).
                let run = isTall
                    ? simd_dot(direction, track.samples[i].normal) * (offset - track.offset(across: pad.across, at: i))
                    : simd_dot(here - padCentres[index], direction)
                h -= weight * padEnds[index][i] * side * min(TrackBlueprint.slopeMaxDepth, pad.depth) * Self.padGrade * run
            }
        }
        // An outside berm climbs from its foot to the rail.
        if let bowl = bowlLeft[i] {
            let t = min(1.15, max(0, (offset - bowl.foot) / bowl.depth))
            h += Self.bermHeight * unit * bowl.strength * t * t
        }
        if let bowl = bowlRight[i] {
            let t = min(1.15, max(0, (-offset - bowl.foot) / bowl.depth))
            h += Self.bermHeight * unit * bowl.strength * t * t
        }
        // A hairpin's hill and a bank turn's bank rise toward the outside.
        h += rise(track.hairpinHill, i, offset) * Self.hillHeight * unit
        h += rise(track.bankTurn, i, offset) * Self.bankHeight * unit
        // An inside berm is a ridge along its line.
        for (number, lane) in track.insideLanes.enumerated() where lane.strength.indices.contains(i) && lane.strength[i] > 0.001 {
            let half = max(1e-6, 0.35 * track.lineWidth[i] * lane.thickness(at: i))
            let q = abs(offset - lane.offset[i]) / half
            if q < 1 {
                let k = 1 - q * q
                h += Self.insideHeight * unit * min(1, lane.strength[i]) * insideEnds[number][i] * k * k
            }
        }
        h += Self.spineHeight * unit * spine(i, offset)
        return h
    }

    /// 0...1 up the centre spine: flat along its coping, falling to the road.
    private func spine(_ i: Int, _ offset: Double) -> Double {
        guard track.spineFace.indices.contains(i), track.spineFace[i] > 0.01 else { return 0 }
        let reach = max(track.spineReach[i], track.spineGrind[i])
        return min(1, track.spineFace[i]) * (1 - Self.smoothstep(track.spineGrind[i] * 0.4, reach, abs(offset - track.spineOffset[i])))
    }

    /// 0 at the ends of every run of `on`, easing up to 1 within `reach`
    /// samples (half the run, if it is shorter), round the lap's seam.
    private static func taper(_ on: [Bool], reach: Int) -> [Double] {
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

    private static func smoothstep(_ a: Double, _ b: Double, _ x: Double) -> Double {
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
        let step = unit * 0.5
        let lo = max(-right[i], offset - step), hi = min(left[i], offset + step)
        let across = hi > lo ? (height(i, hi) - height(i, lo)) / (hi - lo) : 0
        let next = (i + 1) % count, back = (i + count - 1) % count
        let run = track.segmentLength[back] + track.segmentLength[i]
        let along = run > 1e-9 ? (height(next, offset) - height(back, offset)) / run : 0
        let sample = track.samples[i]
        let gradient = sample.normal * across + sample.tangent * along
        return simd_normalize(SIMD3(-gradient.x, -gradient.y, 1))
    }

    /// What the road is at a spot, as how much of each feature's colour to mix in.
    func feature(_ i: Int, _ offset: Double) -> (slope: Double, berm: Double, inside: Double, hill: Double, bank: Double, spine: Double) {
        var slope = min(1, simd_length(track.slopeVector(at: i)) * 0.6)
        if !track.pads.isEmpty { slope = max(slope, min(1, simd_length(track.padPull(at: i, offset: offset)) * 0.6)) }
        var berm = 0.0
        if let bowl = bowlLeft[i] { berm = max(berm, bowl.strength * min(1, max(0, (offset - bowl.foot) / bowl.depth))) }
        if let bowl = bowlRight[i] { berm = max(berm, bowl.strength * min(1, max(0, (-offset - bowl.foot) / bowl.depth))) }
        var inside = 0.0
        for (number, lane) in track.insideLanes.enumerated() where lane.strength.indices.contains(i) && lane.strength[i] > 0.001 {
            let half = max(1e-6, 0.35 * track.lineWidth[i] * lane.thickness(at: i))
            let q = abs(offset - lane.offset[i]) / half
            if q < 1 { inside = max(inside, min(1, lane.strength[i]) * insideEnds[number][i] * (1 - q * q)) }
        }
        return (slope, berm, inside, rise(track.hairpinHill, i, offset), rise(track.bankTurn, i, offset), spine(i, offset))
    }
}
