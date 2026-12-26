import SceneKit
import SwiftUI
import UIKit
import WARBLECore
import simd

/// The real 3D race view, phase 1 (Ian 2026-12-25: "I don't want faked. I
/// want real."). The track is an actual mesh built from the simulation's own
/// geometry, the ships are solid models, and a camera tilted
/// `Race3DStage.tiltDegrees` from straight down looks at them. Nothing is
/// drawn on to suggest height: a slope is lower because its vertices are.
///
/// `Race3DSurface` is the shape of the road, `Race3DCourse` the road and
/// every feature on it (phase 2), and this file the stage they stand on:
/// ships, camera, light and sky.
///
/// Drawing only. It reads `TrackGeometry`, `TrackConfiguration` and each
/// frame's `TrackState`, and never writes to any of them, so physics, the
/// wire and the fingerprints do not move. Off unless `warble.view3D` is set;
/// the SpriteKit scene still runs underneath (it gates the start and owns
/// the effects, which are not in 3D yet).

// MARK: - The stage

@MainActor
final class Race3DStage {
    /// Camera tilt from straight down, through a long lens (Ian 2026-12-25,
    /// off the look sheet: "I like the 45 degrees", "long lens no blur").
    static let tiltDegrees = 45.0
    /// Ian 2026-12-25: "give me an angle and zoom slider".
    static let angleKey = "warble.view3DAngle2", zoomKey = "warble.view3DZoom2"
    static let angleRange = 0.0 ... 60.0, zoomRange = 0.5 ... 2.5
    private static func preference(_ key: String, _ stock: Double, in range: ClosedRange<Double>) -> Double {
        guard UserDefaults.standard.object(forKey: key) != nil else { return stock }
        return min(range.upperBound, max(range.lowerBound, UserDefaults.standard.double(forKey: key)))
    }
    /// Scene units per world unit, so a ship is a few units across.
    static let scale = 100.0
    /// Camera distance from the ship it follows, in ship radii.
    static let cameraDistance = 150.0
    static let fieldOfView = 13.1
    /// The sun shines this way: low across the road from the camera's left,
    /// so slopes and banks take light on one side and lose it on the other.
    static let sunlight = simd_normalize(SIMD3<Float>(0.85, 0.3, -0.6))

    let scene = SCNScene()
    let cameraNode = SCNNode()
    private let trackNode = SCNNode()
    private let shipLayer = SCNNode()
    private let sun = SCNNode()
    private let skyNode = SCNNode()
    private let lightNode = SCNNode()
    private var lightMaterial: SCNMaterial?
    private let bolts = SCNNode(), beams = SCNNode()
    private var course: Race3DCourse?
    private var laying: Task<Void, Never>?
    private var ledColours: [SIMD3<Float>] = []
    private var builtKey = ""
    private var ships: [(node: SCNNode, flame: SCNNode, light: SCNNode, unit: Float, hull: Hull, tint: Int)] = []
    private var focus: SIMD3<Float>?
    /// The pilot's own shape, drawn over whatever hides them.
    private var ghost = SCNNode()

