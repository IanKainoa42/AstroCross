import WARBLECore
import SpriteKit
import UIKit
import simd

extension TrackScene {
    // MARK: - Ships

    func buildShips() {
        let radius = CGFloat(configuration.shipRadius) * pointsPerUnit
        for car in 0 ..< fieldSize {
            let hostCar = OnlineSeating.localCar(car, seat: colorSeat)
            let tint = ShipPalette.sk(hostCar)
            let outline = hull(forCar: car).spec.outline
            let path = outline.cgPath
            let box = path.boundingBoxOfPath
            let extent = max(abs(box.minX), abs(box.maxX), abs(box.minY), abs(box.maxY), 1)
            // Keep the shared collision circle independent of the visual hull.
            let scale = radius * HullBank.visualScale / extent
            let body = SKShapeNode(path: path)
            body.setScale(scale)
            body.lineWidth = 0.6 / scale
            body.fillColor = tint.withAlphaComponent(0.95)
            body.strokeColor = .white
            body.zPosition = 3

            let bodySide = SKShapeNode()
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, alpha: CGFloat = 0
            tint.getRed(&r, green: &g, blue: &b, alpha: &alpha)
            bodySide.fillColor = SKColor(red: r * 0.45, green: g * 0.45, blue: b * 0.45, alpha: 1)
            bodySide.strokeColor = tint
            bodySide.lineWidth = 0.35 / scale
            bodySide.zPosition = 2.999
            bodySide.isHidden = true

            let glow = SKShapeNode(circleOfRadius: radius * (car == 0 ? 1.8 : 1.5))
            glow.fillColor = tint.withAlphaComponent(car == 0 ? 0.22 : 0.12)
            glow.strokeColor = .clear
            glow.zPosition = 1

            let flame = SKNode()
            flame.zPosition = 2

            let retroPath = CGMutablePath()
            for side in [1.0, -1.0] {
                retroPath.addLines(between: [
                    CGPoint(x: radius * 0.6, y: side * radius * 0.45),
                    CGPoint(x: radius * 1.6, y: side * radius * 0.95),
                    CGPoint(x: radius * 0.9, y: side * radius * 0.2),
                ])
                retroPath.closeSubpath()
            }
            let retro = SKShapeNode(path: retroPath)
            retro.fillColor = Self.arcColor.withAlphaComponent(0.75)
            retro.strokeColor = .clear
            retro.zPosition = 2

            // A prominent pulsing beacon ring so the pilot immediately recognizes their craft.
            var ring: SKShapeNode?
            if car == 0 {
                let marker = SKShapeNode(circleOfRadius: radius * 2.3)
                marker.strokeColor = SKColor(red: 0.30, green: 0.86, blue: 1.00, alpha: 0.9)
                marker.lineWidth = 1.8
                marker.fillColor = SKColor(red: 0.30, green: 0.86, blue: 1.00, alpha: 0.08)
                marker.zPosition = 0.5

                let pulseUp = SKAction.scale(to: 1.15, duration: 0.65)
                pulseUp.timingMode = .easeInEaseOut
                let pulseDown = SKAction.scale(to: 0.95, duration: 0.65)
                pulseDown.timingMode = .easeInEaseOut
                marker.run(SKAction.repeatForever(SKAction.sequence([pulseUp, pulseDown])))
                ring = marker
            }

            // The pilot's name, in the ship's colour, over everything on track.
            let tag = SKLabelNode(fontNamed: "AvenirNext-Heavy")
            tag.fontSize = 9
            tag.fontColor = tint
            tag.verticalAlignmentMode = .center
            tag.horizontalAlignmentMode = .center
            tag.zPosition = 55
            tag.isHidden = true
            actorLayer.addChild(tag)

            let velocityLine = SKShapeNode()
            let unitLine = CGMutablePath()
            unitLine.move(to: .zero)
            unitLine.addLine(to: CGPoint(x: 1, y: 0))
            velocityLine.path = unitLine
            velocityLine.strokeColor = tint.withAlphaComponent(0.4)
            velocityLine.lineWidth = 1.0
            velocityLine.zPosition = 10
            velocityLine.isHidden = true
            actorLayer.addChild(velocityLine)
            
            for node in [glow, flame, retro, body, bodySide] + (ring.map { [$0] } ?? []) {
                actorLayer.addChild(node)
            }
            // Rivals sit under the pilot, so the pilot's hull is never lost in a pack.
            let lift = CGFloat(fieldSize - car) * 0.01
            for node in [glow, flame, retro, body, bodySide, velocityLine] { node.zPosition += lift }
            let ship = Ship(
                body: body, bodySide: bodySide, glow: glow, flame: flame, retro: retro,
                ring: ring, tag: tag, velocityLine: velocityLine
            )
            ship.bodyScale = scale
            ship.flatPath = path
            shapeFlame(ship, hull: hull(forCar: car))
            let shadow = SKShapeNode(ellipseOf: CGSize(width: radius * 2.1, height: radius * 1.0))
            shadow.fillColor = .black.withAlphaComponent(0.34)
            shadow.strokeColor = .clear
            shadow.zPosition = 0.2 + lift
            shadow.isHidden = true
            actorLayer.addChild(shadow)
            let stem = SKShapeNode()
            stem.strokeColor = tint.withAlphaComponent(0.28)
            stem.lineWidth = 0.9
            stem.lineCap = .round
            stem.zPosition = 2.3 + lift
            stem.isHidden = true
            actorLayer.addChild(stem)
            ship.airShadow = shadow
            ship.airStem = stem
            if car == 0 {
                let label = SKLabelNode(fontNamed: "AvenirNext-Heavy")
                label.fontSize = 10
                label.verticalAlignmentMode = .center
                label.position.y = -13
                label.isHidden = true
                let backing = SKShapeNode(rectOf: CGSize(width: 54, height: 13), cornerRadius: 5)
                backing.fillColor = .black.withAlphaComponent(0.8)
                backing.strokeColor = .clear
                backing.zPosition = -1
                label.addChild(backing)
                tag.addChild(label)
                ship.bermLabel = label
            }
            ships.append(ship)
        }
    }

