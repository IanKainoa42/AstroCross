import WARBLECore
import SpriteKit
import SwiftUI
import UIKit

/// Paints sky, stars and landmarks for every online track during the lobby
/// so `TrackScene.buildBackdrop` on GO can reuse the cached images instead
/// of baking them on the first race frame.
enum TrackScenePrewarm {
    static var displayScale: CGFloat {
        let scale = UITraitCollection.current.displayScale
        return scale > 0 ? scale : 2
    }

    @MainActor
    static func scenery(size: CGSize, scale: CGFloat) async {
        guard size.width > 1, size.height > 1 else { return }
        for track in TrackCatalog.onlineTracks {
            _ = SceneryArt.sky(track.scenery, size: size)
            _ = SceneryArt.starField(track.scenery, size: size, scale: scale)
            for landmark in track.scenery.landmarks {
                let side = CGFloat(landmark.size) * SceneryArt.scale(landmark.kind)
                    * SceneryArt.extent(landmark.kind) * 2
                    * max(size.height, size.width) / 540
                    * scale
                if side > 2 {
                    _ = SceneryArt.image(landmark.kind, hue: landmark.hue, pixels: side)
                }
            }
            await Task.yield()
        }
    }

    /// Draws one tiny frame of everything the race scene's first frames are
    /// the first to draw -- the grid shader, the slope-mark shader and its
    /// atlas, shape nodes (fill, stroke, glow, additive) and tinted sprites --
    /// into a 16x16 texture, in the lobby. The render pipelines and shaders
    /// compile on the first draw of each kind; build 150's host log has that
    /// as `LOAD: WORST WORK 71-109 MS (#11-18) SCN` on every race, a hitch
    /// the pilot sees as the track loading in. Drawn off screen, once per
    /// launch, with nothing to show for it.
    @MainActor private static var pipelinesWarm = false

    @MainActor
    static func pipelines() {
        guard !pipelinesWarm else { return }
        pipelinesWarm = true
        let size = CGSize(width: 16, height: 16)
        let scene = SKScene(size: size)
        scene.backgroundColor = .black

        let ground = SKSpriteNode(texture: TrackScene.blankTexture, size: size)
        ground.anchorPoint = .zero
        ground.shader = TrackScene.makeDotShader(uniforms: [
            SKUniform(name: "u_cells", vectorFloat2: vector_float2(4, 4)),
            SKUniform(name: "u_half", float: 0.1),
        ])
        scene.addChild(ground)

        if let frame = TrackScene.slopeMarkFrames.first {
            let mark = SKSpriteNode(texture: frame, size: CGSize(width: 8, height: 4))
            mark.position = CGPoint(x: 8, y: 8)
            mark.color = .cyan
            mark.colorBlendFactor = 1
            mark.alpha = 0.85
            mark.shader = TrackScene.slopeMarkShader
            scene.addChild(mark)
        }

        let tinted = SKSpriteNode(texture: TrackScene.blankTexture, size: CGSize(width: 4, height: 4))
        tinted.color = .orange
        tinted.colorBlendFactor = 0.6
        tinted.alpha = 0.5
        tinted.position = CGPoint(x: 4, y: 12)
        scene.addChild(tinted)

        let path = CGMutablePath()
        path.move(to: CGPoint(x: 1, y: 1))
        path.addLine(to: CGPoint(x: 15, y: 4))
        path.addLine(to: CGPoint(x: 6, y: 14))
        path.closeSubpath()
        let filled = SKShapeNode(path: path)
        filled.fillColor = .white.withAlphaComponent(0.5)
        filled.strokeColor = .clear
        scene.addChild(filled)
        let stroked = SKShapeNode(path: path)
        stroked.strokeColor = .magenta
        stroked.lineWidth = 2
        stroked.glowWidth = 3
        stroked.lineCap = .round
        stroked.blendMode = .add
        scene.addChild(stroked)
        let dot = SKShapeNode(circleOfRadius: 3)
        dot.fillColor = .yellow
        dot.strokeColor = .clear
        dot.position = CGPoint(x: 12, y: 12)
        dot.blendMode = .add
        scene.addChild(dot)

        let view = SKView(frame: CGRect(origin: .zero, size: size))
        _ = view.texture(from: scene)
    }
}
