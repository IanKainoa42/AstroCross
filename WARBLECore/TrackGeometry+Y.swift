import Foundation
import simd

// Road 2 of a fork's Y: how it is laid, how it is matched to the main lap, and
// where it bridges. See `TrackBlueprint+Y.swift`.

extension TrackGeometry {
    /// Half the ground between the two roads' edges where a Y lets them out.
    static let forkGap = 0.25

    /// How one road bends through a Y: an arc aside and one straight again.
    /// `aside` is how far over it ends up, `run` how far on.
    static func yBend(halfWidth: Double) -> (radius: Double, sweep: Double, aside: Double, run: Double, length: Double) {
        let aside = halfWidth + forkGap, radius = aside * 2.5
        let sweep = acos(1 - aside / (2 * radius))
        return (radius, sweep, aside, 2 * radius * sin(sweep), 2 * radius * sweep)
    }

    /// Where every piece of a lap lets out once its flex straights close it.
    static func closedEnds(_ pieces: [TrackBlueprint.Piece]) -> [SIMD2<Double>]? {
        let probe = lay(pieces, flex: [0, 0])
        guard probe.flexDirections.count == 2 else { return nil }
        let first = probe.flexDirections[0], second = probe.flexDirections[1]
        let determinant = first.x * second.y - first.y * second.x
        guard abs(determinant) > 1e-3 else { return nil }
        let gap = -probe.end
        return lay(pieces, flex: [(gap.x * second.y - gap.y * second.x) / determinant, (first.x * gap.y - first.y * gap.x) / determinant]).ends.map(\.point)
    }

    /// What closes road 2's lap: the lengths road 1's lap gave its flex
    /// straights, and where its merge lets out.
    static func secondLoop(_ pieces: [TrackBlueprint.Piece], fork: ClosedRange<Int>) -> SecondLoop? {
        let probe = lay(pieces, flex: [0, 0])
        guard probe.flexDirections.count == 2 else { return nil }
        let first = probe.flexDirections[0], second = probe.flexDirections[1]
        let determinant = first.x * second.y - first.y * second.x
        guard abs(determinant) > 1e-3 else { return nil }
        let gap = -probe.end
        let flex = [(gap.x * second.y - gap.y * second.x) / determinant, (first.x * gap.y - first.y * gap.x) / determinant]
        guard flex.allSatisfy({ $0 > 0 }) else { return nil }
        let end = lay(pieces, flex: flex).ends[fork.upperBound]
        // Flex straights between the Ys are road 1's alone.
        var slot = -1
        let lengths = pieces.indices.compactMap { index -> Double? in
            guard pieces[index].shape.isFlex else { return nil }
            slot += 1
            return fork.contains(index) ? nil : flex[slot]
        }
        return SecondLoop(flex: lengths, end: end.point, heading: end.heading)
    }

    /// The shortest smooth run between two places, each with its own way to
    /// face: a turn, a straight, a turn. A part with no sweep is the straight.
    static func run(from a: SIMD2<Double>, heading: Double, to b: SIMD2<Double>, heading facing: Double, radius: Double) -> [(length: Double, sweep: Double)] {
        func centre(_ p: SIMD2<Double>, _ h: Double, _ turn: Double) -> SIMD2<Double> { p + SIMD2(-sin(h), cos(h)) * (radius * turn) }
        func sweep(_ from: Double, _ to: Double, _ turn: Double) -> Double {
            var angle = ((to - from) * turn).truncatingRemainder(dividingBy: 2 * .pi)
            if angle < 0 { angle += 2 * .pi }
            return angle > 2 * .pi - 1e-4 || angle < 1e-4 ? 0 : angle * turn
        }
        var best: (length: Double, parts: [(length: Double, sweep: Double)])?
        for out in [1.0, -1.0] {
            for back in [1.0, -1.0] {
                let from = centre(a, heading, out), to = centre(b, facing, back)
                let gap = to - from, reach = simd_length(gap)
                var bearing = atan2(gap.y, gap.x), length = reach
                if out != back {
                    guard reach >= 2 * radius else { continue }
                    bearing += out * asin(2 * radius / reach)
                    length = (reach * reach - 4 * radius * radius).squareRoot()
                } else if reach < 1e-6 {
                    bearing = heading
                }
                let first = sweep(heading, bearing, out), last = sweep(bearing, facing, back)
                let parts = [(length: abs(first) * radius, sweep: first), (length: length, sweep: 0.0), (length: abs(last) * radius, sweep: last)].filter { $0.length > 1e-4 }
                let total = parts.reduce(0) { $0 + $1.length }
                if best == nil || total < best!.length { best = (total, parts) }
            }
        }
        return best?.parts ?? []
    }

