import Foundation
import simd

extension TrackGeometry {
    static func resolveForks(
        _ forks: [TrackBlueprint.TrackFork],
        main samples: [Sample],
        segments: [Double],
        running: Double,
        laidArc: (TrackBlueprint.Spot) -> Double?,
        laidLength: Double,
        pieceStarts: [(Double, Double)],
        roadHalfWidth: Double = 0.5
    ) -> [ResolvedFork] {
        guard !forks.isEmpty, !samples.isEmpty else { return [] }
        var resolved: [ResolvedFork] = []
        for fork in forks.prefix(maximumSupportedForks) {
            guard let splitLaid = laidArc(fork.split), let joinLaid = laidArc(fork.join) else { continue }
            let drawn = (fork.path ?? []).prefix(TrackBlueprint.TrackFork.pathLimit).filter { $0.x.isFinite && $0.y.isFinite }
            guard !drawn.isEmpty || !fork.alternate.isEmpty else { continue }
            let splitArc = splitLaid / laidLength * running
            let joinArc = joinLaid / laidLength * running
            let splitIndex = samples.firstIndex { $0.arcLength >= splitArc } ?? 0
            let joinIndex = samples.firstIndex { $0.arcLength >= joinArc } ?? 0
            let start = samples[splitIndex]
            let joinPoint = samples[joinIndex].point
            var open: [SIMD2<Double>]
            var builtPoints = 0
            if !drawn.isEmpty {
                // A drawn side road: one smooth curve from the split through
                // the drawn points to the join, leaving and rejoining along
                // the main road so neither end has a corner.
                open = drawnFork(from: start, through: Array(drawn), to: samples[joinIndex])
            } else if fork.laid == true {
                // Built from pieces: laid exactly as built, then one closing
                // curve from where it ends onto the join, along the main road.
                let heading = atan2(start.tangent.y, start.tangent.x)
                open = layOpen(fork.alternate, from: start.point, heading: heading)
                guard open.count >= 2 else { continue }
                builtPoints = open.count
                let miss = samples[joinIndex].point - open[open.count - 1]
                if simd_length(miss) < Self.forkSnap {
                    // Built to land on the join (a Y's right arm): the little
                    // it misses by is spread along it. A closing curve that
                    // short turned its last step sideways.
                    let last = Double(open.count - 1)
                    open = open.enumerated().map { $0.element + miss * (Double($0.offset) / last) }
                } else {
                    open += closing(from: open, to: samples[joinIndex])
                }
            } else {
            let heading = atan2(start.tangent.y, start.tangent.x)
            open = layOpen(fork.alternate, from: start.point, heading: heading)
            guard open.count >= 2 else { continue }
            // The laid side road rarely ends on the join. It is turned and
            // scaled about the split so its end lands there, which keeps its
            // shape. Tacking the join on as one more point (as this did) left
            // a straight line doubling back to it: a kink no ship could turn
            // (Ian 2026-12-30, a custom oval: "getting stuck in the walls").
            let laidChord = open.last! - start.point, wantChord = joinPoint - start.point
            let laidReach = simd_length(laidChord), wantReach = simd_length(wantChord)
            if laidReach > 1e-6, wantReach > 1e-6 {
                let turn = atan2(wantChord.y, wantChord.x) - atan2(laidChord.y, laidChord.x)
                let c = cos(turn) * wantReach / laidReach, k = sin(turn) * wantReach / laidReach
                open = open.map { point in
                    let d = point - start.point
                    return start.point + SIMD2(d.x * c - d.y * k, d.x * k + d.y * c)
                }
            }
            open[open.count - 1] = joinPoint
            let aside = fork.separation
            let rawLength = zip(open, open.dropFirst()).reduce(0.0) { partial, pair in
                partial + simd_distance(pair.0, pair.1)
            }
            if rawLength > 1e-9 {
                let normal = SIMD2(-start.tangent.y, start.tangent.x)
                var walked = 0.0
                open = open.enumerated().map { index, point in
                    if index > 0 { walked += simd_distance(open[index - 1], open[index]) }
                    let t = min(1, max(0, walked / rawLength))
                    let easedAside = sin(.pi * t)
                    return point + normal * (aside * easedAside)
                }
                open[open.count - 1] = joinPoint
            }
            }
            guard open.count >= 2 else { continue }
            var branch: [Sample] = []
            var branchSegments: [Double] = []
            var arc = 0.0
            for index in 0 ..< open.count {
                let previous = open[max(0, index - 1)]
                let next = open[min(open.count - 1, index + 1)]
                var tangent = next - previous
                let length = simd_length(tangent)
                tangent = length > 1e-9 ? tangent / length : start.tangent
                branch.append(Sample(point: open[index], tangent: tangent, normal: SIMD2(-tangent.y, tangent.x), arcLength: arc))
                if index + 1 < open.count {
                    let segment = simd_distance(open[index], open[index + 1])
                    branchSegments.append(segment)
                    arc += segment
                }
            }
            guard arc > 0.05 else { continue }
            // The side it leaves by: where it stands a third of the way along.
            let probe = branch[branch.count / 3].point - start.point
            let lean = simd_dot(probe, start.normal)
            var road = ResolvedFork(splitArc: splitArc, joinArc: joinArc, samples: branch,
                                    segmentLength: branchSegments, totalLength: arc,
                                    halfWidth: fork.alternate.first?.halfWidth ?? roadHalfWidth,
                                    side: lean < 0 ? -1 : 1)
            if builtPoints > 0 { road.built = branch[min(branch.count - 1, builtPoints - 1)].arcLength }
            part(&road, from: samples, total: running, roadHalfWidth: roadHalfWidth)
            resolved.append(road)
        }
        return resolved
    }

