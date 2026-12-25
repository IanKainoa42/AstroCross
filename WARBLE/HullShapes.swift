import WARBLECore
import CoreGraphics
import SwiftUI

extension HullOutline {
    /// Extrude the workshop outline above and below the nozzle plane.
    /// The deck covers the far walls, including on concave wing cutouts.
    func bankedPaths(_ bank: HullBank) -> (deck: CGPath, walls: CGPath) {
        let deck = CGMutablePath()
        let walls = CGMutablePath()
        func point(_ vertex: SIMD2<Double>, _ z: Double) -> CGPoint {
            let p = bank.project(vertex, z: z)
            return CGPoint(x: p.x, y: p.y)
        }
        // Taper the nose and wing tips while keeping the engines deep.
        func halfDepth(_ p: SIMD2<Double>) -> Double {
            let nose = max(0, p.y - 4) / 26
            let wing = max(0, abs(p.x) - 8) / 14
            return max(0.65, 4.4 - 3.7 * nose - 2.4 * wing)
        }
        let top = silhouette.map { point($0, halfDepth($0)) }
        let bottom = silhouette.map { point($0, -halfDepth($0)) }
        deck.addLines(between: top)
        deck.closeSubpath()
        for detail in details {
            deck.addLines(between: detail.points.map { point($0, halfDepth($0)) })
            if detail.closed { deck.closeSubpath() }
        }
        // Select front-facing quads by projected winding. The sign is
        // independent of the direction used to trace a custom outline.
        var area = 0.0
        for i in silhouette.indices {
            let a = silhouette[i], b = silhouette[(i + 1) % silhouette.count]
            area += a.x * b.y - a.y * b.x
        }
        for i in top.indices {
            let j = (i + 1) % top.count
            let edge = silhouette[j] - silhouette[i]
            let facing = edge.y * bank.uphill.x - edge.x * bank.uphill.y
            guard area * facing > 0 else { continue }
            walls.move(to: top[i])
            walls.addLine(to: top[j])
            walls.addLine(to: bottom[j])
            walls.addLine(to: bottom[i])
            walls.closeSubpath()
        }
        return (deck, walls)
    }

    /// Ship-frame path (+y is the nose), for SpriteKit. Details are appended as
    /// extra subpaths so one `SKShapeNode` strokes hull and canopy together.
    var cgPath: CGPath {
        let path = CGMutablePath()
        path.addLines(between: silhouette.map { CGPoint(x: $0.x, y: $0.y) })
        path.closeSubpath()
        for detail in details {
            path.addLines(between: detail.points.map { CGPoint(x: $0.x, y: $0.y) })
            if detail.closed { path.closeSubpath() }
        }
        return path
    }
}

/// A hull drawn the way the track draws it: tinted fill, white stroke, glow.
struct HullBadge: View {
    let hull: Hull
    var tint: Color = .cyan
    var glow = true

    var body: some View {
        Canvas { context, size in
            let envelope = HullOutline.envelope
            let spanX = envelope.maxX - envelope.minX
            let spanY = envelope.maxY - envelope.minY
            let scale = min(size.width / spanX, size.height / spanY) * 0.86
            let midX = (envelope.minX + envelope.maxX) / 2
            let midY = (envelope.minY + envelope.maxY) / 2
            func map(_ point: SIMD2<Double>) -> CGPoint {
                CGPoint(x: size.width / 2 + (point.x - midX) * scale,
                        y: size.height / 2 - (point.y - midY) * scale)
            }
            let outline = hull.spec.outline
            var body = Path()
            body.addLines(outline.silhouette.map(map))
            body.closeSubpath()
            if glow {
                context.addFilter(.shadow(color: tint.opacity(0.9), radius: max(6, scale * 2.2)))
            }
            context.fill(body, with: .color(tint))
            context.stroke(body, with: .color(.white), lineWidth: max(1, scale * 0.45))
            for detail in outline.details {
                var path = Path()
                path.addLines(detail.points.map(map))
                if detail.closed { path.closeSubpath() }
                context.stroke(path, with: .color(.white.opacity(0.9)), lineWidth: max(1, scale * 0.4))
            }
        }
        .accessibilityLabel("\(hull.spec.name) hull")
    }
}
