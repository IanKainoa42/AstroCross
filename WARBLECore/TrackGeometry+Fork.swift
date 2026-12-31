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
            if !drawn.isEmpty {
                // A drawn side road: one smooth curve from the split through
                // the drawn points to the join, leaving and rejoining along
                // the main road so neither end has a corner.
                open = drawnFork(from: start, through: Array(drawn), to: samples[joinIndex])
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
            resolved.append(ResolvedFork(splitArc: splitArc, joinArc: joinArc, samples: branch,
                                         segmentLength: branchSegments, totalLength: arc,
                                         halfWidth: fork.alternate.first?.halfWidth ?? roadHalfWidth,
                                         side: lean < 0 ? -1 : 1))
        }
        return resolved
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
    private static func layOpen(_ pieces: [TrackBlueprint.Piece], from origin: SIMD2<Double>, heading startHeading: Double) -> [SIMD2<Double>] {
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
            case .hairpin, .bankTurn:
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
        // Follow the ship along the side road. The nearest stretch of the
        // whole side road, with no memory, snapped a ship onto another leg
        // wherever the road bends back near itself: its lap went backwards
        // and it was held by a wall that was not beside it (Ian 2026-12-30:
        // "getting stuck in the walls", on a custom track's fork).
        var around: Double?
        if let hint, span > 1e-9, samples.indices.contains(hint) {
            var into = samples[hint].arcLength - fork.splitArc
            if into < -totalLength / 2 { into += totalLength }
            around = min(1, max(0, into / span)) * fork.totalLength
        }
        var local = forkNearest(to: position, in: fork, around: around)
        // A stale hint: nowhere near that stretch, or off the end of it, so
        // look along all of it.
        if let around, simd_distance(local.closest, position) > fork.halfWidth * 2
            || abs(local.progress * fork.totalLength - around) > Self.forkFollow * 0.9 {
            local = forkNearest(to: position, in: fork)
        }
        let branchArc = local.progress * fork.totalLength
        let unifiedArc = fork.splitArc + (branchArc / fork.totalLength) * span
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
            distanceIntoFork = min(fork.totalLength, max(0, delta / span * fork.totalLength))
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