    /// The curve that carries a piece-built side road from where its pieces
    /// end onto the join, arriving along the main road. Nothing when it
    /// already ends there.
    static func closing(from open: [SIMD2<Double>], to end: Sample) -> [SIMD2<Double>] {
        guard open.count >= 2, let a = open.last else { return [] }
        let b = end.point, reach = simd_distance(a, b)
        guard reach > 0.02 else { return [] }
        var leaving = a - open[open.count - 2]
        let length = simd_length(leaving)
        leaving = length > 1e-9 ? leaving / length : end.tangent
        let cuts = min(400, max(2, Int((reach / (controlSpacing / 2)).rounded(.up))))
        return (1 ... cuts).map { cut in
            let t = Double(cut) / Double(cuts), t2 = t * t, t3 = t2 * t
            let p0 = a * (2 * t3 - 3 * t2 + 1)
            let p1 = leaving * reach * (t3 - 2 * t2 + t)
            let p2 = b * (3 * t2 - 2 * t3)
            let p3 = end.tangent * reach * (t3 - t2)
            return cut == cuts ? b : p0 + p1 + p2 + p3
        }
    }

    /// How far the two roads must stand apart, middle to middle, to be two
    /// floors: in road half widths.
    /// A built side road that ends this close to its join is taken to end on it.
    static let forkSnap = 0.3
    static let forkApart = 2.1
    /// The run a side road takes to climb over a road it crosses.
    static let forkRamp = 1.2

