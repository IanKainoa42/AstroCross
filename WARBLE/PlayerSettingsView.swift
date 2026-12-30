import SwiftUI
import WARBLECore

/// Player preferences and sound controls.
struct PlayerSettingsView: View {
    @Environment(\.dismiss) private var dismiss

    // Audio & Sound
    @AppStorage("soundEnabled") private var soundEnabled = true
    @AppStorage("masterVolume2") private var masterVolume = PreferenceDefaults.masterVolume
    @AppStorage("engineVolume2") private var engineVolume = PreferenceDefaults.engineVolume
    @AppStorage("sfxVolume2") private var sfxVolume = PreferenceDefaults.sfxVolume
    @AppStorage("uiVolume") private var uiVolume = PreferenceDefaults.uiVolume
    @AppStorage("haptics") private var haptics = true
    @AppStorage("warble.view3D") private var view3D = true
    @AppStorage("glanceHaptics") private var glanceHaptics = PreferenceDefaults.glanceHaptics

    // Pilot & Customization
    @AppStorage("pilotCallsign") private var pilotCallsign = ""
    @AppStorage("playerShipColor") private var playerShipColor = 0

    // Display & FX
    @AppStorage("speedUnit") private var speedUnit = "KM/H"
    @AppStorage("screenShake") private var screenShake = true
    @AppStorage(TrackScene.coverageKey) private var ianMazeCoverage = Double(TrackScene.coverageDefault)
    @AppStorage("cameraFollowAmount") private var cameraFollowAmount = 1.0
    @AppStorage("cameraFollowSpeed") private var cameraFollowSpeed = PreferenceDefaults.cameraFollowSpeed

    // Controls & Handling
    /// A new key from `steeringSensitivity`: that one ran to 2x for the old
    /// analogue strip, and a stored 2.0 has no place on this slider.
    @AppStorage("steeringStrength") private var steeringStrength = 1.0
    @AppStorage("autoThrust") private var autoThrust = false
    @AppStorage("invertSteering") private var invertSteering = false
    @AppStorage("largeControls") private var largeControls = false
    @AppStorage("leftHanded") private var leftHanded = false
    @AppStorage("padOffsets3") private var padOffsetsData = Data()
    @AppStorage(ExperimentalControlStorage.modeKey) private var touchControlMode =
        ExperimentalControlStorage.Mode.classic.rawValue
    @AppStorage(ExperimentalControlStorage.layoutKey) private var experimentalLayoutData = Data()
    @State private var experimentalControlsSettings = false
    /// Off (default), auto, or a fixed 1...8 tick override.
    @AppStorage(SharedInputDelay.policyDefaultsKey) private var sharedInputDelay = SharedInputDelay.defaultPolicyStorage
    @State private var arrangingControls = false

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                // Sound Controls Section
                GroupBox {
                    VStack(alignment: .leading, spacing: 14) {
                        Toggle("Master Audio", isOn: $soundEnabled)
                            .font(.text(17, .semibold))
                            .tint(.cyan)
                            .accessibilityIdentifier("sound-enabled-toggle")

                        VStack(spacing: 12) {
                            TuningSlider(
                                title: "Master Volume",
                                value: $masterVolume,
                                range: 0 ... 1,
                                step: 0.05,
                                readout: { "\(Int(($0 * 100).rounded()))%" },
                                detail: "Overall loudness of every game sound."
                            )

                            TuningSlider(
                                title: "Thrusters & Engine FX",
                                value: $engineVolume,
                                range: 0 ... 1,
                                step: 0.05,
                                readout: { "\(Int(($0 * 100).rounded()))%" },
                                detail: "Loudness of engine hum and thruster burn."
                            )

                            TuningSlider(
                                title: "Impact & Collision SFX",
                                value: $sfxVolume,
                                range: 0 ... 1,
                                step: 0.05,
                                readout: { "\(Int(($0 * 100).rounded()))%" },
                                detail: "Loudness of hits, bolts, beams and wrecks."
                            )

                            TuningSlider(
                                title: "UI & Chimes",
                                value: $uiVolume,
                                range: 0 ... 1,
                                step: 0.05,
                                readout: { "\(Int(($0 * 100).rounded()))%" },
                                detail: "Loudness of menu taps and chimes."
                            )

                            HStack {
                                Button {
                                    SoundBank.shared.testThrustersBlip()
                                } label: {
                                    Label("Test Thrusters", systemImage: "flame.fill")
                                }
                                .buttonStyle(.bordered)
                                .tint(.cyan)

                                Button {
                                    SoundBank.shared.play(.chime)
                                } label: {
                                    Label("Chime", systemImage: "speaker.wave.3.fill")
                                }
                                .buttonStyle(.bordered)
                                .tint(.white)

                                Button {
                                    SoundBank.shared.play(.railScrape, positionX: 0, volume: 0.8)
                                } label: {
                                    Label("Crash SFX", systemImage: "burst.fill")
                                }
                                .buttonStyle(.bordered)
                                .tint(.orange)
                            }
                            .padding(.top, 4)
                        }

                        Toggle("Haptic Feedback", isOn: $haptics)
                            .tint(.cyan)
                            .accessibilityIdentifier("haptics-toggle")
                        TuningSlider(
                            title: "Glance Haptics",
                            value: $glanceHaptics,
                            range: 0 ... 2,
                            step: 0.05,
                            readout: { $0 == 0 ? "OFF" : "\(Int(($0 * 100).rounded()))%" },
                            detail: "How strong the buzz is when you scrape or glance off a rail."
                        )
                        .disabled(!haptics)
                    }
                    .padding(4)
                } label: {
                    Label("Sound & Audio Controls", systemImage: "speaker.wave.2.fill")
                        .foregroundStyle(.cyan)
                        .font(.text(17, .semibold))
                }