    init() {
        scene.background.contents = UIColor(red: 0.024, green: 0.027, blue: 0.047, alpha: 1)
        scene.rootNode.addChildNode(skyNode)
        scene.rootNode.addChildNode(trackNode)
        lightNode.castsShadow = false
        lightNode.renderingOrder = 90
        scene.rootNode.addChildNode(lightNode)
        scene.rootNode.addChildNode(bolts)
        scene.rootNode.addChildNode(beams)
        scene.rootNode.addChildNode(shipLayer)

        let camera = SCNCamera()
        camera.fieldOfView = Self.fieldOfView
        camera.zNear = 10
        camera.zFar = 6000
        cameraNode.camera = camera
        cameraNode.eulerAngles.x = Float(Self.tiltDegrees * .pi / 180)
        scene.rootNode.addChildNode(cameraNode)

        let ambient = SCNNode()
        ambient.light = SCNLight()
        ambient.light?.type = .ambient
        ambient.light?.intensity = 150
        ambient.light?.color = UIColor(red: 0.75, green: 0.85, blue: 1, alpha: 1)
        scene.rootNode.addChildNode(ambient)

        // A weak cool light from the other side, so a shaded face still has a shape.
        let fill = SCNNode()
        fill.light = SCNLight()
        fill.light?.type = .directional
        fill.light?.intensity = 220
        fill.light?.color = UIColor(red: 0.55, green: 0.7, blue: 1, alpha: 1)
        fill.look(at: SCNVector3(-0.7, 0.5, -0.7), up: SCNVector3(0, 1, 0), localFront: SCNVector3(0, 0, -1))
        scene.rootNode.addChildNode(fill)

        let light = SCNLight()
        light.type = .directional
        light.intensity = 1500
        light.color = UIColor(red: 1, green: 0.95, blue: 0.87, alpha: 1)
        light.maximumShadowDistance = 4000
        light.castsShadow = true
        light.shadowColor = UIColor(white: 0, alpha: 0.55)
        light.shadowRadius = 4
        light.shadowSampleCount = 8
        light.shadowMapSize = CGSize(width: 2048, height: 2048)
        light.orthographicScale = 60
        light.automaticallyAdjustsShadowProjection = true
        sun.light = light
        sun.look(at: SCNVector3(Self.sunlight.x, Self.sunlight.y, Self.sunlight.z), up: SCNVector3(0, 1, 0), localFront: SCNVector3(0, 0, -1))
        scene.rootNode.addChildNode(sun)
    }

    /// Forget the built track; the next frame lays it again.
    func invalidate() { builtKey = "" }

    /// What the 2D scene's lights are doing under the ships this frame.
    struct Lights {
        var field: LEDField
        var offsets: [Double]
        var lanes: [Int]
    }

