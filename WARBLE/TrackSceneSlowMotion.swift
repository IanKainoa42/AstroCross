import SpriteKit
import WARBLECore

/// What makes a slower clock read as slow motion rather than just slow:
/// effects hang on the game clock, ships leave hull-coloured afterimages, the
/// view leans in, the edges dim and the sound sinks. All of it keys off
/// `TrackState.timeScale`, so a guest sees what the host sees.
extension TrackScene {
    /// How deep into bullet time the clock is: 0 at base speed, 1 at full dip.
    static func bulletDepth(timeScale: Double, configuration: TrackConfiguration) -> Double {
        let span = configuration.baseSpeed - configuration.bulletSpeed
        guard span > 1e-6 else { return 0 }
        return min(1, max(0, (configuration.baseSpeed - timeScale) / span))
    }

    /// Race-view zoom leans in this far at full bullet time.
    static let bulletZoom: CGFloat = 0.08
    static let ghostsPerShip = 4
    static let ghostEvery: Double = 0.06
    static let ghostLife: Double = 0.32

    func updateSlowMotion(_ snapshot: TrackState, dt: Double) {
        let scale = snapshot.timeScale.isFinite && snapshot.timeScale > 0 ? snapshot.timeScale : 1
        let depth = Self.bulletDepth(timeScale: scale, configuration: configuration)
        slowDepth = depth
        // Sparks, rings and smoke run on the game clock.
        effectLayer.speed = CGFloat(scale)
        SoundBank.shared.clockRate = Float(scale.squareRoot())
        SpatialAudioCenter.shared.setSlowMotion(depth: depth)
        if depth > 0.5, !inBulletTime {
            inBulletTime = true
            SpatialAudioCenter.shared.play(frequency: 46, duration: 0.55, positionX: 0)
            FeedbackCenter.shared.bulletTime()
        } else if depth < 0.15, inBulletTime {
            inBulletTime = false
            SpatialAudioCenter.shared.play(frequency: 92, duration: 0.3, positionX: 0)
        }
        updateVignette(depth: depth)
        starLayer.alpha = 1 - 0.35 * CGFloat(depth)
        updateGhosts(snapshot, depth: depth, dt: dt)
    }

    func resetSlowMotion() {
        slowDepth = 0
        inBulletTime = false
        ghosts = []
        ghostClock = 0
        effectLayer.speed = 1
        starLayer.alpha = 1
        SoundBank.shared.clockRate = 1
        SpatialAudioCenter.shared.setSlowMotion(depth: 0)
    }

    // MARK: - Vignette

    private func updateVignette(depth: Double) {
        if vignette.parent == nil {
            vignette.zPosition = 500
            vignette.isHidden = true
            cameraNode.addChild(vignette)
        }
        if vignette.size != size, size.width > 1 {
            vignette.texture = Self.vignetteTexture(size: size)
            vignette.size = size
        }
        vignette.alpha = 0.6 * CGFloat(depth)
        vignette.isHidden = depth < 0.01
    }

