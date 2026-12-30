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
                // Keep the 30 Hz expiry animation local to the debug HUD. The
                // controls themselves should not be invalidated every frame
                // while a race is running.
                TimelineView(.periodic(from: .now, by: 1.0 / 30.0)) { context in
                    ExperimentalTouchDebugOverlay(
                        left: leftSample,
                        right: rightSample,
                        torque: torque,
                        thrust: thrustOn,
                        gear: playerGear,
                        log: log,
                        now: context.date.timeIntervalSinceReferenceDate
                    )
                }
            }
        }
        .onAppear {
            reloadLayout()
        }
        .onChange(of: layoutData) { _, _ in reloadLayout() }
    }

    @AppStorage("autoThrust") private var autoThrust = false
    private var coasts: Bool { autoThrust && !online }
    private var thrustOn: Bool { coasts ? !thrust : thrust }

    private func reloadLayout() {
        let migrated = ExperimentalControlStorage.migratedLayoutData(existing: layoutData)
        if migrated != layoutData {
            layoutData = migrated
        }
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
        let t = Date.timeIntervalSinceReferenceDate
        log.append(ExperimentalDebugLogEntry(text: text, expiresAt: t + 3.5))
        if log.count > 12 { log.removeFirst(log.count - 12) }
        log.removeAll { $0.expiresAt <= t }
    }
}