    /// Draw one frame of the race.
    func show(_ state: TrackState, track: TrackGeometry, configuration: TrackConfiguration, hulls: [Hull], colorSeat: Int, lights: Lights, aim: SIMD2<Double>?) {
        let key = "\(track.id)|\(track.samples.count)|\(track.totalLength)|\(configuration.shipRadius)"
        if key != builtKey {
            builtKey = key
            // The same track again (Race Again, the next round): keep it.
            if course?.track != track || course?.configuration != configuration {
                build(track: track, configuration: configuration)
            }
            focus = nil
            ships = []
        }
        guard let course else { return }
        let surface = course.surface
        if ships.count != state.cars.count || zip(ships, state.cars.indices).contains(where: { ship, car in
            ship.hull != Self.hull(car, hulls, colorSeat) || ship.tint != OnlineSeating.localCar(car, seat: colorSeat)
        }) {
            buildShips(count: state.cars.count, hulls: hulls, colorSeat: colorSeat, radius: configuration.shipRadius)
        }
        let s = Self.scale
        let count = track.samples.count
        for (index, car) in state.cars.enumerated() where index < ships.count {
            let ship = ships[index]
            let i = min(max(0, car.sampleIndex), count - 1)
            let offset = Self.offset(of: car, at: i, on: surface)
            let air = car.bermAirborne?.height ?? 0
            let ground = surface.ride(i, offset)
            let up = air > 0 ? SIMD3<Double>(0, 0, 1) : surface.normal(i, offset)
            let nose = SIMD3(cos(car.heading), sin(car.heading), 0)
            let forward = simd_normalize(nose - up * simd_dot(nose, up))
            let across = simd_cross(forward, up)
            // The hull's own magnets carry it: its zero is the road.
            let lift = ground + air + configuration.shipRadius * 0.04
            var transform = matrix_identity_float4x4
            transform.columns.0 = SIMD4(SIMD3<Float>(across), 0)
            transform.columns.1 = SIMD4(SIMD3<Float>(forward), 0)
            transform.columns.2 = SIMD4(SIMD3<Float>(up), 0)
            transform.columns.3 = SIMD4(Float(car.position.x * s), Float(car.position.y * s), Float(lift * s), 1)
            ship.node.simdTransform = transform
            ship.node.opacity = car.wrecked ? 0.35 : 1
            ship.flame.isHidden = !car.thrusting || car.wrecked
            // The magnets' light stays on the road and dies as a ship leaves it.
            let hold = max(0, 1 - air / (configuration.shipRadius * 1.5))
            ship.light.isHidden = car.wrecked || hold <= 0
            ship.light.opacity = hold
            ship.light.simdPosition.z = 0.6 - Float(air * s) / ship.unit
            ship.light.renderingOrder = Race3DCourse.order(tier: track.tier(i), paint: true) + 2
        }
        // The camera rides behind and above the pilot's ship.
        if let pilot = state.cars.first {
            let i = min(max(0, pilot.sampleIndex), count - 1)
            let target = SIMD3<Float>(Float(pilot.position.x * s), Float(pilot.position.y * s), Float(surface.base[i] * s))
            let eased = focus.map { $0 + (target - $0) * 0.2 } ?? target
            focus = eased
            let tilt = Float(Self.preference(Self.angleKey, Self.tiltDegrees, in: Self.angleRange) * .pi / 180)
            cameraNode.eulerAngles.x = tilt
            // Zoom is the lens, not the distance: a nearer camera would fly
            // into the high roads of a tall track.
            let zoom = Self.preference(Self.zoomKey, 1, in: Self.zoomRange)
            cameraNode.camera?.fieldOfView = CGFloat(2 * atan(tan(Self.fieldOfView * .pi / 360) / zoom) * 180 / .pi)
            let reach = Float(Self.cameraDistance * configuration.shipRadius * s)
            cameraNode.simdPosition = eased + SIMD3(0, -sin(tilt) * reach, cos(tilt) * reach)
            sun.simdPosition = eased - Self.sunlight * reach

            // A road over the pilot turns to glass until they are out from
            // under it.
            let over = course.covering(pilot.position, at: i, tilt: Double(tilt))
            for (index, span) in course.spans.enumerated() {
                let goal: CGFloat = over.contains(index) ? 0.28 : 1
                let now = span.node.opacity
                if now != goal { span.node.opacity = abs(goal - now) < 0.02 ? goal : now + (goal - now) * 0.2 }
            }
            // Behind their own berm the pilot's ship shows through as a shape.
            let lift = surface.ride(i, Self.offset(of: pilot, at: i, on: surface)) + configuration.shipRadius * 0.5
            let hidden = !pilot.wrecked && course.hides(pilot.position, at: i, lift: lift, tilt: Double(tilt))
            ghost.opacity += ((hidden ? 0.45 : 0) - ghost.opacity) * 0.25
        }
        showWeapons(state, aim: aim, on: surface, radius: configuration.shipRadius, hulls: hulls, colorSeat: colorSeat)
        let lit = course.lights(lights.field, offsets: lights.offsets, lanes: lights.lanes, colours: ledColours)
        let glow = lit.isEmpty ? nil : lit.geometry(.paint)
        // One material for every frame's mesh, so nothing is set up again.
        if lightMaterial == nil { lightMaterial = glow?.firstMaterial }
        if let lightMaterial { glow?.materials = [lightMaterial] }
        lightNode.geometry = glow
    }

    /// How far across the road a ship is, from where it is: `railOffset` is
    /// zero until the first tick, which sank a staged ship into a bank.
    private static func offset(of car: CarState, at i: Int, on surface: Race3DSurface) -> Double {
        let sample = surface.track.samples[i]
        return min(surface.left[i], max(-surface.right[i], simd_dot(car.position - sample.point, sample.normal)))
    }

    // MARK: Weapons