    private static func vignetteTexture(size: CGSize) -> SKTexture {
        let small = CGSize(width: 256, height: max(64, 256 * size.height / max(size.width, 1)))
        let image = UIGraphicsImageRenderer(size: small).image { context in
            let colors = [UIColor.black.withAlphaComponent(0).cgColor, UIColor.black.withAlphaComponent(0.85).cgColor] as CFArray
            guard let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0.45, 1]) else { return }
            let center = CGPoint(x: small.width / 2, y: small.height / 2)
            context.cgContext.translateBy(x: center.x, y: center.y)
            context.cgContext.scaleBy(x: 1, y: small.height / small.width)
            context.cgContext.drawRadialGradient(
                gradient, startCenter: .zero, startRadius: 0, endCenter: .zero,
                endRadius: small.width * 0.72, options: .drawsAfterEndLocation
            )
        }
        return SKTexture(image: image)
    }

    // MARK: - Afterimages

    /// A fixed pool per ship (renderer work must not grow with the race),
    /// copies of the ship's own hull so the ghost is its colour, never a tint.
    private func updateGhosts(_ snapshot: TrackState, depth: Double, dt: Double) {
        if ghosts.count != ships.count || zip(ghosts, ships).contains(where: { $0.owner !== $1.body }) {
            ghosts.forEach { $0.nodes.forEach { $0.removeFromParent() } }
            ghosts = ships.map { ship in
                let nodes = (0 ..< Self.ghostsPerShip).compactMap { _ -> SKShapeNode? in
                    guard let copy = ship.body.copy() as? SKShapeNode else { return nil }
                    copy.isHidden = true
                    copy.zPosition = ship.body.zPosition - 0.2
                    ship.body.parent?.addChild(copy)
                    return copy
                }
                return Ghosts(owner: ship.body, nodes: nodes)
            }
        }
        ghostClock += dt
        let drop = depth > 0.25 && ghostClock >= Self.ghostEvery
        if drop { ghostClock = 0 }
        for (index, ghost) in ghosts.enumerated() {
            for (slot, node) in ghost.nodes.enumerated() where !node.isHidden {
                ghost.life[slot] -= dt
                if ghost.life[slot] <= 0 { node.isHidden = true } else {
                    node.alpha = CGFloat(0.4 * depth * ghost.life[slot] / Self.ghostLife)
                }
            }
            guard drop, index < snapshot.cars.count, !ghost.nodes.isEmpty else { continue }
            let car = snapshot.cars[index]
            guard !car.wrecked, car.speed > 0.2 else { continue }
            let ship = ships[index]
            guard cameraNode.contains(ship.body) else { continue }
            let node = ghost.nodes[ghost.next]
            node.position = ship.body.position
            node.zRotation = ship.body.zRotation
            node.xScale = ship.body.xScale
            node.yScale = ship.body.yScale
            node.alpha = CGFloat(0.4 * depth)
            node.isHidden = false
            ghost.life[ghost.next] = Self.ghostLife
            ghost.next = (ghost.next + 1) % ghost.nodes.count
        }
    }

    final class Ghosts {
        weak var owner: SKShapeNode?
        let nodes: [SKShapeNode]
        var life: [Double]
        var next = 0
        init(owner: SKShapeNode, nodes: [SKShapeNode]) {
            self.owner = owner
            self.nodes = nodes
            life = Array(repeating: 0, count: nodes.count)
        }
    }

    // MARK: - Zone paint

    /// A faint violet wash over every bullet-time stretch, breathing slowly,
    /// so the pilot sees the slow corner coming.
    func addBulletZones() {
        guard configuration.bulletTime, configuration.bulletSpeed < configuration.baseSpeed else { return }
        let zone = track.bulletZone
        let count = min(zone.count, track.samples.count)
        guard count > 2, zone.contains(true) else { return }
        let path = CGMutablePath()
        var index = 0
        // Start on a sample outside a zone so a run across the line is one strip.
        let start = (0 ..< count).first { !zone[$0] } ?? 0
        while index < count {
            let at = (start + index) % count
            guard zone[at] else { index += 1; continue }
            var run: [Int] = []
            while index < count, zone[(start + index) % count] {
                run.append((start + index) % count)
                index += 1
            }
            guard run.count > 1 else { continue }
            let left = run.map { i -> CGPoint in
                let sample = track.samples[i]
                return point(sample.point + sample.normal * track.halfWidth(.left, index: i) * 0.92)
            }
            let right = run.reversed().map { i -> CGPoint in
                let sample = track.samples[i]
                return point(sample.point - sample.normal * track.halfWidth(.right, index: i) * 0.92)
            }
            path.addLines(between: left + right)
            path.closeSubpath()
        }
        let wash = SKShapeNode(path: path)
        wash.fillColor = SKColor(red: 0.62, green: 0.42, blue: 1, alpha: 1)
        wash.strokeColor = .clear
        wash.alpha = 0.06
        wash.zPosition = 0.5
        wash.isAntialiased = false
        wash.run(.repeatForever(.sequence([
            .fadeAlpha(to: 0.11, duration: 1.6),
            .fadeAlpha(to: 0.05, duration: 1.6),
        ])))
        trackLayer.addChild(wash)
    }
}
