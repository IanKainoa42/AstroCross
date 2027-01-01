import SceneKit
import SwiftUI
import WARBLECore

/// Where the Track Builder's 3D look is seen from: a point on the ground,
/// how far off, turned and tipped. Tip 0 is straight down.
@MainActor final class Track3DCamera {
    let node = SCNNode()
    var target = SIMD3<Float>(0, 0, 0)
    var distance: Float = 4000
    var turn: Float = 0
    var tip: Float = .pi / 4
    /// The framing the track was first shown in; Reset goes back to it.
    var home: (target: SIMD3<Float>, distance: Float)?
    static let lens: Float = 24

    func place() {
        tip = min(max(tip, 0), 80 * .pi / 180)
        if let home { distance = min(max(distance, home.distance / 30), home.distance * 2.5) }
        let yaw = simd_quatf(angle: turn, axis: SIMD3(0, 0, 1))
        node.simdPosition = target + yaw.act(SIMD3(0, -distance * sin(tip), distance * cos(tip)))
        node.simdOrientation = yaw * simd_quatf(angle: tip, axis: SIMD3(1, 0, 0))
    }

    func zoom(by factor: Float) {
        distance /= factor
        place()
    }

    /// Slide the ground under the fingers: `move` in points on a view `height` tall.
    func slide(_ move: CGPoint, height: CGFloat) {
        let perPoint = distance * 2 * tan(Self.lens / 2 * .pi / 180) / Float(max(height, 1))
        let yaw = simd_quatf(angle: turn, axis: SIMD3(0, 0, 1))
        let up = perPoint / max(cos(tip), 0.3)
        target += yaw.act(SIMD3(-Float(move.x) * perPoint, Float(move.y) * up, 0))
        place()
    }

    func reset() {
        guard let home else { return }
        target = home.target
        distance = home.distance
        turn = 0
        tip = .pi / 4
        place()
    }
}

/// The Track Builder's 3D look (Ian 2026-12-28: "we need the 3D builder
/// now"): the track being drawn, laid by the race's own 3D renderer, relaid
/// a moment after each edit. One finger turns it, two move it, a pinch or
/// the scroll wheel zooms, and so do the buttons (Ian 2027-01-01: "I can't
/// zoom in"). Drawing only; the flat map is still where things are placed.
struct Track3DPreview: View {
    let blueprint: TrackBlueprint
    let configuration: TrackConfiguration
    @State private var camera = Track3DCamera()

    var body: some View {
        Track3DStageView(blueprint: blueprint, configuration: configuration, camera: camera)
            .overlay(alignment: .topTrailing) {
                VStack(spacing: -2) {
                    button("plus", "Zoom In") { camera.zoom(by: 1.5) }
                    button("minus", "Zoom Out") { camera.zoom(by: 1 / 1.5) }
                    button("arrow.down.right.and.arrow.up.left", "Reset View") { camera.reset() }
                    button("arrow.down.to.line", "Look From Above") {
                        camera.tip = camera.tip < 0.05 ? .pi / 4 : 0
                        camera.place()
                    }
                }
                .padding(.top, 52)
                .padding(.trailing, 10)
            }
    }

    private func button(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 30, height: 30)
                .padding(4)
                .background(Circle().fill(Color.black.opacity(0.7)).padding(4))
                .overlay(Circle().stroke(Color.white.opacity(0.2), lineWidth: 1).padding(4))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

struct Track3DStageView: UIViewRepresentable {
    let blueprint: TrackBlueprint
    let configuration: TrackConfiguration
    let camera: Track3DCamera

    @MainActor final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        let stage = Race3DStage()
        let camera: Track3DCamera
        var shown: TrackBlueprint?
        var pending: Task<Void, Never>?
        var framed = false
        private var pinched: Float = 1

        init(camera: Track3DCamera) { self.camera = camera }