    /// Bolts and beams as thin lasers: a white core in a coloured glow (9B).
    /// `aim` is where the pilot's held beam reaches while it holds nothing.
    private func showWeapons(_ state: TrackState, aim: SIMD2<Double>?, on surface: Race3DSurface, radius: Double, hulls: [Hull], colorSeat: Int) {
        let s = Self.scale, r = Float(radius * s), count = surface.track.samples.count
        func place(_ p: SIMD2<Double>, near i: Int) -> SIMD3<Float> {
            let i = min(max(0, i), count - 1), sample = surface.track.samples[i]
            let offset = min(surface.left[i], max(-surface.right[i], simd_dot(p - sample.point, sample.normal)))
            return SIMD3(Float(p.x * s), Float(p.y * s), Float((surface.ride(i, offset) + radius * 0.7) * s))
        }
        for (k, bolt) in state.bolts.enumerated() {
            let speed = simd_length(bolt.velocity)
            let along = speed > 1e-6 ? bolt.velocity / speed * radius * 1.6 : SIMD2(radius, 0)
            let primary = Self.hull(bolt.owner, hulls, colorSeat).look.primary
            Self.laser(bolts, k, from: place(bolt.position - along, near: bolt.sampleIndex), to: place(bolt.position + along, near: bolt.sampleIndex),
                       thick: r * 0.08, glow: UIColor(red: primary.x, green: primary.y, blue: primary.z, alpha: 1), opacity: 1)
        }
        Self.trim(bolts, to: state.bolts.count)
        let cyan = UIColor(red: 0.1, green: 0.8, blue: 1, alpha: 1)
        var used = 0
        for rope in state.ropes where state.cars.indices.contains(rope.owner) {
            let owner = state.cars[rope.owner], end: SIMD3<Float>
            switch rope.target {
            case .car(let target):
                guard state.cars.indices.contains(target) else { continue }
                end = place(state.cars[target].position, near: state.cars[target].sampleIndex)
            case .wall(let anchor):
                end = place(anchor, near: surface.track.placement(of: anchor, near: owner.sampleIndex).sampleIndex)
            }
            Self.laser(beams, used, from: place(owner.position, near: owner.sampleIndex), to: end, thick: r * 0.06, glow: cyan, opacity: 1)
            used += 1
        }
        if let aim, let pilot = state.cars.first {
            Self.laser(beams, used, from: place(pilot.position, near: pilot.sampleIndex),
                       to: place(aim, near: surface.track.placement(of: aim, near: pilot.sampleIndex).sampleIndex), thick: r * 0.04, glow: cyan, opacity: 0.45)
            used += 1
        }
        Self.trim(beams, to: used)
    }

    /// Stretches the `k`th laser under `layer` between two points, making it
    /// the first time that many are up at once.
    private static func laser(_ layer: SCNNode, _ k: Int, from a: SIMD3<Float>, to b: SIMD3<Float>, thick: Float, glow: UIColor, opacity: CGFloat) {
        while layer.childNodes.count <= k {
            let node = SCNNode()
            for wide in [1.0, 2.8] {
                let rod = SCNCylinder(radius: wide, height: 1)
                rod.radialSegmentCount = 8
                rod.firstMaterial?.lightingModel = .constant
                if wide > 1 {
                    rod.firstMaterial?.blendMode = .add
                    rod.firstMaterial?.transparency = 0.6
                    rod.firstMaterial?.writesToDepthBuffer = false
                } else {
                    rod.firstMaterial?.diffuse.contents = UIColor.white
                }
                let part = SCNNode(geometry: rod)
                part.castsShadow = false
                part.renderingOrder = 80
                node.addChildNode(part)
            }
            layer.addChildNode(node)
        }
        let node = layer.childNodes[k], run = b - a, length = simd_length(run)
        node.isHidden = length < 0.01
        guard !node.isHidden else { return }
        node.opacity = opacity
        let shine = node.childNodes[1].geometry?.firstMaterial?.diffuse
        if shine?.contents as? UIColor != glow { shine?.contents = glow }
        let along = run / length
        let side = simd_normalize(simd_cross(along, abs(along.z) < 0.9 ? SIMD3(0, 0, 1) : SIMD3(1, 0, 0))), up = simd_cross(side, along)
        node.simdTransform = simd_float4x4(SIMD4(side * thick, 0), SIMD4(run, 0), SIMD4(up * thick, 0), SIMD4((a + b) / 2, 1))
    }

    private static func trim(_ layer: SCNNode, to used: Int) {
        for (k, node) in layer.childNodes.enumerated() where k >= used { node.isHidden = true }
    }