    /// A guest's snapshot bolts carry owner -1 (the wire drops it), so `car`
    /// can be negative -- `hulls[-1]` crashed every guest at the first shot (b64).
    func hull(forCar car: Int) -> Hull {
        hulls.indices.contains(car) ? hulls[car] : Hull.forCar(OnlineSeating.localCar(car, seat: colorSeat))
    }

    /// Swap hull outlines on the ships already on the track, keeping every
    /// other node: a guest's profile landing after the grid was drawn must
    /// not rebuild the rails under a race in progress.
    func reshapeShips() {
        guard isBuilt else { return }
        let radius = CGFloat(configuration.shipRadius) * pointsPerUnit
        for (car, ship) in ships.enumerated() {
            let outline = hull(forCar: car).spec.outline
            let path = outline.cgPath
            guard ship.flatPath != path else { continue }
            let box = path.boundingBoxOfPath
            let extent = max(abs(box.minX), abs(box.maxX), abs(box.minY), abs(box.maxY), 1)
            ship.body.path = path
            ship.bodyScale = radius * HullBank.visualScale / extent
            ship.body.lineWidth = 0.6 / ship.bodyScale
            ship.flatPath = path
            ship.drawnSlope = .zero
            ship.bodySide.isHidden = true
            ship.bodySide.lineWidth = 0.35 / ship.bodyScale
            shapeFlame(ship, hull: hull(forCar: car))
        }
    }

    /// The hull's own engine from `Ships.json`: a plume at each nozzle on the
    /// tail, in its flame colour round a hot core, as long and as wide as the
    /// Ship Workshop drew it. Flame space has +x toward the nose, so a hull
    /// point (x, y) lands at (y, -x).
    func shapeFlame(_ ship: Ship, hull: Hull) {
        let look = hull.look
        let scale = ship.bodyScale
        let length = 9 * Self.cruiseFlameLength * CGFloat(look.flameLength) * scale
        let halfWidth = 3.5 * Self.cruiseFlameWidth * CGFloat(hull.spec.exhaustWidth) / CGFloat(look.nozzles) * scale
        func plume(_ length: CGFloat, _ halfWidth: CGFloat, _ colour: SIMD3<Double>, alpha: CGFloat) -> SKShapeNode {
            let path = CGMutablePath()
            path.addLines(between: [CGPoint(x: 0, y: halfWidth), CGPoint(x: -length, y: 0), CGPoint(x: 0, y: -halfWidth)])
            path.closeSubpath()
            let node = SKShapeNode(path: path)
            node.fillColor = SKColor(red: colour.x, green: colour.y, blue: colour.z, alpha: alpha)
            node.strokeColor = .clear
            return node
        }
        ship.flame.removeAllChildren()
        ship.nozzleOrigins = look.nozzleOffsets.map { SIMD2($0, look.nozzleY) }
        ship.drawnSlope = .zero
        ship.body.path = ship.flatPath
        ship.bodySide.isHidden = true
        ship.flicker = CGFloat(look.flicker)
        for offset in look.nozzleOffsets {
            let outer = plume(length, halfWidth, look.flame, alpha: 0.95)
            outer.position = CGPoint(x: CGFloat(look.nozzleY) * scale, y: -CGFloat(offset) * scale)
            let core = plume(length * 0.55, halfWidth * 0.45, look.flameCore, alpha: 1)
            core.zPosition = 0.01
            outer.addChild(core)
            ship.flame.addChild(outer)
        }
    }

    // MARK: - Effects

