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
        let indices = Array(stride(from: 0, to: track.samples.count, by: 4))
        let left = indices.map { track.railPoint(.left, index: $0) }
        let right = indices.map { track.railPoint(.right, index: $0) }
        let line = track.startLine
        Canvas { context, size in
            guard let fit = MapFit(points: left + right, size: size, inset: 4) else { return }
            var road = Path()
            road.addLines(left.map(fit.map))
            road.closeSubpath()
            road.addLines(right.map(fit.map))
            road.closeSubpath()
            context.fill(road, with: .color(.white.opacity(0.12)), style: FillStyle(eoFill: true))
            context.stroke(road, with: .color(tint.opacity(0.85)), lineWidth: 1)
            var start = Path()
            start.move(to: fit.map(line.0))
            start.addLine(to: fit.map(line.1))
            context.stroke(start, with: .color(.white), lineWidth: 3)
        }
        .accessibilityHidden(true)
    }
}