    /// Where a side road is a road of its own, and where it must bridge: it
    /// leaves the main road's floor once the two stand a full road apart,
    /// and any road it meets after that it crosses on a bridge, since a ship
    /// on one cannot be on the other (Ian 2026-12-31: "when they go over
    /// each other, how are they supposed to bridge?").
    static func part(_ fork: inout ResolvedFork, from main: [Sample], total: Double, roadHalfWidth: Double) {
        let count = fork.samples.count
        let apart = roadHalfWidth * forkApart
        // The nearest main-road sample to each of its own.
        var gap = [Double](repeating: .greatestFiniteMagnitude, count: count)
        var nearest = [Int](repeating: -1, count: count)
        for k in 0 ..< count {
            let p = fork.samples[k].point
            var j = 0
            while j < main.count {
                let d = simd_distance_squared(p, main[j].point)
                if d < gap[k] { gap[k] = d; nearest[k] = j }
                j += 2
            }
            gap[k] = gap[k].squareRoot()
        }
        guard let first = gap.firstIndex(where: { $0 > apart }), let last = gap.lastIndex(where: { $0 > apart }), last > first else {
            // It never gets clear: one floor all the way.
            fork.mouthIn = fork.totalLength
            fork.mouthOut = fork.totalLength
            fork.lift = [Double](repeating: 0, count: count)
            fork.over = [Int](repeating: -1, count: count)
            return
        }
        fork.mouthIn = fork.samples[first].arcLength
        fork.mouthOut = fork.samples[last].arcLength
        var lift = [Double](repeating: 0, count: count), over = [Int](repeating: -1, count: count)
        let crossing = (first ... last).filter { gap[$0] <= apart }
        for k in first ... last {
            let here = fork.samples[k].arcLength
            var best = 0.0
            for c in crossing {
                let along = abs(fork.samples[c].arcLength - here)
                guard along < forkRamp else { continue }
                let t = 1 - along / forkRamp, rise = t * t * (3 - 2 * t)
                if rise > best { best = rise; over[k] = nearest[c] }
            }
            // Level across the road itself, and down to the floor by the mouths.
            if gap[k] <= apart { best = 1 }
            let room = min(here - fork.mouthIn, fork.mouthOut - here) / (forkRamp * 0.5)
            let ease = min(1, max(0, room))
            lift[k] = best * ease * ease * (3 - 2 * ease)
        }
        fork.lift = lift
        fork.over = over

        // Its place on the lap. By the mouths, the main road's own figure at
        // the nearest point of its stretch; between them, evenly.
        var span = fork.joinArc - fork.splitArc
        if span < 0 { span += total }
        func along(_ j: Int) -> Double {
            var d = main[j].arcLength - fork.splitArc
            if d < -1e-9 { d += total }
            return d
        }
        func beside(_ k: Int, from low: Double, to high: Double) -> Double {
            let p = fork.samples[k].point
            var best = low, bestGap = Double.greatestFiniteMagnitude
            for j in main.indices {
                let d = along(j)
                guard d >= low, d <= high else { continue }
                let g = simd_distance_squared(p, main[j].point)
                if g < bestGap { bestGap = g; best = d }
            }
            return best
        }
        let inReach = min(span * 0.45, fork.mouthIn * 1.5 + 0.5)
        let outReach = min(span * 0.45, (fork.totalLength - fork.mouthOut) * 1.5 + 0.5)
        var into = [Double](repeating: 0, count: count)
        for k in 0 ... first { into[k] = beside(k, from: 0, to: inReach) }
        for k in last ..< count { into[k] = beside(k, from: span - outReach, to: span) }
        let a = into[first], b = max(into[last], a + 1e-6)
        let run = max(1e-9, fork.mouthOut - fork.mouthIn)
        for k in first ... last { into[k] = a + (b - a) * (fork.samples[k].arcLength - fork.mouthIn) / run }
        into[0] = 0
        into[count - 1] = span
        // Always onward.
        for k in 1 ..< count { into[k] = min(span, max(into[k], into[k - 1] + 1e-7)) }
        fork.into = into
    }

    /// One smooth curve from `start` through the drawn points to `end`: a
    /// cubic through every point, its pull at each no longer than the
    /// shorter gap beside it (so unevenly spaced points do not wobble), and
    /// both ends running along the main road's own direction.
    static func drawnFork(from start: Sample, through drawn: [SIMD2<Double>], to end: Sample) -> [SIMD2<Double>] {
        let control = [start.point] + drawn + [end.point]
        let last = control.count - 1
        let pulls: [SIMD2<Double>] = control.indices.map { k in
            if k == 0 { return start.tangent * simd_distance(control[1], control[0]) }
            if k == last { return end.tangent * simd_distance(control[last], control[last - 1]) }
            let through = control[k + 1] - control[k - 1], length = simd_length(through)
            guard length > 1e-9 else { return .zero }
            return through / length * min(simd_distance(control[k], control[k - 1]), simd_distance(control[k + 1], control[k]))
        }
        var points = [start.point]
        for k in 0 ..< last {
            let a = control[k], b = control[k + 1]
            let cuts = min(200, max(2, Int((simd_distance(a, b) / (controlSpacing / 2)).rounded(.up))))
            for cut in 1 ... cuts {
                let t = Double(cut) / Double(cuts), t2 = t * t, t3 = t2 * t
                let p0 = a * (2 * t3 - 3 * t2 + 1)
                let p1 = pulls[k] * (t3 - 2 * t2 + t)
                let p2 = b * (3 * t2 - 2 * t3)
                let p3 = pulls[k + 1] * (t3 - t2)
                points.append(p0 + p1 + p2 + p3)
            }
            guard points.count < forkAlternatePointLimit else { break }
        }
        points[points.count - 1] = end.point
        return points
    }