    func present(_ events: [TrackEvent]) {
        for event in events {
            switch event {
            case let .railStrike(car, position, severity, angle, impactSpeed):
                // Yellow means a kicker threw the ship. Only a kicker's
                // launch reports angle 0; a berm or a soft glance never does.
                if angle == 0 && impactSpeed > 0.4 {
                    kickerLaunchRing(at: point(position), heading: 0)
                }
                // A glance throws hot sparks and leaves the view alone; only
                // a real hit is red and makes the camera flinch.
                let impact = severity > FeedbackCenter.impactSeverity
                burst(at: point(position), intensity: severity, colour: impact ? Self.kerbColor : Self.dentColor)
                let shakeEnabled = UserDefaults.standard.object(forKey: "screenShake") as? Bool ?? true
                if car == 0, impact, shakeEnabled { shake = max(shake, 0.8 + 2.4 * CGFloat(severity)) }
            case let .shipContact(first, second, position, severity):
                burst(at: point(position), intensity: min(1, severity * 1.3), colour: .white)
                let shakeEnabled = UserDefaults.standard.object(forKey: "screenShake") as? Bool ?? true
                if (first == 0 || second == 0), shakeEnabled { shake = max(shake, 1 + 2.6 * CGFloat(severity)) }
            case let .boltFired(car, position):
                burst(at: point(position), intensity: 0.25, colour: boltColor(forCar: car))
            case let .boltHit(car, target, position):
                burst(at: point(position), intensity: 0.9, colour: boltColor(forCar: car))
                let shakeEnabled = UserDefaults.standard.object(forKey: "screenShake") as? Bool ?? true
                if target == 0, shakeEnabled { shake = max(shake, 3.5) }
            case let .ropeCast(_, target, from, to):
                // A beam switched on over nothing flashes once; a catch is
                // drawn every frame from the ropes in the snapshot.
                if target == nil { ropeFlash(from: point(from), to: point(to)) }
            case let .carWrecked(car, _, _, _) where adriftCars.contains(car):
                // Over the edge: it drifts off, nothing blows up.
                break
            case let .carWrecked(car, position, velocity, _):
                explode(at: point(position), velocity: point(velocity), colour: ShipPalette.sk(car))
                let shakeEnabled = UserDefaults.standard.object(forKey: "screenShake") as? Bool ?? true
                // Twice what it was: 0.4 on the crash sheet against 0.2.
                if car == 0, shakeEnabled { shake = max(shake, 10) }
            case let .impact(car, share) where car == 0:
                showImpact(share: share)
            case let .countered(car, _, zap, from, to):
                if zap {
                    zapArc(from: point(from), to: point(to), colour: boltColor(forCar: car))
                    burst(at: point(to), intensity: 0.8, colour: boltColor(forCar: car))
                } else {
                    ropeFlash(from: point(from), to: point(to))
                    kickerLaunchRing(at: point(from), heading: 0)
                    burst(at: point(to), intensity: 0.7, colour: boltColor(forCar: car))
                }
            case .ropeSnapped, .lapCompleted, .carFinished, .raceFinished, .impact, .launch, .relit:
                break
            }
        }
    }

    /// The shooter's hull colour from `Ships.json`, as the Ship Workshop set it.
    func boltColor(forCar car: Int) -> SKColor {
        let primary = hull(forCar: car).look.primary
        return SKColor(red: primary.x, green: primary.y, blue: primary.z, alpha: 1)
    }

    /// The 3D view's effects while it is up. Each effect below is then drawn
    /// there instead of here; the shake, sounds and haptics stay put.
    var effects3D: Race3DEffects? { stage3D?.effects }
    func world(_ p: CGPoint) -> SIMD2<Double> { SIMD2(Double(p.x / pointsPerUnit), Double(p.y / pointsPerUnit)) }

    func ropeFlash(from: CGPoint, to: CGPoint) {
        if let effects3D { return effects3D.flash(from: world(from), to: world(to), colour: Self.ropeColor, jagged: false, life: 0.18) }
        let path = CGMutablePath()
        path.move(to: from)
        path.addLine(to: to)
        let line = SKShapeNode(path: path)
        line.strokeColor = Self.ropeColor.withAlphaComponent(0.8)
        line.lineWidth = 1.5
        line.zPosition = 19
        effectLayer.addChild(line)
        line.run(.sequence([.fadeOut(withDuration: 0.18), .removeFromParent()]))
    }

    /// A zap down a beam: a jagged arc from the ship that was held to the
    /// one holding it.
    func zapArc(from: CGPoint, to: CGPoint, colour: SKColor) {
        if let effects3D { return effects3D.flash(from: world(from), to: world(to), colour: colour, jagged: true, life: 0.3) }
        let path = CGMutablePath()
        path.move(to: from)
        let run = CGPoint(x: to.x - from.x, y: to.y - from.y)
        let length = max(hypot(run.x, run.y), 1)
        let across = CGPoint(x: -run.y / length, y: run.x / length)
        let kinks = 6
        for step in 1..<kinks {
            let along = CGFloat(step) / CGFloat(kinks)
            let jag = CGFloat.random(in: -1...1) * min(length * 0.08, 10)
            path.addLine(to: CGPoint(x: from.x + run.x * along + across.x * jag,
                                     y: from.y + run.y * along + across.y * jag))
        }
        path.addLine(to: to)
        let arc = SKShapeNode(path: path)
        arc.strokeColor = colour
        arc.glowWidth = 3
        arc.lineWidth = 2
        arc.zPosition = 20
        effectLayer.addChild(arc)
        arc.run(.sequence([.fadeOut(withDuration: 0.3), .removeFromParent()]))
    }

