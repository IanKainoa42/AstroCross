import SpriteKit
import WARBLECore

/// What makes a slower clock read as slow motion rather than just slow:
/// effects hang on the game clock, ships leave hull-coloured afterimages, the
/// view leans in, the edges dim and the sound thickens. A sprint straight
/// lifts all of it at once: the view pulls back, the sound opens and a
/// whoosh plays. The shared clock (`TrackState.timeScale`) still sets how
/// fast the world runs, but the FEEL keys off the pilot's own road
/// (`LocalClock`, eased on `clockEaseSeconds`): a rival in a hairpin no
/// longer pulls your cockpit into slow motion, and nothing here is networked.
/// A spectator, or a pilot out of the race, feels the shared clock.
extension TrackScene {
    /// How slow the clock is: 0 at full speed, 1 at 70% or slower. Most of a
    /// race sits at 1, so every effect it drives is kept light.
    static func slowMotionDepth(timeScale: Double) -> Double {
        // Measured against the race's own full speed, not the countdown's.
        min(1, max(0, (1 - timeScale / TrackEngine.fullClock) / 0.3))
    }

    /// Race-view zoom leans in this far in slow motion; a sprint pulls back.
    static let slowZoom: CGFloat = 0.06
    static let ghostsPerShip = 3
    static let ghostEvery: Double = 0.08
    static let ghostLife: Double = 0.24

    func updateSlowMotion(_ snapshot: TrackState, dt: Double) {
        let shared = snapshot.timeScale.isFinite && snapshot.timeScale > 0 ? snapshot.timeScale : 1
        // The pilot's own road, not the table's: the first car is the pilot.
        let target = LocalClock.target(
            car: spectating ? nil : snapshot.cars.first, state: snapshot, track: track, configuration: configuration
        )
        localClock.advance(toward: target, dt: dt, configuration: configuration)
        let scale = localClock.scale
        let depth = Self.slowMotionDepth(timeScale: scale)
        slowDepth = depth
        // Sparks, rings and smoke fly in the world, which runs on the shared clock.
        effectLayer.speed = CGFloat(shared)
        SoundBank.shared.clockRate = Float(min(1, scale / TrackEngine.fullClock).squareRoot())
        SpatialAudioCenter.shared.setSlowMotion(depth: depth)
        if snapshot.phase == .racing, depth < 0.5, !sprinting {
            sprinting = true
            SpatialAudioCenter.shared.play(frequency: 140, duration: 0.35, positionX: 0)
            FeedbackCenter.shared.sprint()
        } else if depth > 0.85, sprinting {
            sprinting = false
            SpatialAudioCenter.shared.play(frequency: 46, duration: 0.45, positionX: 0)
        }
        updateSlowLook(scale: scale, dt: dt)
        updateVignette(depth: depth)
        starLayer.alpha = 1 - 0.2 * CGFloat(depth)
        updateGhosts(snapshot, depth: depth, dt: dt)
    }

    func resetSlowMotion() {
        slowDepth = 0
        slowLook = SlowMoLook.load()
        applySlowLookColor()
        slowLookDepth = 0
        slowLookGrade = SlowMoLook.Grade(tintAlpha: 0, vignetteAlpha: 0)
        slowLookReadClock = 0
        slowTint.alpha = 0
        slowTint.isHidden = true
        localClock.reset()
        sprinting = false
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
        vignette.alpha = 0.32 * CGFloat(depth) + CGFloat(slowLookGrade.vignetteAlpha)
        vignette.isHidden = vignette.alpha < 0.003
    }

    // MARK: - Colour grade

    /// Eases the slow-motion wash toward the pilot's own clock and sets the
    /// one overlay's alpha. No allocation per frame: the colour is rewritten
    /// only when the saved look changes, which is polled twice a second.
    private func updateSlowLook(scale: Double, dt: Double) {
        slowLookReadClock += dt
        if slowLookReadClock >= 0.5 {
            slowLookReadClock = 0
            let saved = SlowMoLook.load()
            if saved != slowLook {
                slowLook = saved
                applySlowLookColor()
            }
        }
        slowLookDepth = SlowMoLook.eased(current: slowLookDepth, toward: SlowMoLook.depth(timeScale: scale), dt: dt)
        slowLookGrade = slowLook.grade(depth: slowLookDepth)
        if slowTint.parent == nil {
            slowTint.zPosition = 490
            slowTint.isHidden = true
            cameraNode.addChild(slowTint)
            applySlowLookColor()
        }
        if slowTint.size != size, size.width > 1 { slowTint.size = size }
        slowTint.alpha = CGFloat(slowLookGrade.tintAlpha)
        slowTint.isHidden = slowTint.alpha < 0.003
    }