    /// Turtle-walk pieces from a start pose without closing the loop.
    static func layOpen(_ pieces: [TrackBlueprint.Piece], from origin: SIMD2<Double>, heading startHeading: Double) -> [SIMD2<Double>] {
        guard reasonablePieceRun(pieces) else { return [origin] }
        var points: [SIMD2<Double>] = [origin]
        var position = origin
        var heading = startHeading
        for piece in pieces {
            guard points.count < forkAlternatePointLimit else { break }
            switch piece.shape {
            case let .straight(len):
                let length = len
                let direction = SIMD2(cos(heading), sin(heading))
                let cuts = min(max(1, Int((length / controlSpacing).rounded(.up))), forkAlternatePointLimit - points.count)
                for cut in 1 ... cuts {
                    points.append(position + direction * (length * Double(cut) / Double(cuts)))
                }
                position += direction * length
            case .flex:
                let length = piece.halfWidth * 2
                let direction = SIMD2(cos(heading), sin(heading))
                points.append(position + direction * length)
                position += direction * length
            case let .arc(radius, degrees):
                let sweep = degrees * .pi / 180
                let length = abs(sweep) * radius
                let turn: Double = sweep >= 0 ? 1 : -1
                let centre = position + SIMD2(-sin(heading), cos(heading)) * (radius * turn)
                let cuts = min(max(1, Int((length / controlSpacing).rounded(.up))), forkAlternatePointLimit - points.count)
                for cut in 1 ... cuts {
                    let angle = heading + sweep * Double(cut) / Double(cuts)
                    points.append(centre + SIMD2(sin(angle), -cos(angle)) * (radius * turn))
                }
                heading += sweep
                position = centre + SIMD2(sin(heading), -cos(heading)) * (radius * turn)
            case .hairpin, .bankTurn, .split, .merge:
                return points
            }
        }
        return points
    }

    /// Placement on the main loop or a fork's alternate when `forkBranch` is 1.
    public func placement(of position: SIMD2<Double>, near hint: Int?, forkBranch: Int, window: Int = TrackGeometry.placementWindow) -> Placement {
        guard forkBranch > 0, let fork = forks.first else {
            return placement(of: position, near: hint, window: window)
        }
        let span = forkSpan(fork)
        if let road = fork.road {
            var on = road.placement(of: position, near: hint.flatMap { fork.roadIndex.indices.contains($0) ? fork.roadIndex[$0] : nil }, window: window)
            on.progress = fork.mainProgress(on.progress, main: totalLength, road: road)
            on.sampleIndex = fork.mainIndex[on.sampleIndex]
            return on
        }
        // Follow the ship along the side road. The nearest stretch of the
        // whole side road, with no memory, snapped a ship onto another leg
        // wherever the road bends back near itself: its lap went backwards
        // and it was held by a wall that was not beside it (Ian 2026-12-30:
        // "getting stuck in the walls", on a custom track's fork).
        var around: Double?
        if let hint, span > 1e-9, samples.indices.contains(hint) {
            var into = samples[hint].arcLength - fork.splitArc
            if into < -totalLength / 2 { into += totalLength }
            around = fork.arc(atInto: min(span, max(0, into)), span: span)
        }
        var local = forkNearest(to: position, in: fork, around: around)
        // A stale hint: nowhere near that stretch, or off the end of it, so
        // look along all of it.
        if let around, simd_distance(local.closest, position) > fork.halfWidth * 2
            || abs(local.progress * fork.totalLength - around) > Self.forkFollow * 0.9 {
            local = forkNearest(to: position, in: fork)
        }
        let branchArc = local.progress * fork.totalLength
        let unifiedArc = fork.splitArc + fork.into(at: branchArc, span: span)
        let unified = unifiedArc / totalLength
        // Feature arrays (`leftWidth`, `bermBank`, …) follow the main loop index;
        // never return the alternate polyline's local index.
        let mainIndex = sampleIndex(atArcLength: unifiedArc)
        return Placement(
            closest: local.closest,
            tangent: local.tangent,
            normal: local.normal,
            offset: local.offset,
            progress: unified.truncatingRemainder(dividingBy: 1),
            sampleIndex: mainIndex,
            t: local.t
        )
    }

