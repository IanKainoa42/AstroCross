import WARBLECore
import SpriteKit
import UIKit
import simd

extension TrackScene {
    /// Islands: solid blocks on the road, rimmed like the rails so they
    /// read as something to go round.
    func addIslands() {
        for block in track.blocks where !block.spine.isEmpty {
            let path = CGMutablePath()
            path.move(to: point(block.spine[0]))
            for spot in block.spine.dropFirst() { path.addLine(to: point(spot)) }
            if block.spine.count == 1 { path.addLine(to: point(block.spine[0])) }
            let width = CGFloat(block.radius * 2) * pointsPerUnit
            let lift = Self.lift(block.tier)
            let shadow = SKShapeNode(path: path)
            shadow.strokeColor = SKColor(white: 0, alpha: 0.46)
            shadow.lineWidth = width
            shadow.lineCap = .round
            shadow.lineJoin = .round
            shadow.position = point(bridgeShadowFall * 0.24)
            shadow.zPosition = 3.4 + lift
            trackLayer.addChild(shadow)
            let rim = SKShapeNode(path: path)
            rim.strokeColor = Self.railColor.withAlphaComponent(0.95)
            rim.lineWidth = width + stroke(0.02, atLeast: 2)
            rim.lineCap = .round
            rim.lineJoin = .round
            rim.zPosition = 3.5 + lift
            let body = SKShapeNode(path: path)
            body.strokeColor = FeatureInk.island
            body.lineWidth = width
            body.lineCap = .round
            body.lineJoin = .round
            body.zPosition = 3.6 + lift
            trackLayer.addChild(rim)
            trackLayer.addChild(body)
        }
    }

    /// The star the bridge's shadow falls away from. A sun if the sky has
    /// one, otherwise a pulsar or a cluster; with none of those, a point
    /// off the track where a star is hung for the occasion.
    static func bridgeLight(track: TrackGeometry, scenery: Scenery) -> (position: SIMD2<Double>, landmarkIndex: Int?) {
        let lights = scenery.landmarks.enumerated().filter {
            $0.element.kind == .sun || $0.element.kind == .pulsar || $0.element.kind == .cluster
        }
        if let star = lights.max(by: { a, b in
            let aSun = a.element.kind == .sun
            let bSun = b.element.kind == .sun
            if aSun != bSun { return !aSun }
            return a.element.size < b.element.size
        }) {
            return (star.element.position, star.offset)
        }
        var low = SIMD2<Double>(repeating: .greatestFiniteMagnitude)
        var high = -low
        for sample in track.samples {
            low = simd_min(low, sample.point)
            high = simd_max(high, sample.point)
        }
        return (high + SIMD2(0.4, 0.3), nil)
    }

    /// One world-space push, from the light through the bridge.
    static func shadowOffset(awayFrom light: SIMD2<Double>, track: TrackGeometry) -> SIMD2<Double> {
        var center = SIMD2<Double>.zero
        var count = 0.0
        for index in track.samples.indices where !track.hasBridges || track.isRaised(index) {
            center += track.samples[index].point
            count += 1
        }
        if count > 0 { center /= count }
        let away = center - light
        let length = simd_length(away)
        let direction = length > 1e-4 ? away / length : SIMD2(0.78, -0.63)
        return direction * Self.bridgeShadowReach
    }


    /// Compiling the grid shader on every race's first build was tens of
    /// milliseconds, and a new source-compiled shader each time held the
    /// old ones. One compiled shader, copied per grid, with its own uniforms.
    private static let compiledDotShader = SKShader(source: TrackScene.dotShaderSource)

    static func makeDotShader(uniforms: [SKUniform]) -> SKShader {
        let shader = (compiledDotShader.copy() as? SKShader) ?? SKShader(source: TrackScene.dotShaderSource)
        shader.uniforms = uniforms
        return shader
    }

