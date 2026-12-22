import WARBLECore
import SpriteKit
import UIKit
import simd

extension TrackScene {
    /// One shape node's path and paint, as a value a bake can carry off
    /// the main thread while the scene moves on.
    struct Brush: @unchecked Sendable {
        let path: CGPath
        let fill: CGColor?
        let stroke: CGColor?
        let lineWidth: CGFloat
        let lineCap: CGLineCap
        let lineJoin: CGLineJoin
    }

    /// Every chunk's still paint is on the glass: nothing waiting to bake.
    var paintReady: Bool {
        isBuilt && chunks.allSatisfy { $0.paintings.allSatisfy(\.painted) }
    }

    /// Sends every painting whose paths changed since it was last drawn
    /// off to be stroked, a few a frame, and hangs each one on its sprite
    /// as it comes back. Paintings never yet baked go first, the rest in
    /// turn from `bakeCursor`.
    func bakePaintings() {
        guard !chunks.isEmpty else { return }
        var due: [(chunk: Int, painting: Chunk.Painting)] = []
        for (index, chunk) in chunks.enumerated() {
            for painting in chunk.paintings where painting.dirty && !painting.baking && painting.sprite.texture == nil {
                due.append((index, painting))
            }
        }
        for step in chunks.indices {
            let index = (bakeCursor + step) % chunks.count
            for painting in chunks[index].paintings where painting.dirty && !painting.baking && painting.sprite.texture != nil {
                due.append((index, painting))
            }
        }
        let scale = displayScale
        let budget = TrackReveal.paintBudget(
            initialLayers: chunks.count * chunks[0].paintings.count, coverUp: coverUp
        )
        for (index, painting) in due.prefix(budget) {
            bake(painting, scale: scale)
            bakeCursor = (index + 1) % chunks.count
        }
    }

    /// The frame is the paths' bounds plus their line width, so round caps
    /// and joins fit; the bitmap is at the glass's pixel density and the
    /// sprite is sized in points, so the paint sits exactly where the
    /// shapes were.
    func bake(_ painting: Chunk.Painting, scale: CGFloat) {
        painting.dirty = false
        let sprite = painting.sprite
        var frame = CGRect.null
        let wall = painting.bermWall
        if let wall { frame = frame.union(wall.bounds) }
        let brushes: [Brush] = painting.nodes.compactMap { node in
            guard let path = node.path, !path.isEmpty else { return nil }
            let fill = node.fillColor.cgColor
            let stroke = node.strokeColor.cgColor
            let brush = Brush(
                path: path,
                fill: fill.alpha > 0 ? fill : nil,
                stroke: stroke.alpha > 0 && node.lineWidth > 0 ? stroke : nil,
                lineWidth: node.lineWidth, lineCap: node.lineCap, lineJoin: node.lineJoin
            )
            guard brush.fill != nil || brush.stroke != nil else { return nil }
            frame = frame.union(path.boundingBoxOfPath.insetBy(dx: -node.lineWidth, dy: -node.lineWidth))
            return brush
        }
        guard !frame.isNull, frame.width.isFinite, frame.height.isFinite, frame.width < 8192, frame.height < 8192 else {
            sprite.texture = nil
            sprite.size = .zero
            painting.painted = true
            return
        }
        frame = frame.insetBy(dx: -2, dy: -2).integral
        painting.baking = true
        let generation = bakeGeneration
        Task.detached(priority: .userInitiated) { [weak painting, weak sprite, weak self] in
            let image = Self.paint(brushes, in: frame, scale: scale, wall: wall)
            await MainActor.run {
                guard let self, self.bakeGeneration == generation else { return }
                painting?.baking = false
                painting?.painted = true
                guard let image, let sprite, let painting else { return }
                sprite.texture = SKTexture(cgImage: image)
                sprite.size = frame.size
                sprite.position = CGPoint(x: frame.midX, y: frame.midY)
            }
        }
    }

    /// Strokes and fills `brushes` in order into a bitmap covering `frame`,
    /// `scale` pixels to the point. Core Graphics and SpriteKit both put y
    /// up, so the image lands on the sprite the way it was drawn.
    nonisolated static func paint(_ brushes: [Brush], in frame: CGRect, scale: CGFloat, wall: BermWallWash? = nil) -> CGImage? {
        let width = Int((frame.width * scale).rounded(.up))
        let height = Int((frame.height * scale).rounded(.up))
        guard width > 0, height > 0,
              let context = CGContext(
                  data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                  space: CGColorSpaceCreateDeviceRGB(),
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              )
        else { return nil }
        context.scaleBy(x: scale, y: scale)
        context.translateBy(x: -frame.minX, y: -frame.minY)
        context.setAllowsAntialiasing(true)
        context.setShouldAntialias(true)
        if let wall { paintBermWall(wall, into: context, frame: frame, scale: scale) }
        for brush in brushes {
            if let fill = brush.fill {
                context.setFillColor(fill)
                context.addPath(brush.path)
                context.fillPath()
            }
            if let stroke = brush.stroke {
                context.setStrokeColor(stroke)
                context.setLineWidth(brush.lineWidth)
                context.setLineCap(brush.lineCap)
                context.setLineJoin(brush.lineJoin)
                context.addPath(brush.path)
                context.strokePath()
            }
        }
        if let wall { paintGuides(wall, in: context) }
        return context.makeImage()
    }
}
