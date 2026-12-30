import SwiftUI
import UIKit
import WARBLECore

/// Invisible per-half floating sticks; feeds the same session bindings as `TouchControls`.
struct ExperimentalTouchControls: View {
    @Binding var torque: Double
    @Binding var thrust: Bool
    @Binding var fire: Bool
    @Binding var rope: Bool
    var onFirePulse: () -> Void
    var onRopePulse: () -> Void
    var onGearStep: (Int) -> Void
    var onSpecial: () -> Void

    @AppStorage(ExperimentalControlStorage.showDebugKey) private var showDebug = true
    @AppStorage(ExperimentalControlStorage.layoutKey) private var layoutData = Data()

    var online: Bool
    @AppStorage("autoThrust") private var autoThrust = false

    @State private var mixer = ExperimentalControlMixer()
    @State private var debugLabel: String?
    @State private var layout: ExperimentalControlLayout = ExperimentalControlPreset.classicPads.layout()
    private var coasts: Bool { autoThrust && !online }

    var body: some View {
        GeometryReader { geometry in
            let frame = geometry.frame(in: .global)
            ZStack {
                ExperimentalTouchCaptureView(
                    screenFrame: frame,
                    onLeft: { phase in handle(phase, zone: .left) },
                    onRight: { phase in handle(phase, zone: .right) }
                )
                if showDebug, let debugLabel {
                    VStack {
                        Spacer()
                        Text(debugLabel)
                            .font(.text(13, .semibold))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(.black.opacity(0.55), in: Capsule())
                            .foregroundStyle(.yellow)
                            .padding(.bottom, 12)
                    }
                    .allowsHitTesting(false)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .onAppear { reloadLayout() }
        .onChange(of: layoutData) { _, _ in reloadLayout() }
        .onDisappear { clearInput() }
        .onReceive(Timer.publish(every: 1.0 / 60.0, on: .main, in: .common).autoconnect()) { _ in
            pumpOutputs(time: CACurrentMediaTime())
        }
    }

    private func reloadLayout() {
        if let decoded = ExperimentalControlStorage.decodeLayout(from: layoutData) {
            layout = decoded
        }
    }

    private enum ZoneSide { case left, right }

    private func handle(_ phase: ExperimentalTouchControlsTouchPhase, zone: ZoneSide) {
        let time = CACurrentMediaTime()
        switch zone {
        case .left:
            applyTouch(phase, engine: &mixer.left)
        case .right:
            applyTouch(phase, engine: &mixer.right)
        }
        pumpOutputs(time: time)
    }

    private func applyTouch(_ phase: ExperimentalTouchControlsTouchPhase, engine: inout ExperimentalZoneEngine) {
        switch phase {
        case let .began(x, y, t):
            engine.begin(x: x, y: y, time: t, doubleTapWindow: layout.tuning.doubleTapWindowSeconds)
        case let .moved(x, y, t):
            engine.move(x: x, y: y, time: t)
        case let .ended(t):
            engine.end(time: t)
        case .cancelled:
            engine.cancel()
        }
    }

    private func pumpOutputs(time: Double) {
        let out = mixer.frame(layout: layout, time: time)
        debugLabel = out.debugLabel
        torque = out.torque
        if coasts {
            thrust = !out.thrust
        } else {
            thrust = out.thrust
        }

        let firePulse = out.left.firePulse || out.right.firePulse
        let ropePulse = out.left.ropePulse || out.right.ropePulse
        let ropeHold = out.left.ropeHeld || out.right.ropeHeld
        fire = false
        rope = ropeHold
        if firePulse {
            onFirePulse()
            FeedbackCenter.shared.controlPressed()
        }
        if ropePulse {
            onRopePulse()
            FeedbackCenter.shared.controlPressed()
        }
        if out.gearStep != 0 {
            onGearStep(out.gearStep)
            FeedbackCenter.shared.tap()
        }
        if out.specialPulse {
            onSpecial()
            FeedbackCenter.shared.tap()
        }
    }

    private func clearInput() {
        torque = 0
        thrust = false
        fire = false
        rope = false
        mixer = ExperimentalControlMixer()
    }
}

private struct ExperimentalTouchCaptureView: UIViewRepresentable {
    let screenFrame: CGRect
    let onLeft: (ExperimentalTouchControlsTouchPhase) -> Void
    let onRight: (ExperimentalTouchControlsTouchPhase) -> Void

    func makeUIView(context: Context) -> ExperimentalTouchOverlay {
        let view = ExperimentalTouchOverlay()
        view.screenFrame = screenFrame
        view.onLeft = onLeft
        view.onRight = onRight
        return view
    }

    func updateUIView(_ uiView: ExperimentalTouchOverlay, context: Context) {
        uiView.screenFrame = screenFrame
        uiView.onLeft = onLeft
        uiView.onRight = onRight
    }
}

enum ExperimentalTouchControlsTouchPhase {
    case began(x: Double, y: Double, time: Double)
    case moved(x: Double, y: Double, time: Double)
    case ended(time: Double)
    case cancelled
}

final class ExperimentalTouchOverlay: UIView {
    var screenFrame: CGRect = .zero
    var onLeft: ((ExperimentalTouchControlsTouchPhase) -> Void)?
    var onRight: ((ExperimentalTouchControlsTouchPhase) -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isMultipleTouchEnabled = true
        backgroundColor = .clear
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches { deliver(touch, phase: .began) }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches { deliver(touch, phase: .moved) }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches { deliver(touch, phase: .ended) }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches { deliver(touch, phase: .cancelled) }
    }

    private enum Phase { case began, moved, ended, cancelled }

    private func deliver(_ touch: UITouch, phase: Phase) {
        let point = touch.location(in: nil)
        let midX = screenFrame.midX
        let handler = point.x < midX ? onLeft : onRight
        let t = CACurrentMediaTime()
        switch phase {
        case .began:
            handler?(.began(x: point.x, y: point.y, time: t))
        case .moved:
            handler?(.moved(x: point.x, y: point.y, time: t))
        case .ended:
            handler?(.ended(time: t))
        case .cancelled:
            handler?(.cancelled)
        }
    }
}