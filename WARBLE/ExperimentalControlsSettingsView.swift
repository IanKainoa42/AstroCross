import SwiftUI
import WARBLECore

struct ExperimentalControlsSettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage(ExperimentalControlStorage.layoutKey) private var layoutData = Data()
    @AppStorage(ExperimentalControlStorage.modeKey) private var modeRaw = ExperimentalControlStorage.Mode.classic.rawValue
    @AppStorage(ExperimentalControlStorage.showDebugKey) private var showDebug = true

    @State private var layout: ExperimentalControlLayout = ExperimentalControlPreset.classicPads.layout()
    @State private var conflicts: [ExperimentalBindingConflict] = []

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Picker("On-screen controls", selection: $modeRaw) {
                        Text("Classic pads").tag(ExperimentalControlStorage.Mode.classic.rawValue)
                        Text("Experimental gestures").tag(ExperimentalControlStorage.Mode.experimental.rawValue)
                    }
                    Toggle("Show last gesture while racing", isOn: $showDebug)
                } header: {
                    Text("Mode")
                } footer: {
                    Text("Classic keeps today’s pads. Experimental uses invisible sticks on each half of the screen.")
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
                        title: "Stick size",
                        value: stickRadiusBinding,
                        range: 48 ... 110,
                        step: 2,
                        readout: { "\(Int($0)) pt" },
                        detail: "How far the thumb can move before the virtual stick maxes out."
                    )
                    TuningSlider(
                        title: "Flick speed",
                        value: flickSpeedBinding,
                        range: 280 ... 900,
                        step: 20,
                        readout: { "\(Int($0)) pt/s" },
                        detail: "Minimum swipe speed to count as a flick."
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

                zoneSection(title: "Left half", zone: .left, bindings: $layout.left)
                zoneSection(title: "Right half", zone: .right, bindings: $layout.right)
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

    private var stickRadiusBinding: Binding<Double> {
        Binding(
            get: { layout.tuning.stickRadiusPoints },
            set: {
                layout.tuning.stickRadiusPoints = $0
                persist()
            }
        )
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

    private func load() {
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