    private static func hull(_ car: Int, _ hulls: [Hull], _ colorSeat: Int) -> Hull {
        hulls.indices.contains(car) ? hulls[car] : Hull.forCar(OnlineSeating.localCar(car, seat: colorSeat))
    }

    // MARK: Track

    /// Lays the course off the main thread: a long track is a few hundred
    /// thousand vertices, and the lights are already counting.
    private func build(track: TrackGeometry, configuration: TrackConfiguration) {
        laying?.cancel()
        course = nil
        focus = nil
        trackNode.childNodes.forEach { $0.removeFromParentNode() }
        lightNode.geometry = nil
        let inks = Race3DInks()
        ledColours = TrackScene.ledColours.map(Race3DMesh.rgb)
        // The 2D slope trail is darker than its road; on a lit one it read as soot.
        ledColours[TrackScene.LED.slope.rawValue] = Race3DMesh.rgb(FeatureInk.lifted(FeatureInk.slope, by: 0.45))
        hangSky(track: track)
        let key = builtKey, scale = Self.scale
        laying = Task { [weak self] in
            let laid = await Task.detached(priority: .userInitiated) {
                Race3DCourse(track: track, configuration: configuration, scale: scale, inks: inks)
            }.value
            guard let self, !Task.isCancelled, self.builtKey == key else { return }
            self.course = laid
            self.trackNode.addChildNode(laid.root)
            self.hangLandmarks(track: track, below: laid.floor)
        }
    }

    // MARK: Sky

    /// The track's own sky, on the glass behind everything.
    private func hangSky(track: TrackGeometry) {
        skyNode.childNodes.forEach { $0.removeFromParentNode() }
        let scenery = track.scenery
        let size = CGSize(width: 960, height: 540)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        format.opaque = true
        scene.background.contents = UIGraphicsImageRenderer(size: size, format: format).image { context in
            SceneryArt.background(scenery.theme).setFill()
            context.fill(CGRect(origin: .zero, size: size))
            SceneryArt.sky(scenery, size: size)?.draw(in: CGRect(origin: .zero, size: size))
            SceneryArt.starField(scenery, size: size, scale: 2)?.draw(in: CGRect(origin: .zero, size: size))
        }
    }