                // Pilot & Ship Customization Section
                GroupBox {
                    VStack(alignment: .leading, spacing: 14) {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Pilot Callsign")
                                .font(.text(15))
                                .foregroundStyle(.secondary)
                            HStack {
                                TextField("Enter Callsign (e.g. MAVERICK)", text: $pilotCallsign)
                                    .textFieldStyle(.roundedBorder)
                                    .autocorrectionDisabled()
                                    .textInputAutocapitalization(.characters)
                                    .accessibilityIdentifier("pilot-callsign-input")
                                if !pilotCallsign.isEmpty {
                                    Button {
                                        pilotCallsign = ""
                                    } label: {
                                        Image(systemName: "xmark.circle.fill")
                                            .foregroundStyle(.secondary)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }

                        VStack(alignment: .leading, spacing: 8) {
                            Text("Ship Hull Paint")
                                .font(.text(15))
                                .foregroundStyle(.secondary)
                            HStack(spacing: 12) {
                                ForEach(0 ..< ShipPalette.rgb.count, id: \.self) { idx in
                                    let c = ShipPalette.rgb[idx]
                                    let color = Color(red: c.red, green: c.green, blue: c.blue)
                                    Circle()
                                        .fill(color)
                                        .frame(width: 32, height: 32)
                                        .overlay(
                                            Circle()
                                                .stroke(.white, lineWidth: playerShipColor == idx ? 3.5 : 0)
                                        )
                                        .shadow(color: playerShipColor == idx ? color.opacity(0.8) : .clear, radius: 6)
                                        .onTapGesture {
                                            playerShipColor = idx
                                            FeedbackCenter.shared.tap()
                                        }
                                        .accessibilityLabel("Color \(idx + 1)")
                                }
                            }
                            Text(ShipPalette.names.indices.contains(playerShipColor) ? ShipPalette.names[playerShipColor] : "Custom")
                                .font(.text(12, .bold))
                                .foregroundStyle(.cyan)
                        }
                    }
                    .padding(4)
                } label: {
                    Label("Pilot & Ship Customization", systemImage: "person.crop.square.fill")
                        .foregroundStyle(.cyan)
                        .font(.text(17, .semibold))
                }

                // Display & FX Section
                GroupBox {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack {
                            Text("Speedometer Units")
                            Spacer()
                            Picker("Speed Unit", selection: $speedUnit) {
                                Text("KM/H").tag("KM/H")
                                Text("MPH").tag("MPH")
                            }
                            .pickerStyle(.segmented)
                            .frame(maxWidth: 160)
                            .accessibilityIdentifier("speed-unit-picker")
                        }

                        Toggle("Screen Shake on Impact", isOn: $screenShake)
                            .tint(.cyan)
                            .accessibilityIdentifier("screen-shake-toggle")

                        Toggle("3D View", isOn: $view3D)
                            .tint(.cyan)
                            .accessibilityIdentifier("view-3d-toggle")
                        Text("A real 3D track and ships, seen from a tilted camera. Off is the flat top-down view.")
                            .font(.text(12))
                            .foregroundStyle(.secondary)
                        if view3D { Race3DCameraSliders() }

                        Divider()

                        TuningSlider(
                            title: "Ian's Maze Camera Coverage",
                            value: $ianMazeCoverage,
                            range: Double(TrackScene.coverageRange.lowerBound) ... Double(TrackScene.coverageRange.upperBound),
                            step: 0.05,
                            readout: { "\(Int(($0 * 100).rounded()))%" },
                            detail: "How much of Ian's Maze fills the screen. Sets the zoom for every track."
                        )

                        TuningSlider(
                            title: "Race Camera Follow",
                            value: $cameraFollowAmount,
                            range: 0 ... 1,
                            step: 0.05,
                            readout: { "\(Int(($0 * 100).rounded()))%" },
                            detail: "How closely the camera tracks your ship. 0 holds the whole track still."
                        )

                        TuningSlider(
                            title: "Race Camera Follow Speed",
                            value: $cameraFollowSpeed,
                            range: 1 ... 12,
                            step: 0.5,
                            readout: { String(format: "%.1fx", $0) },
                            detail: "How quickly the camera catches up to your ship."
                        )

                        Text("Ian's Maze sets the shared world zoom. Other courses keep that same size, so larger tracks show less and smaller tracks show more. Follow sets how far the camera tracks your racer; speed sets how quickly it catches up.")
                            .font(.text(13))
                            .foregroundStyle(.secondary)
                    }
                    .padding(4)
                } label: {
                    Label("Display & Visual FX", systemImage: "sparkles.tv.fill")
                        .foregroundStyle(.cyan)
                        .font(.text(17, .semibold))
                }

                // Controls & Handling Section
                GroupBox {
                    VStack(alignment: .leading, spacing: 14) {
                        TuningSlider(
                            title: "Steering Sensitivity",
                            value: $steeringStrength,
                            range: 0.3 ... 1.0,
                            step: 0.05,
                            readout: { String(format: "%.0f%%", $0 * 100) },
                            detail: "How hard a steer press turns, up to full lock. Only your pads, never the ship."
                        )

                        Toggle("Auto-Accelerate", isOn: $autoThrust)
                            .tint(.cyan)
                            .accessibilityIdentifier("auto-thrust-toggle")
                        Text("Sensitivity is how hard a press turns, up to full lock. With auto-accelerate the engine burns on its own and the pad coasts. These only change your own pads, never the ship, and stay off online.")
                            .font(.text(13))
                            .foregroundStyle(.secondary)

                        Toggle("Invert Steering", isOn: $invertSteering)
                            .tint(.cyan)
                            .accessibilityIdentifier("invert-steering-toggle")

                        Toggle("Large Touch Controls", isOn: $largeControls)
                            .tint(.cyan)

                        Toggle("Left-Handed Touch Layout", isOn: $leftHanded)
                            .tint(.cyan)

                        Picker("Touch control mode", selection: $touchControlMode) {
                            Text("Classic pads").tag(ExperimentalControlStorage.Mode.classic.rawValue)
                            Text("Experimental gestures").tag(ExperimentalControlStorage.Mode.experimental.rawValue)
                        }
                        .pickerStyle(.segmented)

                        Button {
                            seedExperimentalLayoutIfNeeded()
                            experimentalControlsSettings = true
                        } label: {
                            Label("Configure gesture controls", systemImage: "hand.draw")
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.cyan)
                        .accessibilityIdentifier("configure-gesture-controls")

                        HStack(spacing: 12) {
                            Button {
                                arrangingControls = true
                            } label: {
                                Label("Arrange Touch Controls", systemImage: "hand.draw.fill")
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(.cyan)
                            .accessibilityIdentifier("arrange-controls")

                            if !padOffsetsData.isEmpty {
                                Button("Reset Touch Pad Positions") {
                                    padOffsetsData = Data()
                                    FeedbackCenter.shared.tap()
                                }
                                .buttonStyle(.bordered)
                                .tint(.orange)
                            }
                        }
                        Text("Drag every pad where your thumbs want it, over a race laid out exactly as it will be. Also on the pause card mid-race.")
                            .font(.text(13))
                            .foregroundStyle(.secondary)

                        Picker("Shared Input Delay", selection: $sharedInputDelay) {
                            Text("Auto").tag("auto")
                            ForEach(0 ... 8, id: \.self) { ticks in
                                Text(ticks == 0 ? "Off (default)" : "\(ticks) ticks")
                                    .tag("\(ticks)")
                            }
                        }
                        .accessibilityIdentifier("shared-input-delay")
                        Text("Online only, and off by default: the host applies every pad the moment it lands, as AstroCross always flew. Auto delays everyone's pads to match the ping, about 65–100 ms, so the host has no edge. Guests follow the host's choice.")
                            .font(.text(13))
                            .foregroundStyle(.secondary)
                    }
                    .padding(4)
                } label: {
                    Label("Controls & Handling", systemImage: "gamecontroller.fill")
                        .foregroundStyle(.cyan)
                        .font(.text(17, .semibold))
                }

                // Reset Defaults
                Button("Reset All Preferences to Default", role: .destructive) {
                    soundEnabled = true
                    masterVolume = PreferenceDefaults.masterVolume
                    engineVolume = PreferenceDefaults.engineVolume
                    sfxVolume = PreferenceDefaults.sfxVolume
                    uiVolume = PreferenceDefaults.uiVolume
                    haptics = true
                    glanceHaptics = PreferenceDefaults.glanceHaptics
                    pilotCallsign = ""
                    playerShipColor = 0
                    speedUnit = "KM/H"
                    screenShake = true
                    ianMazeCoverage = Double(TrackScene.coverageDefault)
                    cameraFollowAmount = 1
                    UserDefaults.standard.removeObject(forKey: Race3DStage.angleKey)
                    UserDefaults.standard.removeObject(forKey: Race3DStage.zoomKey)
                    cameraFollowSpeed = PreferenceDefaults.cameraFollowSpeed
                    steeringStrength = 1.0
                    autoThrust = false
                    invertSteering = false
                    largeControls = false
                    leftHanded = false
                    padOffsetsData = Data()
                    sharedInputDelay = SharedInputDelay.defaultPolicyStorage
                    FeedbackCenter.shared.tap()
                }
                .buttonStyle(.bordered)
                .padding(.top, 8)
            }
            .padding(20)
        }
        .navigationTitle("Player & Sound Settings")
        .navigationBarTitleDisplayMode(.inline)
        .fullScreenCover(isPresented: $arrangingControls) {
            ControlLayoutEditor()
        }
        .sheet(isPresented: $experimentalControlsSettings) {
            ExperimentalControlsSettingsView()
        }
    }

    private func seedExperimentalLayoutIfNeeded() {
        experimentalLayoutData = ExperimentalControlStorage.migratedLayoutData(existing: experimentalLayoutData)
        guard experimentalLayoutData.isEmpty else { return }
        experimentalLayoutData = ExperimentalControlStorage.encodeLayout(ExperimentalControlPreset.classicPlusFlicks.layout()) ?? Data()
    }
}