        @objc func turned(_ pan: UIPanGestureRecognizer) {
            guard let view = pan.view else { return }
            let move = pan.translation(in: view)
            pan.setTranslation(.zero, in: view)
            // Two fingers, or a mouse drag with Shift or Option held, slide the ground.
            if pan.numberOfTouches >= 2 || !pan.modifierFlags.intersection([.shift, .alternate]).isEmpty {
                camera.slide(move, height: view.bounds.height)
            } else {
                camera.turn -= Float(move.x) * 0.006
                camera.tip -= Float(move.y) * 0.006
                camera.place()
            }
        }

        @objc func pinch(_ pinch: UIPinchGestureRecognizer) {
            if pinch.state == .began { pinched = 1 }
            let scale = Float(pinch.scale)
            guard scale > 0 else { return }
            camera.zoom(by: scale / pinched)
            pinched = scale
        }

        @objc func scrolled(_ scroll: UIPanGestureRecognizer) {
            guard let view = scroll.view else { return }
            let move = scroll.translation(in: view)
            scroll.setTranslation(.zero, in: view)
            camera.zoom(by: Float(exp(Double(move.y) * 0.004)))
        }

        func gestureRecognizer(_ first: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
    }

    @MainActor func makeCoordinator() -> Coordinator { Coordinator(camera: camera) }

    func makeUIView(context: Context) -> SCNView {
        let view = SCNView()
        let coordinator = context.coordinator
        let lens = SCNCamera()
        lens.fieldOfView = CGFloat(Track3DCamera.lens)
        lens.zNear = 10
        lens.zFar = 60000
        camera.node.camera = lens
        coordinator.stage.scene.rootNode.addChildNode(camera.node)
        view.scene = coordinator.stage.scene
        view.pointOfView = camera.node
        view.antialiasingMode = .multisampling4X
        view.backgroundColor = .black
        let turn = UIPanGestureRecognizer(target: coordinator, action: #selector(Coordinator.turned))
        turn.maximumNumberOfTouches = 2
        let pinch = UIPinchGestureRecognizer(target: coordinator, action: #selector(Coordinator.pinch))
        let scroll = UIPanGestureRecognizer(target: coordinator, action: #selector(Coordinator.scrolled))
        scroll.allowedScrollTypesMask = .all
        scroll.allowedTouchTypes = []
        for gesture in [turn, pinch, scroll] {
            gesture.delegate = coordinator
            view.addGestureRecognizer(gesture)
        }
        return view
    }

    func updateUIView(_ view: SCNView, context: Context) {
        let coordinator = context.coordinator
        guard coordinator.shown != blueprint else { return }
        let first = coordinator.shown == nil
        coordinator.shown = blueprint
        coordinator.pending?.cancel()
        let blueprint = blueprint, configuration = configuration
        coordinator.pending = Task { @MainActor in
            // Let a drag on a slider settle before relaying the whole course.
            if !first { try? await Task.sleep(for: .milliseconds(350)) }
            guard !Task.isCancelled else { return }
            let track = await Task.detached(priority: .userInitiated) { () -> TrackGeometry? in
                TrackGeometry.validate(blueprint: blueprint) == nil ? TrackGeometry(blueprint: blueprint) : nil
            }.value
            guard !Task.isCancelled, let track else { return }
            coordinator.stage.preview(track: track, configuration: configuration)
            guard !coordinator.framed else { return }
            coordinator.framed = true
            let points = track.samples.map(\.point)
            let low = points.reduce(points[0]) { simd_min($0, $1) }, high = points.reduce(points[0]) { simd_max($0, $1) }
            let middle = (low + high) / 2 * Race3DStage.scale
            let span = max(high.x - low.x, high.y - low.y) * Race3DStage.scale + 400
            let away = span / (2 * tan(12 * Double.pi / 180)) * 1.15
            camera.home = (SIMD3(Float(middle.x), Float(middle.y), 0), Float(away))
            camera.reset()
        }
    }
}
