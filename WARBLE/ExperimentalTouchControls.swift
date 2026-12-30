import QuartzCore
import SwiftUI
import WARBLECore

/// Classic pad steering and gas with per-pad flicks; optional debug HUD.
struct ExperimentalTouchControls: View {
    @Binding var torque: Double
    @Binding var thrust: Bool
    @Binding var fire: Bool
    @Binding var rope: Bool
    let largeControls: Bool
    let leftHanded: Bool
    let arenaFrame: CGRect
    let windowFrame: CGRect
    var weaponsLocked = false
    var ropeAttached = false
    var boltAmmo = CarState.raceAmmo
    var lassoAmmo = CarState.raceAmmo
    var online = false
    var playerGear: Int
    var onFirePulse: () -> Void
    var onRopePulse: () -> Void
    var onGearStep: (Int) -> Void
    var onSpecial: () -> Void

    @AppStorage(ExperimentalControlStorage.showDebugKey) private var showDebug = true
    @AppStorage(ExperimentalControlStorage.layoutKey) private var layoutData = Data()

    @State private var layout: ExperimentalControlLayout = ExperimentalControlPreset.classicPlusFlicks.layout()
    @State private var leftSample = ExperimentalFlickPadSample(active: false, fingerX: 0, fingerY: 0, anchorX: 0, anchorY: 0, trail: [])
    @State private var rightSample = ExperimentalFlickPadSample(active: false, fingerX: 0, fingerY: 0, anchorX: 0, anchorY: 0, trail: [])
    @State private var log: [ExperimentalDebugLogEntry] = []
    @State private var clock = CACurrentMediaTime()

    var body: some View {
        ZStack(alignment: .topLeading) {
            TouchControls(
                torque: $torque,
                thrust: $thrust,
                fire: $fire,
                rope: $rope,
                largeControls: largeControls,
                leftHanded: leftHanded,
                arenaFrame: arenaFrame,
                windowFrame: windowFrame,
                loadout: .racer,
                weaponsLocked: weaponsLocked,
                ropeAttached: ropeAttached,
                boltAmmo: boltAmmo,
                lassoAmmo: lassoAmmo,
                online: online,
                flicksMode: true,
                flickLayout: layout,
                onFlickPulse: handleFlick,
                onFlickSampleLeft: { leftSample = $0 },
                onFlickSampleRight: { rightSample = $0 }
            )
            if showDebug {
                ExperimentalTouchDebugOverlay(
                    left: leftSample,
                    right: rightSample,
                    torque: torque,
                    thrust: thrustOn,
                    gear: playerGear,
                    log: log,
                    now: clock
                )
            }
        }
        .onAppear {
            reloadLayout()
            pruneLog()
        }
        .onChange(of: layoutData) { _, _ in reloadLayout() }
        .onReceive(Timer.publish(every: 1.0 / 30.0, on: .main, in: .common).autoconnect()) { _ in
            clock = CACurrentMediaTime()
            pruneLog()
        }
    }

    @AppStorage("autoThrust") private var autoThrust = false
    private var coasts: Bool { autoThrust && !online }
    private var thrustOn: Bool { coasts ? !thrust : thrust }

    private func reloadLayout() {
        layoutData = ExperimentalControlStorage.migratedLayoutData(existing: layoutData)
        if let decoded = ExperimentalControlStorage.decodeLayout(from: layoutData) {
            layout = decoded
        } else {
            layout = ExperimentalControlPreset.classicPlusFlicks.layout()
            layoutData = ExperimentalControlStorage.encodeLayout(layout) ?? Data()
        }
    }

    private func handleFlick(_ pulse: ExperimentalFlickPulse) {
        appendLog(pulse.label)
        switch pulse.action {
        case .fire:
            onFirePulse()
            FeedbackCenter.shared.controlPressed()
        case .rope:
            onRopePulse()
            FeedbackCenter.shared.controlPressed()
        case .gearUp:
            onGearStep(1)
            FeedbackCenter.shared.tap()
        case .gearDown:
            onGearStep(-1)
            FeedbackCenter.shared.tap()
        case .special:
            onSpecial()
            FeedbackCenter.shared.tap()
        case .steerLeft, .steerRight, .thrust:
            break
        }
    }

    private func appendLog(_ text: String) {
        let t = CACurrentMediaTime()
        log.append(ExperimentalDebugLogEntry(text: text, expiresAt: t + 3.5))
        if log.count > 12 { log.removeFirst(log.count - 12) }
    }

    private func pruneLog() {
        let t = clock
        log.removeAll { $0.expiresAt <= t }
    }
}