    /// Road 2 matched to the main lap. Outside the Ys the two laps are one
    /// road, sample for sample; through a Y they run abreast.
    static func secondRoad(_ road: TrackGeometry, fork: ClosedRange<Int>, second: ClosedRange<Int>, main: [Sample], pieceSamples: [Int], left: [Double], right: [Double], running: Double) -> ResolvedFork {
        let count = main.count, roadCount = road.samples.count
        func end(_ starts: [Int], _ piece: Int, _ total: Int) -> Int { piece + 1 < starts.count ? starts[piece + 1] : total }
        let split = pieceSamples[fork.lowerBound], merge = end(pieceSamples, fork.upperBound, count)
        let first = road.pieceSamples[second.lowerBound], last = end(road.pieceSamples, second.upperBound, roadCount)
        func arc(_ samples: [Sample], _ i: Int, _ total: Double) -> Double { i < samples.count ? samples[i].arcLength : total }
        let splitArc = main[split].arcLength, joinArc = arc(main, merge, running)
        let span = joinArc - splitArc
        let start = road.samples[first].arcLength, length = arc(road.samples, last, road.totalLength) - start

        var samples: [Sample] = (first ..< last).map { k in
            var sample = road.samples[k]
            sample.arcLength -= start
            return sample
        }
        // It ends on the main road itself.
        var close = main[merge % count]
        close.arcLength = length
        samples.append(close)
        let segments = zip(samples, samples.dropFirst()).map { $1.arcLength - $0.arcLength }
        var resolved = ResolvedFork(splitArc: splitArc, joinArc: joinArc, samples: samples, segmentLength: segments, totalLength: length,
                                    halfWidth: road.leftWidth[first], side: 1)
        resolved.roads = [road]
        resolved.first = first
        resolved.built = road.samples[road.pieceSamples[second.upperBound]].arcLength - start

        // Through each Y the same distance from its throat; evenly between.
        let inY = arc(main, end(pieceSamples, fork.lowerBound, count), running) - splitArc
        let outY = yBend(halfWidth: road.leftWidth[min(last, roadCount) - 1]).length
        let outMain = min(outY, span - inY), outRoad = min(outY, length - inY)
        let between = max(1e-9, length - inY - outRoad), betweenMain = max(1e-9, span - inY - outMain)
        resolved.into = samples.map { sample in
            let d = sample.arcLength
            if d <= inY { return d }
            if d >= length - outRoad { return min(span, span - (length - d) * (outMain / max(outRoad, 1e-9))) }
            return inY + (d - inY) / between * betweenMain
        }
        for k in 1 ..< samples.count { resolved.into[k] = max(resolved.into[k], resolved.into[k - 1] + 1e-9) }

        // Sample for sample.
        var k = 0
        resolved.roadIndex = (0 ..< count).map { i in
            if i < split { return i }
            if i >= merge { return min(roadCount - 1, last + i - merge) }
            let d = main[i].arcLength - splitArc
            while k + 1 < samples.count - 1, resolved.into[k + 1] <= d { k += 1 }
            return first + k
        }
        var i = split
        resolved.mainIndex = (0 ..< roadCount).map { k in
            if k < first { return min(count - 1, k) }
            if k >= last { return min(count - 1, merge + k - last) }
            while i + 1 < merge, main[i + 1].arcLength - splitArc <= resolved.into[k - first] { i += 1 }
            return i
        }
        part(&resolved, road: road, main: main, left: left, right: right, inY: inY, outY: outRoad)
        return resolved
    }