    /// The centerline sample for the selected route at a unified lap arc.
    /// Main-loop feature arrays remain keyed by the returned sample's main
    /// sample index; the point and tangent come from the bypass while aboard it.
    public func routeSample(atArcLength arc: Double, forkBranch: Int) -> Sample {
        guard forkBranch > 0, let fork = forks.first, fork.totalLength > 1e-9 else {
            return samples[sampleIndex(atArcLength: arc)]
        }
        let span = forkSpan(fork)
        let wrapped = arc.truncatingRemainder(dividingBy: totalLength)
        let here = wrapped < 0 ? wrapped + totalLength : wrapped
        let distanceIntoFork: Double
        if span > 0, arcOnFork(here, fork: fork) {
            var delta = here - fork.splitArc
            if delta < 0 { delta += totalLength }
            distanceIntoFork = min(fork.totalLength, max(0, fork.arc(atInto: delta, span: span)))
        } else {
            return samples[sampleIndex(atArcLength: here)]
        }
        let index = fork.samples.lastIndex { $0.arcLength <= distanceIntoFork } ?? 0
        guard index + 1 < fork.samples.count else { return fork.samples[index] }
        let edge = fork.segmentLength[index]
        let t = edge > 1e-9 ? (distanceIntoFork - fork.samples[index].arcLength) / edge : 0
        let a = fork.samples[index]
        let b = fork.samples[index + 1]
        var tangent = simd_mix(a.tangent, b.tangent, SIMD2(repeating: t))
        let tangentLength = simd_length(tangent)
        tangent = tangentLength > 1e-9 ? tangent / tangentLength : a.tangent
        return Sample(point: simd_mix(a.point, b.point, SIMD2(repeating: t)), tangent: tangent,
                      normal: SIMD2(-tangent.y, tangent.x), arcLength: here)
    }

    /// Where a piece-built side road should rejoin: the spot on the main
    /// road, ahead of the split, nearest to where its pieces end.
    public func forkJoin(for pieces: [TrackBlueprint.Piece], from split: TrackBlueprint.Spot) -> (spot: TrackBlueprint.Spot, gap: Double)? {
        guard let laidSplit = arcLength(of: split) else { return nil }
        let start = samples[sampleIndex(atArcLength: laidSplit)]
        let open = Self.layOpen(pieces, from: start.point, heading: atan2(start.tangent.y, start.tangent.x))
        guard open.count >= 2, let end = open.last else { return nil }
        // How far off the main road it ends, then a spot far enough on past
        // that for the run back to be a gentle merge and not a hook.
        func nearest(to target: SIMD2<Double>) -> (arc: Double, gap: Double)? {
            var best: (arc: Double, gap: Double)?
            for sample in samples {
                var ahead = sample.arcLength - start.arcLength
                if ahead < 0 { ahead += totalLength }
                guard ahead >= 0.8, ahead <= totalLength * 0.9 else { continue }
                let gap = simd_distance(sample.point, target)
                if best == nil || gap < best!.gap { best = (sample.arcLength, gap) }
            }
            return best
        }
        guard let off = nearest(to: end) else { return nil }
        var heading = end - open[open.count - 2]
        let length = simd_length(heading)
        heading = length > 1e-9 ? heading / length : start.tangent
        let onward = nearest(to: end + heading * max(0.6, off.gap * 2.5)) ?? off
        let best: (arc: Double, gap: Double)? = (onward.arc, off.gap)
        guard let best else { return nil }
        return (spot(atArcLength: best.arc), best.gap)
    }

