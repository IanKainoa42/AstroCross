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
        // A double tap has no movement phase. Poll immediately after the
        // second touch begins so tap-only bindings (including gear down) fire.
        pollFlicks()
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
        endFlick(touches.first(where: { ObjectIdentifier($0) == activeID }))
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

    private func endFlick(_ touch: UITouch?) {
        guard flickBindings != nil else { return }
        if let touch {
            let p = touch.location(in: self)
            flickRecognizer.moved(x: Double(p.x), y: Double(p.y), time: CACurrentMediaTime())
            pollFlicks()
        }
        flickRecognizer.ended(time: CACurrentMediaTime())
        pollFlicks()
        onFlickSample?(flickRecognizer.sample())
    }

    private func pollFlicks() {
        guard let bindings = flickBindings else { return }
        let time = CACurrentMediaTime()
        let pulses = flickRecognizer.poll(
            bindings: bindings,
            tuning: flickTuning,
            verticalOnly: true,
            time: time
        )
        if let onFlickPulse {
            for pulse in pulses { onFlickPulse(pulse) }
        }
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
        onFlickSample?(ExperimentalFlickPadSample(active: false, fingerX: 0, fingerY: 0, anchorX: 0, anchorY: 0, trail: []))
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
    private var touchOrder: [ObjectIdentifier] = []
    private var lastTapEndedAt: Double?

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesBegan(touches, with: event)
        let t = CACurrentMediaTime()
        for touch in touches {
            let id = ObjectIdentifier(touch)
            pressTracker.began(id)
            if !touchOrder.contains(id) { touchOrder.append(id) }
            guard flickBindings != nil else { continue }
            var rec = ExperimentalFlickRecognizer()
            let p = touch.location(in: self)
            rec.began(
                x: Double(p.x),
                y: Double(p.y),
                time: t,
                doubleTapWindow: flickTuning.doubleTapWindowSeconds,
                previousTapEndedAt: lastTapEndedAt
            )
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
            lastTapEndedAt = t
            if var rec = flickRecognizers[id] {
                let p = touch.location(in: self)
                rec.moved(x: Double(p.x), y: Double(p.y), time: t)
                if let bindings = flickBindings {
                    emit(rec.poll(bindings: bindings, tuning: flickTuning, verticalOnly: false, time: t))
                }
                rec.ended(time: t)
            }
            flickRecognizers.removeValue(forKey: id)
            touchOrder.removeAll { $0 == id }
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
            touchOrder.removeAll { $0 == id }
        }
        pressChanged?(pressTracker.isPressed)
        pumpFlicks(time: CACurrentMediaTime())
    }

    private func pumpFlicks(time: Double) {
        guard let bindings = flickBindings else {
            onFlickSample?(ExperimentalFlickPadSample(active: false, fingerX: 0, fingerY: 0, anchorX: 0, anchorY: 0, trail: []))
            return
        }
        for id in flickRecognizers.keys {
            guard var rec = flickRecognizers[id] else { continue }
            emit(rec.poll(bindings: bindings, tuning: flickTuning, verticalOnly: false, time: time))
            flickRecognizers[id] = rec
        }
        let sample = touchOrder.lazy.compactMap { self.flickRecognizers[$0]?.sample() }.first { $0.active }
            ?? touchOrder.lazy.compactMap { self.flickRecognizers[$0]?.sample() }.first
            ?? ExperimentalFlickPadSample(active: false, fingerX: 0, fingerY: 0, anchorX: 0, anchorY: 0, trail: [])
        onFlickSample?(sample)
    }

    private func emit(_ pulses: [ExperimentalFlickPulse]) {
        guard let onFlickPulse else { return }
        for pulse in pulses { onFlickPulse(pulse) }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window == nil else { return }
        pressTracker.cancelAll()
        flickRecognizers.removeAll()
        touchOrder.removeAll()
        lastTapEndedAt = nil
        pressChanged?(false)
        onFlickSample?(ExperimentalFlickPadSample(active: false, fingerX: 0, fingerY: 0, anchorX: 0, anchorY: 0, trail: []))
    }
}