    /// Where road 2 is a road of its own, and where it bridges over another:
    /// by each road's real edges, side by side.
    private static func part(_ fork: inout ResolvedFork, road: TrackGeometry, main: [Sample], left: [Double], right: [Double], inY: Double, outY: Double) {
        let count = fork.samples.count
        func wide(_ k: Int) -> Int { min(road.samples.count - 1, fork.first + k) }
        /// How far two roads' edges overlap, each reaching out with the edge
        /// that faces the other.
        func overlap(_ a: Sample, _ aLeft: Double, _ aRight: Double, _ b: Sample, _ bLeft: Double, _ bRight: Double) -> Double {
            let gap = b.point - a.point, distance = simd_length(gap)
            // One on the other, a sample ahead or behind (the lap's line can
            // fall at the end of a Y): that is not a gap between them.
            guard distance > 0.5 * min(aLeft, aRight, bLeft, bRight) else { return aLeft + bLeft }
            let toward = gap / distance, x = simd_dot(toward, a.normal), y = -simd_dot(toward, b.normal)
            return abs(x) * (x >= 0 ? aLeft : aRight) + abs(y) * (y >= 0 ? bLeft : bRight) - distance
        }
        func abreast(_ k: Int) -> Double {
            let i = fork.mainIndex[wide(k)]
            return overlap(fork.samples[k], road.leftWidth[wide(k)], road.rightWidth[wide(k)], main[i], left[i], right[i])
        }
        fork.lift = [Double](repeating: 0, count: count)
        fork.over = [Int](repeating: -1, count: count)
        fork.blocked = [Bool](repeating: false, count: count)
        let half = fork.totalLength / 2
        guard let opens = (0 ..< count).first(where: { abreast($0) <= 0 }), let closes = (0 ..< count).last(where: { abreast($0) <= 0 }),
              fork.samples[opens].arcLength < half, fork.samples[closes].arcLength > half else {
            fork.mouthIn = half
            fork.mouthOut = half
            fork.blocked = fork.blocked.map { _ in true }
            fork.problem = "The two roads never part"
            return
        }
        fork.mouthIn = fork.samples[opens].arcLength
        fork.mouthOut = fork.samples[closes].arcLength

        // Every road it overlaps between its mouths.
        let step = 3
        var under = [Int](repeating: -1, count: count), along = [Bool](repeating: false, count: count)
        for k in stride(from: opens, through: closes, by: step) {
            var most = 0.02
            let on = fork.samples[k].arcLength
            for i in stride(from: 0, to: main.count, by: step) {
                // By a Y the other road is abreast, and its edge a little
                // ahead or behind leans across: that is the Y, not a crossing.
                let before = main[i].arcLength - fork.splitArc, after = fork.joinArc - main[i].arcLength
                if on < inY + 0.6, before > -0.6, abs(before - on) < 1.5 { continue }
                if fork.totalLength - on < outY + 0.6, after > -0.6, abs(after - fork.totalLength + on) < 1.5 { continue }
                let gap = main[i].point - fork.samples[k].point
                let reach = road.leftWidth[wide(k)] + road.rightWidth[wide(k)] + left[i] + right[i]
                guard abs(gap.x) < reach, abs(gap.y) < reach else { continue }
                let over = overlap(fork.samples[k], road.leftWidth[wide(k)], road.rightWidth[wide(k)], main[i], left[i], right[i])
                if over > most {
                    most = over
                    under[k] = i
                    along[k] = abs(simd_dot(fork.samples[k].tangent, main[i].tangent)) > 0.8
                }
            }
            for next in k ..< min(count, k + step) { under[next] = under[k]; along[next] = along[k] }
        }
        var runs: [ClosedRange<Int>] = []
        for k in opens ... closes where under[k] >= 0 {
            if let last = runs.last, k <= last.upperBound + 1 { runs[runs.count - 1] = last.lowerBound ... k } else { runs.append(k ... k) }
        }
        func here(_ k: Int) -> Double { fork.samples[k].arcLength }
        for run in runs {
            let beside = run.filter { along[$0] }
            let sideBySide = beside.isEmpty ? 0 : here(beside.last!) - here(beside.first!)
            let room = min(here(run.lowerBound) - fork.mouthIn, fork.mouthOut - here(run.upperBound))
            if sideBySide > 1.2 || room < forkRamp * 0.5 {
                for k in run { fork.blocked[k] = true }
                fork.problem = sideBySide > 1.2
                    ? "Road 2 lies along another road (red) · move it clear, or straight across"
                    : "Road 2 has no room to climb a bridge (red) · cross further from the Y"
            }
        }
        for k in opens ... closes {
            var best = 0.0
            for run in runs {
                let away = run.contains(k) ? 0 : min(abs(here(k) - here(run.lowerBound)), abs(here(k) - here(run.upperBound)))
                guard away < forkRamp else { continue }
                let t = 1 - away / forkRamp, rise = t * t * (3 - 2 * t)
                if rise > best { best = rise; fork.over[k] = under[min(run.upperBound, max(run.lowerBound, k))] }
            }
            let ease = min(1, max(0, min(here(k) - fork.mouthIn, fork.mouthOut - here(k)) / (forkRamp * 0.5)))
            fork.lift[k] = best * ease * ease * (3 - 2 * ease)
        }
        // Built past its own Y, the only way back is round in a loop.
        var turned = 0.0
        for (a, b) in zip(fork.samples, fork.samples.dropFirst()) where a.arcLength >= fork.built && b.arcLength <= fork.totalLength - outY {
            turned += abs(atan2(a.tangent.x * b.tangent.y - a.tangent.y * b.tangent.x, simd_dot(a.tangent, b.tangent)))
        }
        if turned > 1.35 * .pi {
            for k in 0 ..< count where here(k) >= fork.built && here(k) <= fork.totalLength - outY { fork.blocked[k] = true }
            fork.problem = "Road 2 has to loop to get back to its Y (red) · keep adding pieces, or move the joining Y further along"
            return
        }
        // Over itself it needs one of its own pieces up on a bridge.
        for a in stride(from: opens, through: closes, by: step * 2) {
            for b in stride(from: a, through: closes, by: step * 2) where here(b) - here(a) > 1.2 && road.tier(wide(a)) == road.tier(wide(b)) {
                let gap = fork.samples[b].point - fork.samples[a].point
                let reach = road.leftWidth[wide(a)] + road.rightWidth[wide(a)] + road.leftWidth[wide(b)] + road.rightWidth[wide(b)]
                guard abs(gap.x) < reach, abs(gap.y) < reach else { continue }
                if overlap(fork.samples[a], road.leftWidth[wide(a)], road.rightWidth[wide(a)], fork.samples[b], road.leftWidth[wide(b)], road.rightWidth[wide(b)]) > 0.05 {
                    for k in [a, b] { for n in max(0, k - step) ... min(count - 1, k + step) { fork.blocked[n] = true } }
                    fork.problem = "Road 2 crosses itself (red) · turn on Elevated Bridge for one of its pieces"
                }
            }
        }
    }
}

extension ResolvedFork {
    /// The second road's edges, point for point with `samples`.
    public func edges(main: TrackGeometry) -> (left: [SIMD2<Double>], right: [SIMD2<Double>]) {
        var span = joinArc - splitArc
        if span < 0 { span += main.totalLength }
        let widths = samples.indices.map { k -> (Double, Double) in
            if let road { let i = min(road.samples.count - 1, first + k); return (road.leftWidth[i], road.rightWidth[i]) }
            let i = main.sampleIndex(atArcLength: splitArc + into(at: samples[k].arcLength, span: span))
            return (main.leftWidth[i], main.rightWidth[i])
        }
        return (zip(samples, widths).map { $0.point + $0.normal * $1.0 }, zip(samples, widths).map { $0.point - $0.normal * $1.1 })
    }
}
