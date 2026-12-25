import WARBLECore
import SwiftUI
import simd


/// Fits world points into a view, y up.
struct MapFit {
    let centre: SIMD2<Double>
    let scale: Double
    let size: CGSize

    init?(points: [SIMD2<Double>], size: CGSize, inset: CGFloat) {
        guard let first = points.first, size.width > inset * 2, size.height > inset * 2 else { return nil }
        var low = first
        var high = first
        for point in points {
            low = simd_min(low, point)
            high = simd_max(high, point)
        }
        let span = high - low
        centre = (low + high) / 2
        scale = min(
            Double(size.width - inset * 2) / max(span.x, 1e-6),
            Double(size.height - inset * 2) / max(span.y, 1e-6)
        )
        self.size = size
    }

    func map(_ point: SIMD2<Double>) -> CGPoint {
        CGPoint(
            x: size.width / 2 + CGFloat((point.x - centre.x) * scale),
            y: size.height / 2 - CGFloat((point.y - centre.y) * scale)
        )
    }
}

/// A track from above, rails and all, for the picker.
struct TrackOutlineView: View {
    let track: TrackGeometry
    var tint: Color = .cyan

    var body: some View {
        let count = track.samples.count
        let indices = Array(stride(from: 0, to: count, by: 4))
        let left = indices.map { track.railPoint(.left, index: $0) }
        let right = indices.map { track.railPoint(.right, index: $0) }
        let line = track.startLine
        let runs = track.levelRuns(indices, length: 6)
        Canvas { context, size in
            guard let fit = MapFit(points: left + right, size: size, inset: 4) else { return }
            let leftRail = left.map(fit.map)
            let rightRail = right.map(fit.map)
            // The ground and everything on it first, then the decks, so a
            // bridge covers the road it crosses -- berms and all.
            for level in 0 ... track.topTier {
                let raised = level > 0
                // One fill per level, so the seams between runs don't
                // half-clear and leave a hairline of what's beneath.
                var tarmac = Path()
                for run in runs where run.level == level {
                    tarmac.addLines(run.slots.map { leftRail[$0] } + run.slots.reversed().map { rightRail[$0] })
                    tarmac.closeSubpath()
                }
                if raised {
                    context.blendMode = .clear
                    context.fill(tarmac, with: .color(.black))
                    context.blendMode = .normal
                }
                context.fill(tarmac, with: .color(.white.opacity(0.12)))
                for run in runs where run.level == level {
                    var rails = Path()
                    rails.addLines(run.slots.map { leftRail[$0] })
                    rails.move(to: rightRail[run.slots[0]])
                    rails.addLines(run.slots.map { rightRail[$0] })
                    context.stroke(rails, with: .color(tint.opacity(0.85)), lineWidth: 1)
                }
                // Outside wall berms in neon violet.
                for side in RailSide.allCases {
                    let berm = track.bermLine(side, indices: indices, rail: side == .left ? leftRail : rightRail, level: level)
                    context.stroke(berm, with: .color(Color(red: 0.82, green: 0.35, blue: 1.0).opacity(0.95)), lineWidth: 2.5)
                }
                // Center berm ridges along inside lines.
                for lane in track.insideLanes.indices {
                    for i in stride(from: 0, to: count, by: 4) where track.tier(i) == level {
                        let next = (i + 4) % count
                        // Both ends on the rut: past its end the offset is back at 0.
                        if track.drawsInsideBermSegment(lane: lane, from: i, to: next) {
                            var centerPath = Path()
                            centerPath.move(to: fit.map(track.insideBermPoint(lane: lane, at: i)))
                            centerPath.addLine(to: fit.map(track.insideBermPoint(lane: lane, at: next)))
                            context.stroke(centerPath, with: .color(Color(red: 0.35, green: 0.85, blue: 1.0).opacity(0.85)), lineWidth: 1.8)
                        }
                    }
                }
            }
            // Islands, solid and rounded at both ends.
            for block in track.blocks {
                var spine = Path()
                spine.addLines(block.spine.map { fit.map($0) })
                context.stroke(spine, with: .color(Color(red: 0.78, green: 0.74, blue: 0.68)), style: StrokeStyle(lineWidth: max(2, CGFloat(block.radius * 2 * fit.scale)), lineCap: .round, lineJoin: .round))
            }
            for index in track.blueprint.islands.indices where track.blueprint.islands[index].isSpine {
                guard let poly = track.centreSpinePolyline(islandIndex: index), poly.points.count >= 2 else { continue }
                var path = Path()
                path.addLines(poly.points.map { fit.map($0) })
                let face = max(2, CGFloat(poly.grindHalf * 2.8 * fit.scale))
                let grind = max(1, CGFloat(poly.grindHalf * 0.55 * fit.scale))
                context.stroke(path, with: .color(Color(red: 0.45, green: 1.0, blue: 0.75).opacity(0.85)), style: StrokeStyle(lineWidth: face, lineCap: .round, lineJoin: .round))
                context.stroke(path, with: .color(.white.opacity(0.8)), style: StrokeStyle(lineWidth: grind, lineCap: .round, lineJoin: .round))
            }

            var start = Path()
            start.move(to: fit.map(line.0))
            start.addLine(to: fit.map(line.1))
            context.stroke(start, with: .color(.white), lineWidth: 3)
        }
        .accessibilityHidden(true)
    }
}

extension TrackGeometry {
    /// `indices` cut into runs of at most `length`, never across the edge of
    /// a bridge deck, so each run is wholly on one level (`tier`). Each run
    /// carries the slot after it, so neighbours meet.
    func levelRuns(_ indices: [Int], length: Int) -> [(level: Int, slots: [Int])] {
        let count = indices.count
        guard count > 1 else { return [] }
        var runs: [(level: Int, slots: [Int])] = []
        var start = 0
        for slot in 1 ... count
        where slot == count || slot - start == length || tier(indices[slot]) != tier(indices[slot - 1]) {
            runs.append((tier(indices[start]), (start ... slot).map { $0 % count }))
            start = slot
        }
        return runs
    }

    /// A rail's painted berms on one level of the track, through `rail`
    /// (that rail's points at `indices`, already on screen).
    func bermLine(_ side: RailSide, indices: [Int], rail: [CGPoint], level: Int) -> Path {
        var path = Path()
        var drawing = false
        for slot in indices.indices {
            let next = (slot + 1) % indices.count
            guard isBermed(side, at: indices[slot]), isBermed(side, at: indices[next]),
                  tier(indices[slot]) == level else {
                drawing = false
                continue
            }
            if !drawing { path.move(to: rail[slot]) }
            path.addLine(to: rail[next])
            drawing = true
        }
        return path
    }
}
