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
        pieceStarts: [(Double, Double)]
    ) -> [ResolvedFork] {
        guard !forks.isEmpty, !samples.isEmpty else { return [] }
        var resolved: [ResolvedFork] = []
        for fork in forks {
            guard let splitLaid = laidArc(fork.split), let joinLaid = laidArc(fork.join), !fork.alternate.isEmpty else { continue }
            let splitArc = splitLaid / laidLength * running
            let joinArc = joinLaid / laidLength * running
            let splitIndex = samples.firstIndex { $0.arcLength >= splitArc } ?? 0
            let start = samples[splitIndex]
            let heading = atan2(start.tangent.y, start.tangent.x)
            var open = layOpen(fork.alternate, from: start.point, heading: heading)
            guard open.count >= 2 else { continue }
            let aside = fork.separation
            if abs(aside) > 1e-6 {
                let normal = SIMD2(-start.tangent.y, start.tangent.x)
                open = open.map { $0 + normal * aside }
            }
            var branch: [Sample] = []
            var branchSegments: [Double] = []
            var arc = 0.0
            for index in 0 ..< open.count {
                let next = open[(index + 1) % open.count]
                let prev = open[(index - 1 + open.count) % open.count]
                var tangent = next - prev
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
            resolved.append(ResolvedFork(splitArc: splitArc, joinArc: joinArc, samples: branch, segmentLength: branchSegments, totalLength: arc))
        }
        return resolved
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
    func placement(of position: SIMD2<Double>, near hint: Int?, forkBranch: Int) -> Placement {
        guard forkBranch > 0, let fork = forks.first else {
            return placement(of: position, near: hint)
        }
        let main = placement(of: position, near: hint)
        let local = forkNearest(to: position, in: fork)
        let onAlternate = arcOnFork(main.progress * totalLength, fork: fork)
        guard onAlternate else { return main }
        let branchArc = local.progress * fork.totalLength
        let span = forkSpan(fork)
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

    private func forkNearest(to position: SIMD2<Double>, in fork: ResolvedFork) -> Placement {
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