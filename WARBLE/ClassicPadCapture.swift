import SwiftUI
import UIKit
import WARBLECore

struct SteeringCapture: UIViewRepresentable {
    let onTorque: (Double) -> Void
    let onActive: (Bool, Bool) -> Void
    var flickBindings: ExperimentalZoneBindings?
    var flickTuning: ExperimentalControlTuning = .defaults
    var onFlickPulse: ((ExperimentalFlickPulse) -> Void)?
    var onFlickSample: ((ExperimentalFlickPadSample) -> Void)?

    func makeUIView(context: Context) -> SteeringCaptureView {
        let view = SteeringCaptureView()
        view.isMultipleTouchEnabled = true
        view.isAccessibilityElement = false
        apply(to: view)
        return view
    }

    func updateUIView(_ view: SteeringCaptureView, context: Context) {
        apply(to: view)
    }

    private func apply(to view: SteeringCaptureView) {
        view.onTorqueChanged = onTorque
        view.onActiveChanged = onActive
        view.flickBindings = flickBindings
        view.flickTuning = flickTuning
        view.onFlickPulse = onFlickPulse
        view.onFlickSample = onFlickSample
    }
}

final class SteeringCaptureView: UIView {
    var onTorqueChanged: ((Double) -> Void)?
    var onActiveChanged: ((Bool, Bool) -> Void)?
    var flickBindings: ExperimentalZoneBindings?
    var flickTuning = ExperimentalControlTuning.defaults
    var onFlickPulse: ((ExperimentalFlickPulse) -> Void)?
    var onFlickSample: ((ExperimentalFlickPadSample) -> Void)?

    private var activeTouchID: ObjectIdentifier?
    private var lastTorque = 0.0
    private var flickRecognizer = ExperimentalFlickRecognizer()

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesBegan(touches, with: event)
        guard activeTouchID == nil, let touch = touches.first else { return }
        activeTouchID = ObjectIdentifier(touch)
        lastTorque = 0
        beginFlick(touch)
        updateTorque(for: touch)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesMoved(touches, with: event)
        guard let activeID = activeTouchID,
              let touch = touches.first(where: { ObjectIdentifier($0) == activeID }) else { return }
        moveFlick(touch)
        updateTorque(for: touch)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesEnded(touches, with: event)
        guard let activeID = activeTouchID,
              touches.contains(where: { ObjectIdentifier($0) == activeID }) else { return }
        endFlick()
        releaseTouch()
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesCancelled(touches, with: event)
        guard let activeID = activeTouchID,
              touches.contains(where: { ObjectIdentifier($0) == activeID }) else { return }
        flickRecognizer.cancel()
        onFlickSample?(flickRecognizer.sample())
        releaseTouch()
    }

    private func beginFlick(_ touch: UITouch) {
        guard flickBindings != nil else { return }
        let p = touch.location(in: self)
        flickRecognizer.began(
            x: Double(p.x),
            y: Double(p.y),
            time: CACurrentMediaTime(),
            doubleTapWindow: flickTuning.doubleTapWindowSeconds
        )
        onFlickSample?(flickRecognizer.sample())
    }

    private func moveFlick(_ touch: UITouch) {
        guard flickBindings != nil else { return }
        let p = touch.location(in: self)
        flickRecognizer.moved(x: Double(p.x), y: Double(p.y), time: CACurrentMediaTime())
        pollFlicks()
    }

    private func endFlick() {
        guard flickBindings != nil else { return }
        flickRecognizer.ended(time: CACurrentMediaTime())
        pollFlicks()
        onFlickSample?(flickRecognizer.sample())
    }

    private func pollFlicks() {
        guard let bindings = flickBindings, let onFlickPulse else { return }
        let time = CACurrentMediaTime()
        let pulses = flickRecognizer.poll(
            bindings: bindings,
            tuning: flickTuning,
            verticalOnly: true,
            time: time
        )
        for pulse in pulses { onFlickPulse(pulse) }
        onFlickSample?(flickRecognizer.sample())
    }

    private func updateTorque(for touch: UITouch) {
        let torque = SteeringSplit.torque(x: Double(touch.location(in: self).x), width: Double(bounds.width))
        guard torque != lastTorque else { return }
        lastTorque = torque
        FeedbackCenter.shared.controlPressed()
        onTorqueChanged?(torque)
        onActiveChanged?(torque > 0, torque < 0)
    }

    private func releaseTouch() {
        let wasSteering = activeTouchID != nil && lastTorque != 0
        activeTouchID = nil
        lastTorque = 0
        if wasSteering { FeedbackCenter.shared.controlReleased() }
        onTorqueChanged?(0.0)
        onActiveChanged?(false, false)
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window == nil else { return }
        flickRecognizer.cancel()
        releaseTouch()
    }
}