    private static func onBlack(_ image: UIImage) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = image.scale
        format.opaque = true
        return UIGraphicsImageRenderer(size: image.size, format: format).image { context in
            UIColor.black.setFill()
            context.fill(CGRect(origin: .zero, size: image.size))
            image.draw(at: .zero)
        }
    }

    /// The landmarks and the ground's dot grid, really below the road, so
    /// they slide past slower than it does.
    private func hangLandmarks(track: TrackGeometry, below floor: Float) {
        let s = Self.scale
        func plane(_ width: CGFloat, _ height: CGFloat, _ contents: Any, at place: SIMD3<Float>, order: Int) -> SCNNode {
            let plane = SCNPlane(width: width, height: height)
            plane.firstMaterial?.lightingModel = .constant
            plane.firstMaterial?.diffuse.contents = contents
            plane.firstMaterial?.writesToDepthBuffer = false
            let node = SCNNode(geometry: plane)
            node.simdPosition = place
            node.castsShadow = false
            node.renderingOrder = order
            skyNode.addChildNode(node)
            return node
        }
        let drop = floor - 60
        for landmark in track.scenery.landmarks {
            let side = CGFloat(landmark.size) * SceneryArt.scale(landmark.kind) * SceneryArt.extent(landmark.kind) * 2 * CGFloat(s)
            guard side > 1 else { continue }
            let art = SceneryArt.image(landmark.kind, hue: landmark.hue, pixels: 768)
            // SceneKit blends in linear light, which swells a soft glow into a
            // hard disc. Things that shine are added to the sky instead.
            let shines = switch landmark.kind {
            case .sun, .nebula, .galaxy, .pulsar, .cluster, .comet, .wormhole: true
            default: false
            }
            let node = plane(side, side, shines ? Self.onBlack(art) : art,
                             at: SIMD3(Float(landmark.position.x * s), Float(landmark.position.y * s), drop), order: -10)
            if shines { node.geometry?.firstMaterial?.blendMode = .add }
            node.eulerAngles.z = Float(landmark.turn)
            node.opacity = SceneryArt.alpha(landmark.kind)
        }
        guard FeatureInk.look.grid else { return }
        var low = SIMD2<Double>(repeating: .greatestFiniteMagnitude), high = -low
        for sample in track.samples { low = simd_min(low, sample.point); high = simd_max(high, sample.point) }
        let step = 0.25, pad = 4.0
        let cells = ((high - low + 2 * pad) / step).rounded(.up)
        let dot = UIGraphicsImageRenderer(size: CGSize(width: 64, height: 64)).image { context in
            UIColor(white: 1, alpha: 0.14).setFill()
            context.fill(CGRect(x: 30.5, y: 30.5, width: 3, height: 3))
        }
        let middle = (low + high) / 2
        let grid = plane(CGFloat(cells.x * step * s), CGFloat(cells.y * step * s), dot,
                         at: SIMD3(Float(middle.x * s), Float(middle.y * s), floor - Race3DCourse.groundDrop), order: -9)
        if let diffuse = grid.geometry?.firstMaterial?.diffuse {
            diffuse.wrapS = .repeat
            diffuse.wrapT = .repeat
            diffuse.mipFilter = .linear
            diffuse.contentsTransform = SCNMatrix4MakeScale(Float(cells.x), Float(cells.y), 1)
        }
    }

    // MARK: Ships

    private func buildShips(count: Int, hulls: [Hull], colorSeat: Int, radius: Double) {
        shipLayer.childNodes.forEach { $0.removeFromParentNode() }
        ships = (0 ..< count).map { car in
            let hull = Self.hull(car, hulls, colorSeat)
            let hostCar = OnlineSeating.localCar(car, seat: colorSeat)
            let tint = ShipPalette.sk(hostCar)
            // The workbench build is on the pilot's own ship, on their screen only.
            let model = Race3DHull(hull, build: car == 0 ? HullBuildStore.shared.equipped : nil)
            let extent = max(1, model.outline.map { max(abs($0.x), abs($0.y)) }.max() ?? 1)
            let k = Float(radius * HullBank.visualScale * Self.scale) / extent
            let body = SCNNode(), node = model.body(tint: tint)
            node.simdScale = SIMD3(repeating: k)
            body.addChildNode(node)
            let flame = model.flame(), light = model.magnetLight(tint: tint)
            node.addChildNode(flame)
            node.addChildNode(light)

            if car == 0 {
                let path = UIBezierPath()
                for (k, p) in model.outline.enumerated() {
                    let at = CGPoint(x: CGFloat(p.x), y: CGFloat(p.y))
                    if k == 0 { path.move(to: at) } else { path.addLine(to: at) }
                }
                path.close()
                let shape = SCNShape(path: path, extrusionDepth: 0)
                shape.firstMaterial?.lightingModel = .constant
                shape.firstMaterial?.diffuse.contents = tint
                shape.firstMaterial?.isDoubleSided = true
                shape.firstMaterial?.readsFromDepthBuffer = false
                shape.firstMaterial?.writesToDepthBuffer = false
                ghost = SCNNode(geometry: shape)
                ghost.castsShadow = false
                ghost.renderingOrder = 95
                ghost.opacity = 0
                node.addChildNode(ghost)
                let ring = SCNTorus(ringRadius: CGFloat(extent) * 1.25, pipeRadius: 0.6)
                ring.firstMaterial?.lightingModel = .constant
                ring.firstMaterial?.diffuse.contents = UIColor(red: 0.3, green: 0.86, blue: 1, alpha: 0.7)
                let ringNode = SCNNode(geometry: ring)
                // A torus lies in x-z: stand it up into the hull's x-y plane.
                ringNode.eulerAngles.x = .pi / 2
                ringNode.simdPosition = SIMD3(0, 0, 0.5)
                ringNode.castsShadow = false
                node.addChildNode(ringNode)
            }
            shipLayer.addChildNode(body)
            return (body, flame, light, k, hull, hostCar)
        }
    }
}

