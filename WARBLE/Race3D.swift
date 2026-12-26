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
    /// Camera tilt from straight down (Ian 2026-12-25: 35 was too much, more
    /// top-down; much under 20 and heights stop showing).
    static let tiltDegrees = 20.0
    /// Ian 2026-12-25: "give me an angle and zoom slider".
    static let angleKey = "warble.view3DAngle1", zoomKey = "warble.view3DZoom1"
    static let angleRange = 0.0 ... 60.0, zoomRange = 0.5 ... 2.5
    private static func preference(_ key: String, _ stock: Double, in range: ClosedRange<Double>) -> Double {
        guard UserDefaults.standard.object(forKey: key) != nil else { return stock }
        return min(range.upperBound, max(range.lowerBound, UserDefaults.standard.double(forKey: key)))
    }
    /// Scene units per world unit, so a ship is a few units across.
    static let scale = 100.0
    /// Camera distance from the ship it follows, in ship radii.
    static let cameraDistance = 50.0
    static let fieldOfView = 38.0

    let scene = SCNScene()
    let cameraNode = SCNNode()
    private let trackNode = SCNNode()
    private let shipLayer = SCNNode()
    private let sun = SCNNode()
    private let skyNode = SCNNode()
    private let lightNode = SCNNode()
    private var lightMaterial: SCNMaterial?
    private let pullArrow = SCNNode()
    private var course: Race3DCourse?
    private var laying: Task<Void, Never>?
    private var ledColours: [SIMD3<Float>] = []
    private var builtKey = ""
    private var ships: [(node: SCNNode, flame: SCNNode, light: SCNNode, unit: Float, hull: Hull, tint: Int)] = []
    private var focus: SIMD3<Float>?

    init() {
        scene.background.contents = UIColor(red: 0.024, green: 0.027, blue: 0.047, alpha: 1)
        scene.rootNode.addChildNode(skyNode)
        scene.rootNode.addChildNode(trackNode)
        lightNode.castsShadow = false
        lightNode.renderingOrder = 90
        scene.rootNode.addChildNode(lightNode)
        pullArrow.castsShadow = false
        pullArrow.isHidden = true
        scene.rootNode.addChildNode(pullArrow)
        scene.rootNode.addChildNode(shipLayer)

        let camera = SCNCamera()
        camera.fieldOfView = Self.fieldOfView
        camera.zNear = 1
        camera.zFar = 6000
        cameraNode.camera = camera
        cameraNode.eulerAngles.x = Float(Self.tiltDegrees * .pi / 180)
        scene.rootNode.addChildNode(cameraNode)

        let ambient = SCNNode()
        ambient.light = SCNLight()
        ambient.light?.type = .ambient
        ambient.light?.intensity = 420
        scene.rootNode.addChildNode(ambient)

        let light = SCNLight()
        light.type = .directional
        light.intensity = 900
        light.castsShadow = true
        light.shadowColor = UIColor(white: 0, alpha: 0.55)
        light.shadowRadius = 4
        light.shadowSampleCount = 8
        light.shadowMapSize = CGSize(width: 2048, height: 2048)
        light.orthographicScale = 60
        light.automaticallyAdjustsShadowProjection = true
        sun.light = light
        // From the upper left of the screen, well above the road.
        sun.look(at: SCNVector3(0.55, -0.45, -1), up: SCNVector3(0, 1, 0), localFront: SCNVector3(0, 0, -1))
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
    func show(_ state: TrackState, track: TrackGeometry, configuration: TrackConfiguration, hulls: [Hull], colorSeat: Int, lights: Lights) {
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
            let ground = surface.height(i, offset)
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
            sun.simdPosition = eased + SIMD3(-0.55, 0.45, 1) * reach

            // A road over the pilot turns to glass until they are out from
            // under it.
            let over = course.covering(pilot.position, at: i, tilt: Double(tilt))
            for (index, span) in course.spans.enumerated() {
                let goal: CGFloat = over.contains(index) ? 0.28 : 1
                let now = span.node.opacity
                if now != goal { span.node.opacity = abs(goal - now) < 0.02 ? goal : now + (goal - now) * 0.2 }
            }
            showPull(under: pilot, at: i, on: surface, radius: configuration.shipRadius)
        }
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

    /// On a slope, the pilot's ship wears an arrow pointing the way it is
    /// being pulled, lying along the slope itself.
    private func showPull(under car: CarState, at i: Int, on surface: Race3DSurface, radius: Double) {
        let pull = surface.track.slopeVector(at: i), felt = simd_length(pull)
        pullArrow.isHidden = felt <= TrackScene.slopeMarkFloor || car.wrecked
        guard !pullArrow.isHidden else { return }
        let offset = Self.offset(of: car, at: i, on: surface)
        let up = surface.normal(i, offset)
        let flat = SIMD3(pull.x / felt, pull.y / felt, 0)
        let along = simd_normalize(flat - up * simd_dot(flat, up))
        let side = simd_cross(up, along)
        let size = Float(0.75 + 0.45 * min(1, felt))
        let s = Self.scale
        var transform = matrix_identity_float4x4
        transform.columns.0 = SIMD4(SIMD3<Float>(along) * size, 0)
        transform.columns.1 = SIMD4(SIMD3<Float>(side) * size, 0)
        transform.columns.2 = SIMD4(SIMD3<Float>(up) * size, 0)
        transform.columns.3 = SIMD4(Float(car.position.x * s), Float(car.position.y * s), Float((surface.height(i, offset) + radius * 0.5) * s), 1)
        pullArrow.simdTransform = transform
        pullArrow.opacity = CGFloat(0.45 + 0.5 * min(1, felt))
    }

    private static func arrow(radius: Float, colour: SIMD3<Float>) -> SCNGeometry {
        var mesh = Race3DMesh()
        let tail = radius * 1.5, tip = radius * 3.4, head = radius * 0.8, half = radius * 0.14
        func p(_ x: Float, _ y: Float) -> SIMD3<Float> { SIMD3(x, y, 0) }
        mesh.quad(p(tail, -half), p(tip - head, -half), p(tip - head, half), p(tail, half), colour)
        mesh.quad(p(tip - head, -head * 0.75), p(tip, 0), p(tip, 0), p(tip - head, head * 0.75), colour)
        return mesh.geometry(.flat)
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
        pullArrow.isHidden = true
        let inks = Race3DInks()
        ledColours = TrackScene.ledColours.map(Race3DMesh.rgb)
        // The 2D slope trail is darker than its road; on a lit one it read as soot.
        ledColours[TrackScene.LED.slope.rawValue] = inks.mark
        pullArrow.geometry = Self.arrow(radius: Float(configuration.shipRadius * Self.scale), colour: inks.mark)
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
                     lights: .init(field: ledField, offsets: ledOffset, lanes: ledLane))
    }
}