/// The race's pads over an empty lap, ready to drag: the very
/// `TouchControls` a race draws, in the same frame, with arranging on.
/// Its banner's DONE puts them back to work and closes this.
struct ControlLayoutEditor: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage("arrangePads") private var arranging = false
    @AppStorage("largeControls") private var largeControls = false
    @AppStorage("leftHanded") private var leftHanded = false
    @State private var torque = 0.0
    @State private var thrust = false
    @State private var fire = false
    @State private var rope = false

    /// Stands in for the race HUD over the pads, so they land where a race
    /// puts them.
    private static let hudHeight: CGFloat = 54

    var body: some View {
        GeometryReader { geometry in
            let arena = ArenaLayout.arenaFrame(in: geometry)
                .offsetBy(dx: -geometry.frame(in: .global).minX, dy: -geometry.frame(in: .global).minY)
            ZStack(alignment: .topLeading) {
                // The lap's column: the pads should leave it clear.
                TrackOutlineView(track: TrackTuningSnapshot.defaults.track, tint: .white.opacity(0.35))
                    .padding(.top, Self.hudHeight)
                    .frame(width: arena.width, height: arena.height)
                    .position(x: arena.midX, y: arena.midY)
                    .allowsHitTesting(false)
                VStack(spacing: 0) {
                    Color.clear.frame(height: Self.hudHeight)
                    TouchControls(
                        torque: $torque,
                        thrust: $thrust,
                        fire: $fire,
                        rope: $rope,
                        largeControls: largeControls,
                        leftHanded: leftHanded,
                        arenaFrame: ArenaLayout.arenaFrame(in: geometry),
                        windowFrame: TouchControls.windowFrame(in: geometry),
                        loadout: .racer
                    )
                }
            }
        }
        .background(Color.black.ignoresSafeArea())
        .onAppear { arranging = true }
        .onChange(of: arranging) { _, on in
            if !on { dismiss() }
        }
        .onDisappear { arranging = false }
        .accessibilityIdentifier("control-layout-editor")
    }
}
