import SwiftUI
import WARBLECore

struct ExperimentalControlsSettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage(ExperimentalControlStorage.layoutKey) private var layoutData = Data()
    @AppStorage(ExperimentalControlStorage.modeKey) private var modeRaw = ExperimentalControlStorage.Mode.classic.rawValue
    @AppStorage(ExperimentalControlStorage.showDebugKey) private var showDebug = true

    @AppStorage(KeyboardControlMapping.gearUpKey) private var gearUp = KeyboardControlMapping.stockGearUp
    @AppStorage(KeyboardControlMapping.gearDownKey) private var gearDown = KeyboardControlMapping.stockGearDown

    @State private var layout: ExperimentalControlLayout = ExperimentalControlPreset.classicPlusFlicks.layout()
    @State private var conflicts: [ExperimentalBindingConflict] = []

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Picker("On-screen controls", selection: $modeRaw) {
                        Text("Classic pads").tag(ExperimentalControlStorage.Mode.classic.rawValue)
                        Text("Experimental gestures").tag(ExperimentalControlStorage.Mode.experimental.rawValue)
                    }
                    Toggle("Show debug overlay while racing", isOn: $showDebug)
                } header: {
                    Text("Mode")
                } footer: {
                    Text("Experimental mode keeps classic steering and gas. Flick up or down on the steer pad for gears; flick sideways on the gas pad while holding to fire.")
                }

                Section {
                    Picker("Shift up", selection: $gearUp) {
                        ForEach(KeyboardControlMapping.gearKeys) { Text($0.name).tag($0.code) }
                    }
                    Picker("Shift down", selection: $gearDown) {
                        ForEach(KeyboardControlMapping.gearKeys) { Text($0.name).tag($0.code) }
                    }
                    if gearUp != 0, gearUp == gearDown {
                        Text("Both shifts are on one key: it only shifts up.")
                            .font(.text(13))
                            .foregroundStyle(.orange)
                    }
                } header: {
                    Text("Keyboard gears")
                } footer: {
                    Text("For a Mac or an attached keyboard. Works while Experimental gestures is on.")
                }

                Section("Presets") {
                    ForEach(ExperimentalControlPreset.allCases, id: \.rawValue) { preset in
                        Button(preset.title) {
                            layout = preset.layout()
                            persist()
                            FeedbackCenter.shared.tap()
                        }
                    }
                }

                Section("Tuning") {
                    TuningSlider(
                        title: "Flick speed",
                        value: flickSpeedBinding,
                        range: 280 ... 900,
                        step: 20,
                        readout: { "\(Int($0)) pt/s" },
                        detail: "Minimum swipe speed to count as a flick."
                    )
                    TuningSlider(
                        title: "Flick re-arm",
                        value: flickRearmBinding,
                        range: 0.15 ... 0.55,
                        step: 0.05,
                        readout: { String(format: "%.0f%%", $0 * 100) },
                        detail: "How much the thumb must slow before another flick can fire during one hold."
                    )
                    TuningSlider(
                        title: "Vertical flick bias",
                        value: verticalDominanceBinding,
                        range: 1.0 ... 2.0,
                        step: 0.05,
                        readout: { String(format: "%.2f×", $0) },
                        detail: "Steer-side gear flicks must be more vertical than horizontal."
                    )
                }

                if !conflicts.isEmpty {
                    Section("Conflicts") {
                        ForEach(conflicts.indices, id: \.self) { index in
                            Text(conflicts[index].message)
                                .font(.text(13))
                                .foregroundStyle(.orange)
                        }
                    }
                }

                zoneSection(title: "Steer pad", zone: .left, bindings: $layout.left)
                zoneSection(title: "Gas pad", zone: .right, bindings: $layout.right)
            }
            .navigationTitle("Gesture controls")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .onAppear(perform: load)
            .onChange(of: layout) { _, _ in
                conflicts = ExperimentalBindingValidator.conflicts(in: layout)
                persist()
            }
        }
    }

    private func zoneSection(title: String, zone: ExperimentalControlZone, bindings: Binding<ExperimentalZoneBindings>) -> some View {
        Section(title) {
            ForEach(ExperimentalGestureSlot.allCases) { slot in
                Picker(slot.displayName, selection: actionBinding(slot: slot, bindings: bindings)) {
                    Text("Unassigned").tag(Optional<ExperimentalControlAction>.none)
                    ForEach(ExperimentalControlAction.allCases, id: \.rawValue) { action in
                        Text(actionLabel(action)).tag(Optional(action))
                    }
                }
            }
        }
    }

    private func actionBinding(
        slot: ExperimentalGestureSlot,
        bindings: Binding<ExperimentalZoneBindings>
    ) -> Binding<ExperimentalControlAction?> {
        Binding(
            get: { bindings.wrappedValue[slot] },
            set: { newValue in
                var copy = bindings.wrappedValue
                copy[slot] = newValue
                bindings.wrappedValue = copy
            }
        )
    }

    private func actionLabel(_ action: ExperimentalControlAction) -> String {
        switch action {
        case .steerLeft: "Steer left"
        case .steerRight: "Steer right"
        case .thrust: "Thrust / go"
        case .fire: "Bump bolt"
        case .rope: "Tractor beam / lasso"
        case .gearUp: "Gear up"
        case .gearDown: "Gear down"
        case .special: "Special (placeholder)"
        }
    }

    private var flickSpeedBinding: Binding<Double> {
        Binding(
            get: { layout.tuning.flickSpeedPointsPerSecond },
            set: {
                layout.tuning.flickSpeedPointsPerSecond = $0
                persist()
            }
        )
    }

    private var flickRearmBinding: Binding<Double> {
        Binding(
            get: { layout.tuning.flickRearmFraction },
            set: {
                layout.tuning.flickRearmFraction = $0
                persist()
            }
        )
    }

    private var verticalDominanceBinding: Binding<Double> {
        Binding(
            get: { layout.tuning.verticalFlickDominance },
            set: {
                layout.tuning.verticalFlickDominance = $0
                persist()
            }
        )
    }

    private func load() {
        layoutData = ExperimentalControlStorage.migratedLayoutData(existing: layoutData)
        if let decoded = ExperimentalControlStorage.decodeLayout(from: layoutData) {
            layout = decoded
        }
        conflicts = ExperimentalBindingValidator.conflicts(in: layout)
    }

    private func persist() {
        layoutData = ExperimentalControlStorage.encodeLayout(layout) ?? Data()
        conflicts = ExperimentalBindingValidator.conflicts(in: layout)
    }
}