    private func applySlowLookColor() {
        let rgb = slowLook.hue.rgb
        slowTint.color = SKColor(red: rgb.red, green: rgb.green, blue: rgb.blue, alpha: 1)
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
        let drop = depth > 0.5 && ghostClock >= Self.ghostEvery
        if drop { ghostClock = 0 }
        for (index, ghost) in ghosts.enumerated() {
            for (slot, node) in ghost.nodes.enumerated() where !node.isHidden {
                ghost.life[slot] -= dt
                if ghost.life[slot] <= 0 { node.isHidden = true } else {
                    node.alpha = CGFloat(0.22 * depth * ghost.life[slot] / Self.ghostLife)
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
            node.alpha = CGFloat(0.22 * depth)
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

    /// A green wash graded by sprint strength so partial straights and
    /// sweepers read as a little faster before the clock fully opens.
    func addSprintZones() {
        guard configuration.sprintStraights, configuration.sprintSpeed > configuration.baseSpeed else { return }
        // Painted on straightness (the clock map before its square-root
        // stretch), so the wash still marks only real straights.
        let zone = track.sprintZone.map { $0 * $0 }
        let count = min(zone.count, track.samples.count)
        guard count > 2, zone.contains(where: { $0 > 0.55 }) else { return }
        let path = CGMutablePath()
        var index = 0
        while index < count {
            let at = index % count
            guard zone[at] > 0.55 else { index += 1; continue }
            let i0 = at
            let i1 = (at + 1) % count
            let s0 = track.samples[i0]
            let s1 = track.samples[i1]
            let left0 = point(s0.point + s0.normal * track.halfWidth(.left, index: i0) * 0.92)
            let left1 = point(s1.point + s1.normal * track.halfWidth(.left, index: i1) * 0.92)
            let right1 = point(s1.point - s1.normal * track.halfWidth(.right, index: i1) * 0.92)
            let right0 = point(s0.point - s0.normal * track.halfWidth(.right, index: i0) * 0.92)
            path.move(to: left0)
            path.addLine(to: left1)
            path.addLine(to: right1)
            path.addLine(to: right0)
            path.closeSubpath()
            index += 1
        }
        let wash = SKShapeNode(path: path)
        wash.fillColor = SKColor(red: 0.25, green: 1, blue: 0.68, alpha: 1)
        wash.strokeColor = .clear
        wash.alpha = 0.07
        wash.zPosition = 0.5
        wash.isAntialiased = false
        wash.run(.repeatForever(.sequence([
            .fadeAlpha(to: 0.12, duration: 1.6),
            .fadeAlpha(to: 0.04, duration: 1.6),
        ])))
        trackLayer.addChild(wash)

        for bucket in 0 ..< 4 {
            let lo = 0.55 + Double(bucket) * 0.11
            let hi = lo + 0.25
            let overlay = CGMutablePath()
            for index in 0 ..< count {
                let strength = zone[index]
                guard strength >= lo, strength < hi || (bucket == 3 && strength >= lo) else { continue }
                let i1 = (index + 1) % count
                let s0 = track.samples[index]
                let s1 = track.samples[i1]
                let left0 = point(s0.point + s0.normal * track.halfWidth(.left, index: index) * 0.88)
                let left1 = point(s1.point + s1.normal * track.halfWidth(.left, index: i1) * 0.88)
                let right1 = point(s1.point - s1.normal * track.halfWidth(.right, index: i1) * 0.88)
                let right0 = point(s0.point - s0.normal * track.halfWidth(.right, index: index) * 0.88)
                overlay.move(to: left0)
                overlay.addLine(to: left1)
                overlay.addLine(to: right1)
                overlay.addLine(to: right0)
                overlay.closeSubpath()
            }
            guard !overlay.isEmpty else { continue }
            let layer = SKShapeNode(path: overlay)
            layer.fillColor = SKColor(red: 0.25, green: 1, blue: 0.68, alpha: 1)
            layer.strokeColor = .clear
            layer.alpha = CGFloat(0.04 + 0.07 * Double(bucket))
            layer.zPosition = 0.55 + CGFloat(bucket) * 0.01
            layer.isAntialiased = false
            trackLayer.addChild(layer)
        }
    }
}