    /// Bolts in flight and ropes holding, redrawn whole every frame: there
    /// are never more than a handful.
    func drawWeapons(_ snapshot: TrackState) {
        // A rebuilt scene empties the effect layer.
        if ropeNode.parent == nil { effectLayer.addChild(ropeNode) }
        // Nothing in the air and nothing drawn last frame: the paths are
        // already empty, and setting a shape node's path costs even then.
        let anything = !snapshot.bolts.isEmpty || !snapshot.ropes.isEmpty
        if !anything, !weaponsDrawn { return }
        weaponsDrawn = anything
        var bolts: [Hull: CGMutablePath] = [:]
        // Fast, narrow Star-Wars-style laser rods. Their heading is their
        // flight velocity, so a turned-around ship visibly fires backward.
        let length = max(16, 0.30 * pointsPerUnit)
        for bolt in snapshot.bolts {
            let at = point(bolt.position)
            let speed = simd_length(bolt.velocity)
            guard speed > 1e-6 else { continue }
            let direction = CGPoint(x: CGFloat(bolt.velocity.x / speed), y: CGFloat(bolt.velocity.y / speed))
            let tail = CGPoint(x: at.x - direction.x * length * 0.5, y: at.y - direction.y * length * 0.5)
            let tip = CGPoint(x: at.x + direction.x * length * 0.5, y: at.y + direction.y * length * 0.5)
            let path = bolts[hull(forCar: bolt.owner), default: CGMutablePath()]
            path.move(to: tail)
            path.addLine(to: tip)
            bolts[hull(forCar: bolt.owner)] = path
        }
        for hull in Set(bolts.keys).union(boltNodes.keys) {
            let node = boltNodes[hull] ?? {
                let node = SKShapeNode()
                node.glowWidth = 3
                node.zPosition = 19
                boltNodes[hull] = node
                return node
            }()
            // A rebuilt scene empties the effect layer.
            if node.parent == nil { effectLayer.addChild(node) }
            let primary = hull.look.primary
            node.strokeColor = SKColor(red: primary.x, green: primary.y, blue: primary.z, alpha: 1)
            node.path = bolts[hull]
            node.lineWidth = 1.5
        }
        // A white-hot needle down the middle of every bolt.
        if boltCore.parent == nil { effectLayer.addChild(boltCore) }
        let cores = CGMutablePath()
        for path in bolts.values { cores.addPath(path) }
        boltCore.path = cores
        let ropes = CGMutablePath()
        for rope in snapshot.ropes where snapshot.cars.indices.contains(rope.owner) {
            ropes.move(to: point(snapshot.cars[rope.owner].position))
            switch rope.target {
            case .car(let target):
                guard snapshot.cars.indices.contains(target) else { continue }
                ropes.addLine(to: point(snapshot.cars[target].position))
            case .wall(let anchor):
                ropes.addLine(to: point(anchor))
            }
        }
        ropeNode.path = ropes
        ropeNode.lineWidth = 0.8
    }

    /// While ready: the tractor beam's exact catch volume off the nose -- a
    /// thin tube opening into its narrow cone, cut short by the rail ahead --
    /// and a ring on what it would grab. Faint while the pad is up, lit
    /// while the beam is on and sweeping.
    /// Where a ship's targeting laser ends: what the beam would reach, or
    /// for a bolt the rail dead ahead, else a fixed run.
    static func laserEnd(_ index: Int, _ state: TrackState, track: TrackGeometry, configuration: TrackConfiguration) -> SIMD2<Double> {
        let car = state.cars[index]
        let cast = TrackEngine.castRope(from: index, charge: 1, state: state, track: track, configuration: configuration)
        if car.aim == 2 || cast.target != nil { return cast.end }
        return TrackEngine.mount(car, side: car.gunSide, configuration: configuration) + SIMD2(cos(car.heading), sin(car.heading)) * (configuration.ropeRange * 1.6)
    }

    func drawLasers(_ snapshot: TrackState) {
        for node in [boltLaser, beamLaser] where node.parent == nil { effectLayer.addChild(node) }
        let bolts = CGMutablePath(), beams = CGMutablePath()
        if effects3D == nil {
            for (index, car) in snapshot.cars.enumerated() where car.aim != 0 && !car.wrecked {
                let path = car.aim == 1 ? bolts : beams
                path.move(to: point(TrackEngine.mount(car, side: car.aim == 1 ? car.gunSide : car.lassoSide, configuration: configuration)))
                path.addLine(to: point(Self.laserEnd(index, snapshot, track: track, configuration: configuration)))
            }
        }
        boltLaser.path = bolts
        beamLaser.path = beams.copy(dashingWithPhase: 0, lengths: [3, 3])
    }