// MARK: - The view

/// The SceneKit view laid over the SpriteKit race while the 3D view is on.
struct Race3DView: UIViewRepresentable {
    let scene: TrackScene
    var onlineFrameRate: Int? = nil

    func makeUIView(context: Context) -> SCNView {
        let stage = scene.stage3D ?? Race3DStage()
        scene.stage3D = stage
        let view = SCNView()
        view.scene = stage.scene
        view.pointOfView = stage.cameraNode
        view.antialiasingMode = .multisampling4X
        view.backgroundColor = .black
        view.isUserInteractionEnabled = false
        view.rendersContinuously = true
        view.isPlaying = true
        applyFrameRate(to: view)
        scene.showStage3D()
        return view
    }

    func updateUIView(_ view: SCNView, context: Context) {
        applyFrameRate(to: view)
        if scene.stage3D == nil, let stage = context.coordinator.stage {
            scene.stage3D = stage
        }
        context.coordinator.stage = scene.stage3D
    }

    static func dismantleUIView(_ view: SCNView, coordinator: Coordinator) {
        view.isPlaying = false
        coordinator.owner?.stage3D = nil
    }

    func makeCoordinator() -> Coordinator { Coordinator(owner: scene) }

    final class Coordinator {
        weak var owner: TrackScene?
        var stage: Race3DStage?
        init(owner: TrackScene) { self.owner = owner }
    }

    private func applyFrameRate(to view: SCNView) {
        if let onlineFrameRate {
            view.preferredFramesPerSecond = OnlineFrameRate.effective(chosen: onlineFrameRate, lowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled)
        } else {
            view.preferredFramesPerSecond = ProcessInfo.processInfo.isLowPowerModeEnabled ? 60 : 120
        }
    }
}

/// The 3D camera's two sliders, in Player Settings and over a paused race.
struct Race3DCameraSliders: View {
    @AppStorage(Race3DStage.angleKey) private var angle = Race3DStage.tiltDegrees
    @AppStorage(Race3DStage.zoomKey) private var zoom = 1.0
    var details = true

    var body: some View {
        TuningSlider(title: "3D Camera Angle", value: $angle, range: Race3DStage.angleRange, step: 1,
                     readout: { "\(Int($0.rounded()))°" },
                     detail: details ? "0° looks straight down. More leans the camera back and shows more height." : nil)
        TuningSlider(title: "3D Camera Zoom", value: $zoom, range: Race3DStage.zoomRange, step: 0.05,
                     readout: { $0.formatted(.number.precision(.fractionLength(2))) + "×" },
                     detail: details ? "Higher is closer to your ship." : nil)
    }
}

/// The sliders over the paused race itself, so each drag shows at once.
struct Race3DCameraPanel: View {
    let redraw: () -> Void
    let done: () -> Void
    @AppStorage(Race3DStage.angleKey) private var angle = Race3DStage.tiltDegrees
    @AppStorage(Race3DStage.zoomKey) private var zoom = 1.0

    var body: some View {
        HStack(spacing: 20) {
            Race3DCameraSliders(details: false)
            Button("Reset") { angle = Race3DStage.tiltDegrees; zoom = 1 }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("camera-3d-reset")
            Button("Done", action: done)
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("camera-3d-done")
        }
        .font(.subheadline.weight(.semibold))
        .tint(.cyan)
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .background(.black.opacity(0.8), in: RoundedRectangle(cornerRadius: 18))
        .frame(maxWidth: 720)
        .onChange(of: angle) { redraw() }
        .onChange(of: zoom) { redraw() }
    }
}

extension TrackScene {
    /// Hand the 3D stage this frame, if the 3D view is up.
    func showStage3D() {
        guard let stage3D, let snapshot else { return }
        stage3D.show(snapshot, track: track, configuration: configuration, hulls: hulls, colorSeat: colorSeat,
                     lights: .init(field: ledField, offsets: ledOffset, lanes: ledLane), aim: beamOn ? aimEnd : nil)
    }
}
