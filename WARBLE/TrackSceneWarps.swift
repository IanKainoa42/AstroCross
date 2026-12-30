import SpriteKit
import WARBLECore
import simd

/// Time warp bunkers on the race track: a violet, shimmering pocket with
/// rings that keep closing in toward its heart and a slowly turning
/// hourglass, so a pilot reads "this will slow me" before touching it.
extension TrackScene {
    static let warpFill = SKColor(red: 0.50, green: 0.24, blue: 0.95, alpha: 1)
    static let warpCore = SKColor(red: 0.28, green: 0.08, blue: 0.62, alpha: 1)
    static let warpRim = SKColor(red: 0.45, green: 0.95, blue: 1.0, alpha: 1)

    /// Warps that take turns: live ones whole, the rest a ghost of where
    /// they stand next lap.
    func showTurnWarps(lap: Int) {
        for (pad, node) in turnWarps where track.pads.indices.contains(pad) {
            let alpha: CGFloat = track.pads[pad].isLive(lap: lap) ? 1 : 0.18
            if node.alpha != alpha { node.alpha = alpha }
        }
    }

    func addWarpPockets() {
        turnWarps = []
        for pad in track.pads.indices where track.isWarp(pad) {
            let outline = track.padOutline(pad)
            guard outline.count > 2 else { continue }
            let strength = CGFloat(track.pads[pad].warp)
            let centre = outline.reduce(SIMD2<Double>(0, 0), +) / Double(outline.count)
            let origin = point(centre)
            func shape(_ scale: Double) -> CGPath {
                let path = CGMutablePath()
                let local = outline.map { p -> CGPoint in
                    let q = point(centre + (p - centre) * scale)
                    return CGPoint(x: q.x - origin.x, y: q.y - origin.y)
                }
                path.addLines(between: local)
                path.closeSubpath()
                return path
            }
            let pocket = SKNode()
            pocket.position = origin
            pocket.zPosition = 2.95 + Self.lift(track.tier(track.pads[pad].centre))
            trackLayer.addChild(pocket)
            if track.pads[pad].turn != nil { turnWarps.append((pad, pocket)) }

            // The pocket itself, breathing slowly.
            let body = SKShapeNode(path: shape(1))
            body.fillColor = Self.warpFill.withAlphaComponent(0.20 + 0.18 * strength)
            body.strokeColor = Self.warpRim.withAlphaComponent(0.85)
            body.lineWidth = stroke(0.012, atLeast: 1.2)
            body.glowWidth = stroke(0.02, atLeast: 2)
            body.lineJoin = .round
            pocket.addChild(body)
            body.run(.repeatForever(.sequence([
                .fadeAlpha(to: 0.7, duration: 1.1),
                .fadeAlpha(to: 1.0, duration: 1.1),
            ])))
            let core = SKShapeNode(path: shape(0.55))
            core.fillColor = Self.warpCore.withAlphaComponent(0.30 + 0.25 * strength)
            core.strokeColor = .clear
            pocket.addChild(core)

            // Rings drawn in toward the heart: time sucked into the pocket.
            let ring = shape(1)
            let period = 2.4 - 0.9 * Double(strength)
            for number in 0 ..< 3 {
                let node = SKShapeNode(path: ring)
                node.fillColor = .clear
                node.strokeColor = Self.warpRim.withAlphaComponent(0.55)
                node.lineWidth = stroke(0.008, atLeast: 1)
                node.lineJoin = .round
                node.alpha = 0
                pocket.addChild(node)
                let cycle = SKAction.sequence([
                    .group([.scale(to: 1, duration: 0), .fadeAlpha(to: 0, duration: 0)]),
                    .group([
                        .scale(to: 0.12, duration: period),
                        .sequence([.fadeAlpha(to: 0.9, duration: period * 0.3), .fadeAlpha(to: 0, duration: period * 0.7)]),
                    ]),
                ])
                node.run(.sequence([.wait(forDuration: period * Double(number) / 3), .repeatForever(cycle)]))
            }

            // An hourglass at the heart that turns over and over.
            let size = max(6, min(stroke(0.09, atLeast: 6), 22))
            let glass = CGMutablePath()
            glass.move(to: CGPoint(x: -size / 2, y: size / 2))
            glass.addLine(to: CGPoint(x: size / 2, y: size / 2))
            glass.addLine(to: CGPoint(x: -size / 2, y: -size / 2))
            glass.addLine(to: CGPoint(x: size / 2, y: -size / 2))
            glass.closeSubpath()
            let hourglass = SKShapeNode(path: glass)
            hourglass.fillColor = SKColor.white.withAlphaComponent(0.55)
            hourglass.strokeColor = SKColor.white.withAlphaComponent(0.9)
            hourglass.lineWidth = 1
            hourglass.lineJoin = .round
            hourglass.zRotation = -track.samples[track.pads[pad].centre].tangent.angle
            pocket.addChild(hourglass)
            hourglass.run(.repeatForever(.sequence([
                .wait(forDuration: 1.4),
                .rotate(byAngle: .pi, duration: 0.5),
            ])))
        }
    }
}

private extension SIMD2 where Scalar == Double {
    var angle: CGFloat { CGFloat(atan2(y, x)) }
}