    func drawAim(_ snapshot: TrackState) {
        drawLasers(snapshot)
        for node in [aimNode, aimMark] where node.parent == nil { effectLayer.addChild(node) }
        guard aimReady, let car = snapshot.cars.first, !car.wrecked, car.finishSeconds == nil, car.aim == 2 || beamOn else {
            aimNode.isHidden = true
            aimMark.isHidden = true
            aimEnd = nil
            aimCatch = nil
            return
        }
        let cast = TrackEngine.castRope(from: 0, charge: 1, state: snapshot, track: track, configuration: configuration)
        aimEnd = cast.end
        let nose = SIMD2(cos(car.heading), sin(car.heading))
        let side = SIMD2(-nose.y, nose.x)
        let length = max(0.01, simd_dot(cast.end - car.position, nose))
        let tube = configuration.shipRadius * configuration.ropeCatch
        let spread = tan(configuration.beamHalfAngle)
        let opens = min(length, tube / max(spread, 1e-6))
        let far = max(tube, length * spread)
        let wedge = CGMutablePath()
        wedge.move(to: point(car.position + side * tube))
        wedge.addLine(to: point(car.position + nose * opens + side * tube))
        wedge.addLine(to: point(car.position + nose * length + side * far))
        wedge.addLine(to: point(car.position + nose * length - side * far))
        wedge.addLine(to: point(car.position + nose * opens - side * tube))
        wedge.addLine(to: point(car.position - side * tube))
        wedge.closeSubpath()
        aimNode.path = wedge
        aimNode.isHidden = false
        let lit: CGFloat = beamOn ? 1 : 0.45
        let radius = CGFloat(configuration.shipRadius) * pointsPerUnit
        switch cast.target {
        case .car(let target):
            aimNode.strokeColor = Self.ropeColor.withAlphaComponent(0.5 * lit)
            aimNode.fillColor = Self.ropeColor.withAlphaComponent(0.16 * lit)
            aimMark.position = point(snapshot.cars[target].position)
            aimMark.setScale(radius * 1.6)
            aimMark.strokeColor = Self.ropeColor.withAlphaComponent(0.75)
            aimMark.lineWidth = 2 / aimMark.xScale
            aimMark.isHidden = false
            aimCatch = (snapshot.cars[target].position, true)
        case .wall:
            aimNode.strokeColor = .white.withAlphaComponent(0.35 * lit)
            aimNode.fillColor = .white.withAlphaComponent(0.08 * lit)
            aimMark.position = point(cast.end)
            aimMark.setScale(max(4, radius * 0.8))
            aimMark.strokeColor = .white.withAlphaComponent(0.65)
            aimMark.lineWidth = 2 / aimMark.xScale
            aimMark.isHidden = false
            aimCatch = (cast.end, false)
        case nil:
            aimCatch = nil
            aimNode.strokeColor = Self.ropeColor.withAlphaComponent(0.25 * lit)
            aimNode.fillColor = Self.ropeColor.withAlphaComponent(0.07 * lit)
            aimMark.isHidden = true
        }
    }

    /// Crash Out: an arc round the pilot's ship, as full as the hit came to
    /// the limit, green to red. A full ring is a wreck; most of one says so.
    func showImpact(share: Double) {
        guard share >= 0.2 else { return }
        if let effects3D { return effects3D.impact(share: share) }
        let fill = min(1, share)
        let colour = SKColor(hue: CGFloat(0.33 * (1 - fill)), saturation: 0.95, brightness: 1, alpha: 1)
        let radius = max(14, 0.09 * pointsPerUnit)
        impactMeter.removeAllChildren()
        impactMeter.removeAllActions()
        impactMeter.alpha = 1
        let track = SKShapeNode(circleOfRadius: radius)
        track.strokeColor = SKColor.white.withAlphaComponent(0.18)
        track.lineWidth = 3
        impactMeter.addChild(track)
        let arc = CGMutablePath()
        arc.addArc(center: .zero, radius: radius, startAngle: .pi / 2, endAngle: .pi / 2 - 2 * .pi * CGFloat(fill), clockwise: true)
        let gauge = SKShapeNode(path: arc)
        gauge.strokeColor = colour
        gauge.lineWidth = 4
        gauge.lineCap = .round
        impactMeter.addChild(gauge)
        if share >= 0.8 && share < 1 {
            let label = SKLabelNode(text: "NEAR MISS \(Int((share * 100).rounded()))%")
            label.fontName = "Menlo-Bold"
            label.fontSize = 11
            label.fontColor = colour
            label.position = CGPoint(x: 0, y: radius + 8)
            impactMeter.addChild(label)
        }
        impactMeter.run(.sequence([.wait(forDuration: share >= 0.8 ? 1.0 : 0.55), .fadeOut(withDuration: 0.35)]))
    }

    /// Crash Out: the ship goes up in its own colour.
    func explode(at position: CGPoint, velocity: CGPoint, colour: SKColor) {
        if let effects3D { return effects3D.explode(at: world(position), velocity: world(velocity), colour: colour) }
        burst(at: position, intensity: 1, colour: colour)
        burst(at: position, intensity: 1, colour: SKColor(red: 1, green: 0.55, blue: 0.1, alpha: 1))
        let flash = SKShapeNode(circleOfRadius: 8)
        flash.fillColor = SKColor(red: 1, green: 0.8, blue: 0.3, alpha: 0.8)
        flash.strokeColor = .white
        flash.lineWidth = 2
        flash.position = position
        flash.zPosition = 20
        effectLayer.addChild(flash)
        flash.run(.sequence([
            .group([.scale(to: 4.5, duration: 0.45), .fadeOut(withDuration: 0.45)]),
            .removeFromParent(),
        ]))
        
        // Debris keeps the wreck's drift plus its own ejection impulse. There
        // is no gravity or drag here: every piece travels in a straight line
        // at constant speed while it tumbles.
        for _ in 0..<35 {
            let width = CGFloat.random(in: 2...8)
            let height = CGFloat.random(in: 2...8)
            let debris = SKShapeNode(rectOf: CGSize(width: width, height: height), cornerRadius: 1)
            let isShipColour = Bool.random()
            debris.fillColor = isShipColour ? colour : (Bool.random() ? .gray : SKColor(red: 1, green: 0.5, blue: 0.1, alpha: 1))
            debris.strokeColor = .clear
            debris.position = position
            debris.zPosition = 21
            effectLayer.addChild(debris)
            
            let angle = CGFloat.random(in: 0...(2 * .pi))
            let ejectionSpeed = CGFloat.random(in: 80...260)
            let duration = TimeInterval.random(in: 0.9...1.8)
            let drift = CGVector(
                dx: velocity.x + cos(angle) * ejectionSpeed,
                dy: velocity.y + sin(angle) * ejectionSpeed
            )

            let move = SKAction.move(by: drift, duration: duration)
            move.timingMode = .linear
            let spin = SKAction.rotate(byAngle: CGFloat.random(in: -15...15), duration: duration)
            let fade = SKAction.sequence([.wait(forDuration: duration * 0.65), .fadeOut(withDuration: duration * 0.35)])
            
            debris.run(.sequence([
                .group([move, spin, fade]),
                .removeFromParent()
            ]))
        }
    }

