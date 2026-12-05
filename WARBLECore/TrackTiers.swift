import Foundation
import simd

// MARK: Bridge tiers
//
// A blueprint only says which pieces are up on a bridge (`Piece.raised`), so
// on its own a lap can stack at most two levels: the ground and one deck.
// Where three stretches of road cross at one spot, or two bridges cross each
// other, that left two of them on the same level, crossing flat -- ships met
// head on over the junction, and the renderer drew both decks at one height.
//
// `stackTiers` finds every spot where stretches of the lap overlap, and gives
// each stretch through it a level of its own: tier 0 on the ground, 1 for an
// ordinary bridge, 2 for a bridge over a bridge. Where the authored levels
// already differ (every built-in track, and any two-way crossing the builder
// made with one bridge) nothing moves. Otherwise the stretches are stacked
// bottom to top in this order, each at least one tier above the last and
// never below what the blueprint asked for:
//
//   1. the authored level (ground below deck),
//   2. less free road either side for a ramp sits lower -- the stretch with
//      the longest run-up climbs, so the ramps stay as gentle as possible,
//   3. earlier in the lap sits lower.
//
// A stretch lifted above its authored level climbs to the new tier with the
// same smoothstep ramp a bridge uses, `rampLength` per tier, so a two-tier
// climb takes twice the road and the steepest grade matches every other
// bridge. A spot that cannot be separated -- more stretches than
// `tierLimit`, or ramps with too little road to finish before the crossing --
// is reported in `crossings` with its problem, for the builder to flag.

extension TrackGeometry {
    /// Levels a lap may stack at one spot: the ground and two decks.
    public static let tierLimit = 3

    /// Overlaps a pass needs between two stretches before they count as one
    /// crossing, and how far round the lap they must be from each other.
    static let crossingAlong = 1.2

    public enum CrossingProblem: String, Equatable, Sendable {
        /// More stretches through one spot than `tierLimit` levels.
        case tooManyPasses
        /// Not enough road either side for the ramps to reach their tiers.
        case tooLittleRunUp
    }

    /// One stretch of road through a crossing.
    public struct CrossingPass: Equatable, Sendable {
        /// First and last sample of the stretch that overlaps the others
        /// (it may wrap past the line: `last < first`).
        public var first: Int
        public var last: Int
        /// The level it sits at over the crossing.
        public var tier: Int
        /// The level the blueprint gave it.
        public var authored: Int
    }

    /// A spot where stretches of the lap cross over one another.
    public struct Crossing: Equatable, Sendable {
        public var point: SIMD2<Double>
        /// Bottom to top.
        public var passes: [CrossingPass]
        public var problem: CrossingProblem?
        /// Whether any stretch was lifted above its authored level here.
        public var restacked: Bool
    }