    /// The side road's own arc for a spot on the unified lap, or nil off it.
    public func forkArc(atSample index: Int) -> Double? {
        guard samples.indices.contains(index) else { return nil }
        return forkArc(atLapArc: samples[index].arcLength)
    }

    public func forkArc(atLapArc arc: Double) -> Double? {
        guard let fork = forks.first else { return nil }
        let span = forkSpan(fork)
        var into = arc.truncatingRemainder(dividingBy: totalLength) - fork.splitArc
        if into < 0 { into += totalLength }
        guard span > 1e-9, into <= span else { return nil }
        return fork.arc(atInto: into, span: span)
    }

    /// How far the side road has climbed (0...1) at its own arc, and the
    /// main-road sample it is bridging there (-1 for none).
    public func forkLift(at arc: Double) -> (lift: Double, over: Int) {
        guard let fork = forks.first, fork.lift.count == fork.samples.count, fork.samples.count > 1 else { return (0, -1) }
        let k = min(fork.samples.count - 2, fork.samples.lastIndex { $0.arcLength <= arc } ?? 0)
        let edge = fork.segmentLength[k]
        let t = edge > 1e-9 ? min(1, max(0, (arc - fork.samples[k].arcLength) / edge)) : 0
        let over = fork.over[k] >= 0 ? fork.over[k] : fork.over[k + 1]
        return (fork.lift[k] * (1 - t) + fork.lift[k + 1] * t, over)
    }

    /// Two ships can touch: the same level, and not one on the side road
    /// while it is a road of its own and the other off it.
    public func sameFloor(_ a: Int, branch branchA: Int, _ b: Int, branch branchB: Int) -> Bool {
        guard sameLevel(a, b) else { return false }
        guard let fork = forks.first else { return true }
        func own(_ index: Int, _ branch: Int) -> Bool {
            guard branch > 0, let arc = forkArc(atSample: index) else { return false }
            return fork.apart(at: arc)
        }
        return own(a, branchA) == own(b, branchB)
    }

    private func forkSpan(_ fork: ResolvedFork) -> Double {
        var span = fork.joinArc - fork.splitArc
        if span < 0 { span += totalLength }
        return span
    }

    private func arcOnFork(_ arc: Double, fork: ResolvedFork) -> Bool {
        let wrapped = arc.truncatingRemainder(dividingBy: totalLength)
        let here = wrapped < 0 ? wrapped + totalLength : wrapped
        let a = fork.splitArc
        let b = fork.joinArc
        if a <= b { return here >= a && here <= b }
        return here >= a || here <= b
    }

    /// How far along the side road from where the ship was it may be found.
    static let forkFollow = 0.9

    private func forkNearest(to position: SIMD2<Double>, in fork: ResolvedFork, around: Double? = nil) -> Placement {
        let samples = fork.samples
        let count = samples.count
        guard count > 1 else {
            return Placement(closest: samples[0].point, tangent: samples[0].tangent, normal: samples[0].normal,
                             offset: 0, progress: 0, sampleIndex: 0, t: 0)
        }
        var bestIndex = 0
        var bestT = 0.0
        var bestClosest = samples[0].point
        var bestDistanceSquared = Double.greatestFiniteMagnitude
        for index in 0 ..< count - 1 {
            if let around, samples[index + 1].arcLength < around - Self.forkFollow || samples[index].arcLength > around + Self.forkFollow { continue }
            let start = samples[index].point
            let edge = samples[index + 1].point - start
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
        let end = samples[bestIndex + 1]
        var tangent = simd_mix(start.tangent, end.tangent, SIMD2(repeating: bestT))
        let tangentLength = simd_length(tangent)
        tangent = tangentLength > 1e-9 ? tangent / tangentLength : start.tangent
        let normal = SIMD2(-tangent.y, tangent.x)
        let arc = start.arcLength + fork.segmentLength[bestIndex] * bestT
        return Placement(
            closest: bestClosest,
            tangent: tangent,
            normal: normal,
            offset: simd_dot(position - bestClosest, normal),
            progress: fork.totalLength > 0 ? arc / fork.totalLength : 0,
            sampleIndex: bestIndex,
            t: bestT
        )
    }
}