struct PressCapture: UIViewRepresentable {
    let pressChanged: (Bool) -> Void
    var flickBindings: ExperimentalZoneBindings?
    var flickTuning: ExperimentalControlTuning = .defaults
    var onFlickPulse: ((ExperimentalFlickPulse) -> Void)?
    var onFlickSample: ((ExperimentalFlickPadSample) -> Void)?

    func makeUIView(context: Context) -> PressCaptureView {
        let view = PressCaptureView()
        view.isMultipleTouchEnabled = true
        view.isAccessibilityElement = false
        apply(to: view)
        return view
    }

    func updateUIView(_ view: PressCaptureView, context: Context) {
        apply(to: view)
    }

    private func apply(to view: PressCaptureView) {
        view.pressChanged = pressChanged
        view.flickBindings = flickBindings
        view.flickTuning = flickTuning
        view.onFlickPulse = onFlickPulse
        view.onFlickSample = onFlickSample
    }
}

final class PressCaptureView: UIView {
    var pressChanged: ((Bool) -> Void)?
    var flickBindings: ExperimentalZoneBindings?
    var flickTuning = ExperimentalControlTuning.defaults
    var onFlickPulse: ((ExperimentalFlickPulse) -> Void)?
    var onFlickSample: ((ExperimentalFlickPadSample) -> Void)?

    private var pressTracker = ControlPressTracker<ObjectIdentifier>()
    private var flickRecognizers: [ObjectIdentifier: ExperimentalFlickRecognizer] = [:]

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesBegan(touches, with: event)
        let t = CACurrentMediaTime()
        for touch in touches {
            let id = ObjectIdentifier(touch)
            pressTracker.began(id)
            guard flickBindings != nil else { continue }
            var rec = ExperimentalFlickRecognizer()
            let p = touch.location(in: self)
            rec.began(x: Double(p.x), y: Double(p.y), time: t, doubleTapWindow: flickTuning.doubleTapWindowSeconds)
            flickRecognizers[id] = rec
        }
        pressChanged?(pressTracker.isPressed)
        pumpFlicks(time: t)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesMoved(touches, with: event)
        let t = CACurrentMediaTime()
        for touch in touches {
            let id = ObjectIdentifier(touch)
            guard var rec = flickRecognizers[id] else { continue }
            let p = touch.location(in: self)
            rec.moved(x: Double(p.x), y: Double(p.y), time: t)
            flickRecognizers[id] = rec
        }
        pumpFlicks(time: t)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesEnded(touches, with: event)
        let t = CACurrentMediaTime()
        for touch in touches {
            let id = ObjectIdentifier(touch)
            pressTracker.ended(id)
            flickRecognizers[id]?.ended(time: t)
            flickRecognizers.removeValue(forKey: id)
        }
        pressChanged?(pressTracker.isPressed)
        pumpFlicks(time: t)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesCancelled(touches, with: event)
        for touch in touches {
            let id = ObjectIdentifier(touch)
            pressTracker.cancelled(id)
            flickRecognizers[id]?.cancel()
            flickRecognizers.removeValue(forKey: id)
        }
        pressChanged?(pressTracker.isPressed)
        pumpFlicks(time: CACurrentMediaTime())
    }

    private func pumpFlicks(time: Double) {
        guard let bindings = flickBindings, let onFlickPulse else {
            onFlickSample?(ExperimentalFlickPadSample(active: false, fingerX: 0, fingerY: 0, anchorX: 0, anchorY: 0, trail: []))
            return
        }
        for id in flickRecognizers.keys {
            guard var rec = flickRecognizers[id] else { continue }
            let pulses = rec.poll(bindings: bindings, tuning: flickTuning, verticalOnly: false, time: time)
            for pulse in pulses { onFlickPulse(pulse) }
            flickRecognizers[id] = rec
        }
        let sample = flickRecognizers.values.map { $0.sample() }.first { $0.active }
            ?? flickRecognizers.values.map { $0.sample() }.last
            ?? ExperimentalFlickPadSample(active: false, fingerX: 0, fingerY: 0, anchorX: 0, anchorY: 0, trail: [])
        onFlickSample?(sample)
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window == nil else { return }
        pressTracker.cancelAll()
        flickRecognizers.removeAll()
        pressChanged?(false)
    }
}