    /// Lip reconnects with the deck: a small puff, no HUD copy.
    func bermLipTouchdown(at position: CGPoint, world: SIMD2<Double>, peakHeight: Double, player: Bool) {
        let cap = configuration.shipRadius * TrackEngine.bermLipAirCap
        let norm = min(1, peakHeight / max(1e-6, cap))
        guard norm > 0.15 else { return }
        if player { FeedbackCenter.shared.ridgeBump(strength: 0.25 + norm * 0.2) }
        if let effects3D { return effects3D.puff(at: world, size: 0.9 + 0.5 * norm, alpha: 0.2, life: 0.3) }
        let puff = SKShapeNode(ellipseOf: CGSize(width: 10, height: 6))
        puff.fillColor = SKColor(white: 1, alpha: 0.14)
        puff.strokeColor = SKColor(white: 1, alpha: 0.35)
        puff.lineWidth = 1.2
        puff.position = position
        puff.zPosition = 16
        effectLayer.addChild(puff)
        puff.run(.sequence([
            .group([
                .scale(to: CGFloat(1.3 + norm * 0.5), duration: 0.16),
                .fadeOut(withDuration: 0.2),
            ]),
            .removeFromParent(),
        ]))
    }

    func kickerLaunchRing(at position: CGPoint, heading: CGFloat) {
        if let effects3D {
            return effects3D.ring(at: world(position), from: 0.8, to: 3.4, colour: SKColor(red: 1, green: 0.88, blue: 0.13, alpha: 1), life: 0.32)
        }
        let ring = SKShapeNode(circleOfRadius: 10)
        ring.strokeColor = SKColor(red: 1.0, green: 0.92, blue: 0.15, alpha: 0.9)
        ring.lineWidth = 2.5
        ring.fillColor = SKColor(red: 1.0, green: 0.85, blue: 0.1, alpha: 0.25)
        ring.position = position
        ring.zPosition = 18
        effectLayer.addChild(ring)
        ring.run(.sequence([
            .group([
                .scale(to: 3.2, duration: 0.32),
                .fadeOut(withDuration: 0.32)
            ]),
            .removeFromParent()
        ]))
    }

    func burst(at position: CGPoint, intensity: Double, colour: SKColor) {
        if let effects3D { return effects3D.burst(at: world(position), intensity: intensity, colour: colour) }
        let sparks = 4 + Int(8 * intensity)
        let reach = (0.035 + 0.11 * intensity) * pointsPerUnit
        let size = max(0.7, 0.007 * pointsPerUnit)
        for index in 0 ..< sparks {
            let spark = SKShapeNode(circleOfRadius: size)
            spark.fillColor = index.isMultiple(of: 3) ? .white : colour
            spark.strokeColor = .clear
            spark.position = position
            effectLayer.addChild(spark)
            let angle = Double(index) / Double(sparks) * 2 * .pi + .random(in: -0.3 ... 0.3)
            spark.run(.sequence([
                .group([
                    .move(by: CGVector(dx: cos(angle) * reach, dy: sin(angle) * reach), duration: 0.32),
                    .fadeOut(withDuration: 0.32),
                ]),
                .removeFromParent(),
            ]))
        }
    }

