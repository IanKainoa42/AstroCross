import SceneKit
import SwiftUI
import WARBLECore

/// The Track Builder's 3D look (Ian 2026-12-28: "we need the 3D builder
/// now"): the track being drawn, laid by the race's own 3D renderer, relaid
/// a moment after each edit. One finger turns it, two move it, a pinch zooms.
/// Drawing only; the flat map is still where things are placed.
struct Track3DPreview: UIViewRepresentable {
    let blueprint: TrackBlueprint
    let configuration: TrackConfiguration

    @MainActor final class Coordinator {
        let stage = Race3DStage()
        let camera = SCNNode()
        var shown: TrackBlueprint?
        var pending: Task<Void, Never>?
        var framed = false
    }

    @MainActor func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> SCNView {
        let view = SCNView()
        let lens = SCNCamera()
        lens.fieldOfView = 24
        lens.zNear = 10
        lens.zFar = 60000
        context.coordinator.camera.camera = lens
        context.coordinator.stage.scene.rootNode.addChildNode(context.coordinator.camera)
        view.scene = context.coordinator.stage.scene
        view.pointOfView = context.coordinator.camera
        view.antialiasingMode = .multisampling4X
        view.backgroundColor = .black
        view.allowsCameraControl = true
        view.defaultCameraController.interactionMode = .orbitTurntable
        view.defaultCameraController.worldUp = SCNVector3(0, 0, 1)
        view.defaultCameraController.maximumVerticalAngle = 88
        view.defaultCameraController.minimumVerticalAngle = 5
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
            let tilt = 45 * Double.pi / 180
            coordinator.camera.simdPosition = SIMD3(Float(middle.x), Float(middle.y - away * sin(tilt)), Float(away * cos(tilt)))
            coordinator.camera.eulerAngles = SCNVector3(Float(tilt), 0, 0)
            view.defaultCameraController.target = SCNVector3(Float(middle.x), Float(middle.y), 0)
        }
    }
}