    func buildBackdrop() {
        var low = SIMD2<Double>(repeating: .greatestFiniteMagnitude)
        var high = -low
        for sample in track.samples {
            low = simd_min(low, sample.point)
            high = simd_max(high, sample.point)
        }

        // A faint dot grid fixed to the ground, out past the glass's edges.
        // One sprite with a fragment shader: as a shape node of thousands of
        // squares, the renderer copied every square's vertices again on
        // every frame, a tenth of a Mac's frame budget.
        let pad = 3.0
        let step = 0.25
        let side = max(1, 0.009 * pointsPerUnit)
        let x0 = ((low.x - pad) / step).rounded(.down) * step
        let y0 = ((low.y - pad) / step).rounded(.down) * step
        let cells = SIMD2(((high.x + pad - x0) / step).rounded(.up), ((high.y + pad - y0) / step).rounded(.up))
        let origin = point(SIMD2(x0, y0))
        let far = point(SIMD2(x0 + cells.x * step, y0 + cells.y * step))
        let ground = SKSpriteNode(texture: Self.blankTexture, size: CGSize(width: far.x - origin.x, height: far.y - origin.y))
        ground.anchorPoint = .zero
        ground.position = origin
        ground.zPosition = -5
        ground.shader = Self.makeDotShader(uniforms: [
            SKUniform(name: "u_cells", vectorFloat2: vector_float2(Float(cells.x), Float(cells.y))),
            SKUniform(name: "u_half", float: Float(side / (CGFloat(step) * pointsPerUnit) / 2)),
        ])
        if FeatureInk.look.grid { trackLayer.addChild(ground) }

        // The track's sky: its colour, its glow, and its landmarks hung
        // behind the road, dim enough that every ship still reads.
        let scenery = track.scenery
        let light = Self.bridgeLight(track: track, scenery: scenery)
        bridgeShadowFall = Self.shadowOffset(awayFrom: light.position, track: track)
        backgroundColor = SceneryArt.background(scenery.theme)
        if let sky = SceneryArt.sky(scenery, size: size) {
            let wash = SKSpriteNode(texture: SKTexture(image: sky), size: size)
            wash.zPosition = -1
            starLayer.addChild(wash)
        }
        let scale = displayScale
        func hang(_ landmark: Scenery.Landmark, casting: Bool) {
            var side = CGFloat(landmark.size) * SceneryArt.scale(landmark.kind) * pointsPerUnit * SceneryArt.extent(landmark.kind) * 2
            if casting { side *= 1.08 }
            guard side > 2 else { return }
            let image = SceneryArt.image(landmark.kind, hue: landmark.hue, pixels: side * scale)
            let node = SKSpriteNode(texture: SKTexture(image: image), size: CGSize(width: side, height: side))
            node.position = point(landmark.position)
            node.zRotation = CGFloat(landmark.turn)
            node.alpha = casting ? 1 : SceneryArt.alpha(landmark.kind)
            node.zPosition = -8
            trackLayer.addChild(node)
        }
        for (index, landmark) in scenery.landmarks.enumerated() {
            hang(landmark, casting: index == light.landmarkIndex)
        }
        // A sky with no star of its own still gets one, off the road, so the
        // bridge's shadow has something to fall away from.
        if light.landmarkIndex == nil {
            hang(Scenery.Landmark(kind: .sun, x: light.position.x, y: light.position.y, size: 0.7, hue: 0.08), casting: true)
        }

        // Stars across the glass itself; the view never moves, so neither do they.
        if let stars = SceneryArt.starField(scenery, size: size, scale: scale) {
            let field = SKSpriteNode(texture: SKTexture(image: stars), size: size)
            starLayer.addChild(field)
        }
    }

    func addStartLine() {
        let sample = track.samples[0]
        let left = track.halfWidth(.left, index: 0)
        let right = track.halfWidth(.right, index: 0)
        let square = 0.022
        let checks = CGMutablePath()
        var lateral = -right
        var column = 0
        while lateral < left - 1e-9 {
            let next = min(left, lateral + square)
            for row in 0 ..< 2 where (column + row).isMultiple(of: 2) {
                let back = Double(row) * square - square
                let corners = [(lateral, back), (next, back), (next, back + square), (lateral, back + square)]
                checks.addLines(between: corners.map {
                    point(sample.point + sample.normal * $0.0 + sample.tangent * $0.1)
                })
                checks.closeSubpath()
            }
            lateral = next
            column += 1
        }
        let line = SKShapeNode(path: checks)
        line.fillColor = SKColor(white: 1, alpha: 0.9)
        line.strokeColor = .clear
        // Over the rails, berms and kickers, so nothing painted up to the
        // line runs across it; and up on the deck if the line is on one.
        line.zPosition = 6.5 + Self.lift(track.tier(0))
        trackLayer.addChild(line)
    }
}
