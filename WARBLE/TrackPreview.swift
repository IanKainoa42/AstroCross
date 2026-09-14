import WARBLECore
import SwiftUI
import simd

extension ShipPalette {
    static func color(_ car: Int) -> Color {
        let c = rgb[car % rgb.count]
        return Color(red: c.red, green: c.green, blue: c.blue)
    }
}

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
        // The road in short runs, ground first, so a bridge deck is drawn
        // over the road it crosses instead of cancelling it out.
        let runs = stride(from: 0, to: indices.count, by: 6).map { start in
            (start ... min(indices.count, start + 6)).map { $0 % indices.count }
        }
        let ordered = runs.filter { !track.isRaised(indices[$0[$0.count / 2]]) } + runs.filter { track.isRaised(indices[$0[$0.count / 2]]) }
        Canvas { context, size in
            guard let fit = MapFit(points: left + right, size: size, inset: 4) else { return }
            for run in ordered {
                var tarmac = Path()
                tarmac.addLines(run.map { fit.map(left[$0]) } + run.reversed().map { fit.map(right[$0]) })
                tarmac.closeSubpath()
                if track.isRaised(indices[run[run.count / 2]]) {
                    context.blendMode = .clear
                    context.fill(tarmac, with: .color(.black))
                    context.blendMode = .normal
                }
                context.fill(tarmac, with: .color(.white.opacity(0.12)))
                var rails = Path()
                rails.addLines(run.map { fit.map(left[$0]) })
                rails.move(to: fit.map(right[run[0]]))
                rails.addLines(run.map { fit.map(right[$0]) })
                context.stroke(rails, with: .color(tint.opacity(0.85)), lineWidth: 1)
            }
            var start = Path()
            start.move(to: fit.map(line.0))
            start.addLine(to: fit.map(line.1))
            context.stroke(start, with: .color(.white), lineWidth: 3)
        }
        .accessibilityHidden(true)
    }
}