    /// A ship riding a rail heats it: a short stretch under the hull flashes
    /// white-hot and cools to orange behind it, brighter the faster it goes.
    func heat(under car: CarState, deformation: RailDeformation) {
        let placement = track.placement(of: car.position, near: car.sampleIndex, forkBranch: car.forkBranch)
        let side: RailSide = placement.offset >= 0 ? .left : .right
        let count = track.samples.count
        if let effects3D {
            let points = (-3 ... 3).map { track.railPoint(side, index: (placement.sampleIndex + $0 + count) % count, deformation: deformation) }
            return effects3D.rail(points, near: placement.sampleIndex - 3, side: side, colour: Self.dentColor, wide: 0.2, life: 0.6)
        }
        let path = CGMutablePath()
        path.addLines(between: (-3 ... 3).map {
            point(track.railPoint(side, index: (placement.sampleIndex + $0 + count) % count, deformation: deformation))
        })
        let glow = CGFloat(min(1, car.speed / max(configuration.terminalSpeed, 1e-6)))
        let lift = Self.lift(track.tier(placement.sampleIndex))
        let pair: (halo: SKShapeNode, core: SKShapeNode)
        if let free = heatPool.first(where: { $0.halo.parent == nil && $0.core.parent == nil }) {
            pair = free
        } else if heatPool.count < Self.heatPoolSize {
            let halo = SKShapeNode()
            halo.lineCap = .round
            halo.lineWidth = stroke(0.045, atLeast: 3)
            let core = SKShapeNode()
            core.lineCap = .round
            core.lineWidth = stroke(0.015, atLeast: 1.2)
            pair = (halo, core)
            heatPool.append(pair)
        } else {
            return
        }
        let (halo, core) = pair
        halo.removeAllActions()
        core.removeAllActions()
        halo.path = path
        core.path = path
        halo.alpha = 1
        core.alpha = 1
        halo.strokeColor = Self.dentColor.withAlphaComponent(0.3 + 0.35 * glow)
        halo.zPosition = 7 + lift
        core.strokeColor = SKColor(red: 1, green: 0.94, blue: 0.72, alpha: 0.55 + 0.45 * glow)
        core.zPosition = 7.1 + lift
        trackLayer.addChild(halo)
        trackLayer.addChild(core)
        halo.run(.sequence([.fadeOut(withDuration: 0.9), .removeFromParent()]))
        core.run(.sequence([.fadeOut(withDuration: 0.3), .removeFromParent()]))
    }

    /// A damage arc from the pool: a worn field used to make and tear down
    /// a shape node most frames, and the churn read as lag late in a race.
    /// With every arc in the pool still lit, this one goes unseen.
    func arc(at position: CGPoint, reach: CGFloat) {
        if let effects3D { return effects3D.arc(at: world(position), reach: Double(reach / pointsPerUnit) / configuration.shipRadius) }
        let bolt: SKShapeNode
        if let free = arcPool.first(where: { $0.parent == nil }) {
            bolt = free
        } else if arcPool.count < Self.arcPoolSize {
            bolt = SKShapeNode()
            bolt.strokeColor = Self.arcColor
            bolt.lineWidth = 0.8
            arcPool.append(bolt)
        } else {
            return
        }
        let path = CGMutablePath()
        let start = Double.random(in: 0 ..< 2 * .pi)
        path.move(to: position)
        for step in 1 ... 3 {
            let angle = start + .random(in: -0.7 ... 0.7)
            let hop = reach * CGFloat(step) / 3
            path.addLine(to: CGPoint(x: position.x + cos(angle) * hop, y: position.y + sin(angle) * hop))
        }
        bolt.removeAllActions()
        bolt.path = path
        bolt.alpha = 1
        effectLayer.addChild(bolt)
        bolt.run(.sequence([.fadeOut(withDuration: 0.12), .removeFromParent()]))
    }

    static let mendColor = SKColor(red: 0.25, green: 1, blue: 0.5, alpha: 1)

    /// Repair: a green ring swells off the hull and a plus lifts away from
    /// it. `big` is a lap's repair, a wider ring with three more plusses.
    /// Rare (a lap, or about each point of hull a quiet spell returns), so
    /// the nodes are made and dropped rather than pooled.
    func mend(at position: CGPoint, radius: CGFloat, big: Bool) {
        if let effects3D { return effects3D.mend(at: world(position), big: big) }
        let ring = SKShapeNode(circleOfRadius: radius * 1.1)
        ring.strokeColor = Self.mendColor
        ring.lineWidth = big ? 2.4 : 1.6
        ring.fillColor = Self.mendColor.withAlphaComponent(big ? 0.18 : 0.1)
        ring.glowWidth = big ? 5 : 2
        ring.position = position
        effectLayer.addChild(ring)
        ring.run(.sequence([
            .group([.scale(to: big ? 2.8 : 1.9, duration: 0.55), .fadeOut(withDuration: 0.55)]),
            .removeFromParent(),
        ]))
        let plus = CGMutablePath()
        let arm = radius * 0.34
        plus.move(to: CGPoint(x: -arm, y: 0)); plus.addLine(to: CGPoint(x: arm, y: 0))
        plus.move(to: CGPoint(x: 0, y: -arm)); plus.addLine(to: CGPoint(x: 0, y: arm))
        for index in 0 ..< (big ? 4 : 1) {
            let sparkle = SKShapeNode(path: plus)
            sparkle.strokeColor = Self.mendColor
            sparkle.lineWidth = big ? 2.2 : 1.8
            sparkle.lineCap = .round
            sparkle.glowWidth = 2
            let spread = big ? CGFloat(index) - 1.5 : 0
            sparkle.position = CGPoint(x: position.x + spread * radius * 0.7, y: position.y)
            effectLayer.addChild(sparkle)
            sparkle.run(.sequence([
                .group([
                    .moveBy(x: spread * radius * 0.4, y: radius * (2.2 + 0.4 * CGFloat(index % 2)), duration: 0.8),
                    .fadeOut(withDuration: 0.8),
                ]),
                .removeFromParent(),
            ]))
        }
    }