    /// Stacks every crossing on the lap; returns each sample's deck level in
    /// tiers (ramps in between) and the crossings found.
    static func stackTiers(
        height: [Double],
        samples: [Sample],
        left: [Double],
        right: [Double],
        length: Double
    ) -> (deck: [Double], crossings: [Crossing]) {
        // A lap raised end to end is a lap on the ground, held up: stack
        // from its own floor.
        if let floor = height.min(), floor >= 1 {
            let stacked = stackTiers(height: height.map { $0 - floor }, samples: samples, left: left, right: right, length: length)
            let lifted = stacked.crossings.map { crossing -> Crossing in
                var crossing = crossing
                crossing.passes = crossing.passes.map { var pass = $0; pass.tier += 1; pass.authored += 1; return pass }
                return crossing
            }
            return (stacked.deck.map { $0 + floor }, lifted)
        }
        let count = samples.count
        guard count > 8 else { return (height, []) }
        let width = (0 ..< count).map { max(left[$0], right[$0]) }
        let widest = width.max() ?? 0
        guard widest > 0 else { return (height, []) }

        func along(_ i: Int, _ j: Int) -> Double {
            let d = abs(samples[i].arcLength - samples[j].arcLength)
            return min(d, length - d)
        }

        // Every pair of samples whose roads overlap, from a grid -- every
        // `stride`-th sample: a crossing is far wider than a few samples.
        let stride = 3
        let cell = 2 * widest
        let xs = samples.map(\.point.x), ys = samples.map(\.point.y)
        let arcs = samples.map(\.arcLength)
        func key(_ x: Int, _ y: Int) -> Int { x &* 73_856_093 ^ y &* 19_349_663 }
        let cx = xs.map { Int(($0 / cell).rounded(.down)) }, cy = ys.map { Int(($0 / cell).rounded(.down)) }
        var grid: [Int: [Int]] = [:]
        for index in Swift.stride(from: 0, to: count, by: stride) { grid[key(cx[index], cy[index]), default: []].append(index) }
        var touching = Array(repeating: false, count: count)
        var pairs: [(Int, Int, core: Bool)] = []
        for i in Swift.stride(from: 0, to: count, by: stride) {
            for dx in -1 ... 1 {
                for dy in -1 ... 1 {
                    guard let bucket = grid[key(cx[i] + dx, cy[i] + dy)] else { continue }
                    for j in bucket where j > i {
                        let lap = abs(arcs[i] - arcs[j])
                        guard min(lap, length - lap) > crossingAlong else { continue }
                        let gx = xs[j] - xs[i], gy = ys[j] - ys[i]
                        let squared = gx * gx + gy * gy
                        let reach = width[i] + width[j]
                        guard squared < reach * reach else { continue }
                        let distance = squared.squareRoot()
                        // Each road reaches out only with the wall facing
                        // the other, as `clearRails` measures: two legs of a
                        // hairpin side by side never overlap, a crossing does.
                        var core = distance < 1e-9
                        if !core {
                            let toward = SIMD2(gx, gy) / distance
                            let a = simd_dot(toward, samples[i].normal)
                            let b = -simd_dot(toward, samples[j].normal)
                            let wallI = a >= 0 ? left[i] : right[i]
                            let wallJ = b >= 0 ? left[j] : right[j]
                            let overlap = abs(a) * wallI + abs(b) * wallJ - distance
                            guard overlap > 0 else { continue }
                            // Centrelines all but meet: the heart of it.
                            core = distance < 0.5 * min(width[i], width[j])
                        }
                        touching[i] = true
                        touching[j] = true
                        pairs.append((i, j, core: core))
                    }
                }
            }
        }
        // Fill in the samples skipped between two that touch.
        for i in Swift.stride(from: 0, to: count, by: stride) where touching[i] {
            let next = i + stride
            guard next < count ? touching[next] : touching[0] else { continue }
            for k in 1 ..< stride where i + k < count { touching[i + k] = true }
        }
        guard !pairs.isEmpty else { return (height, []) }

        // Contiguous stretches of overlapping samples, wrapping the line.
        var run = Array(repeating: -1, count: count)
        var runs: [(first: Int, last: Int)] = []
        let gap = stride + 1
        if touching.allSatisfy({ $0 }) { return (height, []) }
        // Start just after an untouched sample so no run is split by the line.
        let origin = ((touching.lastIndex(of: false) ?? 0) + 1) % count
        var step = 0
        while step < count {
            let index = (origin + step) % count
            guard touching[index] else { step += 1; continue }
            var end = step
            var probe = step + 1
            while probe < count {
                if touching[(origin + probe) % count] {
                    end = probe
                    probe += 1
                } else if probe - end <= gap, probe < count {
                    probe += 1
                } else {
                    break
                }
            }
            let number = runs.count
            for s in step ... end { run[(origin + s) % count] = number }
            runs.append((first: index, last: (origin + end) % count))
            step = end + 1
        }

        // Stretches that overlap one another make one crossing.
        var parent = Array(runs.indices)
        func find(_ x: Int) -> Int {
            var x = x
            while parent[x] != x { parent[x] = parent[parent[x]]; x = parent[x] }
            return x
        }
        for pair in pairs {
            let a = find(run[pair.0]), b = find(run[pair.1])
            if a != b { parent[max(a, b)] = min(a, b) }
        }
        var groups: [Int: [Int]] = [:]
        for r in runs.indices { groups[find(r), default: []].append(r) }

        func samplesOf(_ r: Int) -> [Int] {
            let (first, last) = runs[r]
            let span = (last - first + count) % count
            return (0 ... span).map { (first + $0) % count }
        }
        // Free road before and after a stretch, up to the next overlap.
        func runUp(_ r: Int) -> Double {
            let (first, last) = runs[r]
            var back = 0.0, ahead = 0.0
            var i = first
            for _ in 0 ..< count {
                let previous = (i - 1 + count) % count
                if run[previous] >= 0, run[previous] != r { break }
                back += along(previous, i)
                i = previous
                if back > 4 * rampLength * Double(tierLimit) { break }
            }
            i = last
            for _ in 0 ..< count {
                let next = (i + 1) % count
                if run[next] >= 0, run[next] != r { break }
                ahead += along(i, next)
                i = next
                if ahead > 4 * rampLength * Double(tierLimit) { break }
            }
            return min(back, ahead)
        }

        var deck = height
        var crossings: [Crossing] = []
        var pairsByGroup: [Int: [(Int, Int, core: Bool)]] = [:]
        for pair in pairs { pairsByGroup[find(run[pair.0]), default: []].append(pair) }
        // Crossings in lap order of their first stretch: deterministic.
        let roots = groups.keys.filter { groups[$0]!.count > 1 }.sorted()
        for root in roots {
            let members = groups[root]!
            let authored = members.map { r -> Int in
                let own = samplesOf(r)
                let mean = own.reduce(0.0) { $0 + height[$1] } / Double(own.count)
                return Int((mean + 0.5).rounded(.down))
            }
            // Only stretches that actually overlap one another must part: a
            // road under two bridges side by side is not a three-way.
            var touches = Set<SIMD2<Int>>()
            for pair in pairsByGroup[root] ?? [] {
                let x = run[pair.0], y = run[pair.1]
                touches.insert(SIMD2(min(x, y), max(x, y)))
            }
            func touch(_ x: Int, _ y: Int) -> Bool { touches.contains(SIMD2(min(x, y), max(x, y))) }
            let clash = members.indices.contains { a in
                members.indices.contains { b in b > a && authored[a] == authored[b] && touch(members[a], members[b]) }
            }
            var tier = Dictionary(uniqueKeysWithValues: zip(members, authored))
            var problem: CrossingProblem?
            var restacked = false
            if clash {
                let room = Dictionary(uniqueKeysWithValues: members.map { ($0, runUp($0)) })
                let order = members.indices.sorted { a, b in
                    let ra = members[a], rb = members[b]
                    if authored[a] != authored[b] { return authored[a] < authored[b] }
                    if room[ra]! != room[rb]! { return room[ra]! < room[rb]! }
                    return lapStart(runs[ra].first, samples: samples) < lapStart(runs[rb].first, samples: samples)
                }
                // Bottom up, each takes the lowest level clear of everything
                // it overlaps that is already placed -- first never below
                // its authored level; if that overflows, from the ground up.
                func stack(floored: Bool) -> [Int: Int] {
                    var placed: [Int: Int] = [:]
                    for position in order {
                        let r = members[position]
                        var level = floored ? authored[position] : 0
                        while placed.contains(where: { touch($0.key, r) && $0.value == level }) { level += 1 }
                        placed[r] = level
                    }
                    return placed
                }
                var placed = stack(floored: true)
                if placed.values.max()! > tierLimit - 1 { placed = stack(floored: false) }
                if placed.values.max()! > tierLimit - 1 {
                    problem = .tooManyPasses
                    for (r, level) in placed { placed[r] = min(level, tierLimit - 1) }
                }
                for (position, r) in members.enumerated() where placed[r]! != authored[position] {
                    let level = placed[r]!
                    tier[r] = level
                    restacked = true
                    // Climb (or dip) to `level` before the stretch, hold it
                    // across, and come back after: `rampLength` per tier.
                    let own = samplesOf(r)
                    let start = samples[own.first!].arcLength
                    let span = along(own.first!, own.last!)
                    let rise = level > authored[position]
                    let ramp = rampLength * Double(rise ? level : max(1, authored[position] - level))
                    for index in 0 ..< count {
                        var d = samples[index].arcLength - start
                        d -= length * (d / length).rounded(.down)
                        let outside = d <= span ? 0 : min(d - span, length - d)
                        guard outside < ramp else { continue }
                        let blend = 1 - smoothstep(0, ramp, outside)
                        if rise {
                            let lift = Double(level) * blend
                            if lift > deck[index] { deck[index] = lift }
                        } else {
                            let dip = deck[index] + (Double(level) - deck[index]) * blend
                            if dip < deck[index] { deck[index] = dip }
                        }
                    }
                }
            }
            // Check the levels actually came apart over the overlap.
            if problem == nil {
                for pair in pairsByGroup[root] ?? [] {
                    let apart = abs(deck[pair.0] - deck[pair.1])
                    if apart < (pair.core ? 0.99 : 0.5) {
                        problem = .tooLittleRunUp
                        break
                    }
                }
            }
            let corePoints = (pairsByGroup[root] ?? []).filter(\.core).flatMap { [samples[$0.0].point, samples[$0.1].point] }
            let allPoints = corePoints.isEmpty
                ? (pairsByGroup[root] ?? []).flatMap { [samples[$0.0].point, samples[$0.1].point] }
                : corePoints
            let centre = allPoints.reduce(SIMD2<Double>.zero, +) / Double(max(1, allPoints.count))
            let passes = members.map {
                CrossingPass(first: runs[$0].first, last: runs[$0].last, tier: tier[$0]!, authored: authored[members.firstIndex(of: $0)!])
            }.sorted { ($0.tier, lapStart($0.first, samples: samples)) < ($1.tier, lapStart($1.first, samples: samples)) }
            crossings.append(Crossing(point: centre, passes: passes, problem: problem, restacked: restacked))
        }
        crossings.sort { lapStart($0.passes.map(\.first).min()!, samples: samples) < lapStart($1.passes.map(\.first).min()!, samples: samples) }
        return (deck, crossings)
    }

    private static func lapStart(_ index: Int, samples: [Sample]) -> Double {
        samples[index].arcLength
    }

    /// What the builder tells the pilot about the lap's crossings: why one
    /// is unsafe, or that bridges were stacked for them. Nil when there's
    /// nothing to say.
    public var crossingNotice: (text: String, unsafe: Bool)? {
        if unsafeCrossings.contains(where: { $0.problem == .tooManyPasses }) {
            return ("More than \(Self.tierLimit) roads cross at one spot (red ring) -- only \(Self.tierLimit) levels fit. Move one road clear.", true)
        }
        if !unsafeCrossings.isEmpty {
            return ("A bridge has no room to climb before a crossing (red ring) -- lengthen the road either side, or spread the crossings apart.", true)
        }
        let stacked = crossings.filter(\.restacked).count
        if stacked > 0 {
            return (stacked == 1
                ? "Bridges stacked automatically at a crossing: the road with the most run-up goes over the top."
                : "Bridges stacked automatically at \(stacked) crossings: the road with the most run-up goes over the top.", false)
        }
        return nil
    }
}