    /// A smoke puff from the pool; every ship is the same size, so one
    /// circle serves them all and no puff is ever shaped twice.
    func smoke(at position: CGPoint, radius: CGFloat) {
        if let effects3D { return effects3D.puff(at: world(position)) }
        if smokeRadius != radius {
            smokePool.forEach { $0.removeFromParent() }
            smokePool = []
            smokeRadius = radius
        }
        let puff: SKShapeNode
        if let free = smokePool.first(where: { $0.parent == nil }) {
            puff = free
        } else if smokePool.count < Self.smokePoolSize {
            puff = SKShapeNode(circleOfRadius: radius * 0.6)
            puff.fillColor = SKColor(white: 0.55, alpha: 0.35)
            puff.strokeColor = .clear
            smokePool.append(puff)
        } else {
            return
        }
        puff.removeAllActions()
        puff.setScale(1)
        puff.alpha = 1
        puff.position = position
        effectLayer.addChild(puff)
        puff.run(.sequence([
            .group([.scale(to: 2.6, duration: 0.7), .fadeOut(withDuration: 0.7)]),
            .removeFromParent(),
        ]))
    }

    /// The pull arrow: an arrow a hull and a half long, pointing +x, that
    /// `showPull` turns the way the slope under the pilot pulls.
    func buildPullArrow() {
        let radius = CGFloat(configuration.shipRadius) * pointsPerUnit
        let path = CGMutablePath()
        let tail = radius * 1.5
        let tip = radius * 3.4
        let head = radius * 0.7
        path.move(to: CGPoint(x: tail, y: 0))
        path.addLine(to: CGPoint(x: tip, y: 0))
        path.move(to: CGPoint(x: tip - head, y: head))
        path.addLine(to: CGPoint(x: tip, y: 0))
        path.addLine(to: CGPoint(x: tip - head, y: -head))
        pullArrow.path = path
        pullArrow.strokeColor = Self.slopeColor
        pullArrow.lineWidth = max(2, radius * 0.22)
        pullArrow.lineCap = .round
        pullArrow.lineJoin = .round
        pullArrow.zPosition = 20
        pullArrow.isHidden = true
        if pullArrow.parent == nil { effectLayer.addChild(pullArrow) }
    }

    /// On a slope, the pilot's ship wears an arrow pointing the exact way
    /// it is being pulled, brighter and longer the harder the pull; off
    /// one, nothing. The road's chevrons say the same from above, but the
    /// arrow is on the ship, whatever the zoom.
    func showPull(under car: CarState) {
        let sample = min(max(0, car.sampleIndex), track.samples.count - 1)
        let pull = track.slopeVector(at: sample)
        let felt = simd_length(pull)
        guard felt > 0.05, !car.wrecked else {
            pullArrow.isHidden = true
            return
        }
        pullArrow.isHidden = false
        pullArrow.position = point(car.position)
        pullArrow.zRotation = CGFloat(atan2(pull.y, pull.x))
        let share = CGFloat(min(1, felt))
        pullArrow.setScale(0.75 + 0.45 * share)
        pullArrow.alpha = 0.45 + 0.5 * share
    }

    // MARK: Counter-burn

    static let counterBurnFlareSeconds = 0.35
    /// The everyday jet, against the hull, is nearly as long as the old
    /// counter-burn jet (Ian 2026-12-21: "almost like as big as it is when it
    /// does the counter turn"): 2.3x the old cruise length, 1.2x as wide.
    static let cruiseFlameLength: CGFloat = 2.3
    static let cruiseFlameWidth: CGFloat = 1.2
    /// How much longer the jet draws through a counter-burn, on top of the
    /// bigger cruise jet: 2.3 x 1.3 = 3.0x the old cruise length, a touch past
    /// the old 2.8x burst, so the burst still reads (with the ring and the
    /// 1.35x width flare).
    static let counterBurnStretch: CGFloat = 1.3

    /// A counter-burn's kick: a bright ring thrown off the tail as the
    /// flame doubles for a moment (the flame itself in `update`).
    func flareCounterBurn(at position: CGPoint, heading: CGFloat, tint: SKColor, radius: CGFloat) {
        if let effects3D {
            let tail = CGPoint(x: position.x - cos(heading) * radius * 1.4, y: position.y - sin(heading) * radius * 1.4)
            return effects3D.ring(at: world(tail), from: 1.2, to: 3.1, colour: .white, fill: 0.04, life: Self.counterBurnFlareSeconds)
        }
        let ring = SKShapeNode(circleOfRadius: radius * 1.2)
        ring.strokeColor = .white
        ring.glowWidth = 3
        ring.lineWidth = 2
        ring.fillColor = tint.withAlphaComponent(0.25)
        ring.position = CGPoint(x: position.x - cos(heading) * radius * 1.4, y: position.y - sin(heading) * radius * 1.4)
        ring.zPosition = 30
        actorLayer.addChild(ring)
        let grow = SKAction.scale(to: 2.6, duration: Self.counterBurnFlareSeconds)
        grow.timingMode = .easeOut
        ring.run(.sequence([.group([grow, .fadeOut(withDuration: Self.counterBurnFlareSeconds)]), .removeFromParent()]))
    }
}
