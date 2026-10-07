import WARBLECore
import SwiftUI

/// Race setup and the derby's dials. Any change takes a fresh grid: the track,
/// the field and the state of every rail are all decided when the lights go.
struct RaceTuningView: View {
    @Bindable var tuning: TrackTuningStore
    /// Present while a race is running, so a change can be taken.
    var restart: (() -> Void)?

    @AppStorage("soundEnabled") private var soundEnabled = true
    @AppStorage("masterVolume2") private var masterVolume = 0.6
    @AppStorage("engineVolume2") private var engineVolume = 0.15
    @AppStorage("sfxVolume2") private var sfxVolume = 0.55

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                GroupBox("Race") {
                    VStack(spacing: 14) {
                        Picker("Track", selection: $tuning.trackID) {
                            ForEach(TrackCatalog.blueprints, id: \.id) { blueprint in
                                Text(blueprint.name).tag(blueprint.id)
                            }
                        }
                        .pickerStyle(.segmented)
                        .accessibilityIdentifier("track-picker")
                        Stepper(tuning.laps == TrackTuningSnapshot.autoLaps ? "Laps: Auto (\(tuning.snapshot.racedLaps))" : "Laps: \(tuning.laps)", value: $tuning.laps, in: TrackTuningSnapshot.autoLaps ... 10)
                            .accessibilityIdentifier("laps-stepper")
                        Stepper(
                            tuning.races == 1 ? "Races: 1 (single race)" : "Races: \(tuning.races) (Grand Prix)",
                            value: $tuning.races,
                            in: 1 ... GrandPrix.maximumRounds
                        )
                        .accessibilityIdentifier("races-stepper")
                        Stepper(
                            tuning.rivalCount == 0 ? "Rivals: none (time trial)" : "Rivals: \(tuning.rivalCount)",
                            value: $tuning.rivalCount,
                            in: 0 ... TrackEngine.maximumRivals
                        )
                        .accessibilityIdentifier("rivals-stepper")
                        TuningSlider(title: "Rival pace", value: $tuning.rivalPace, range: 0.6 ... 3.0, step: 0.01)
                    }
                }
                GroupBox("Flight") {
                    VStack(spacing: 14) {
                        TuningSlider(title: "Terminal speed", value: $tuning.terminalSpeed, range: 1.0 ... 3.0, step: 0.05)
                        TuningSlider(title: "Turn rate", value: $tuning.turnRate, range: 2 ... 12, step: 0.25)
                        TuningSlider(title: "Friction (course drag)", value: $tuning.friction, range: 0 ... 5, step: 0.05)
                        // The default sits at 3.0; the ceiling is above it so the slider can
                        // still go somewhere. Hull size is cosmetic -- every ship
                        // collides as `TrackConfiguration.shipRadius` whatever this says.
                        TuningSlider(title: "Ship size", value: $tuning.shipScale, range: 1 ... 5.0, step: 0.05)
                        TuningSlider(title: "Drift grip", value: $tuning.drift, range: 0 ... 1, step: 0.05)
                    }
                }
                GroupBox("Sound & Two-Stroke Audio") {
                    VStack(spacing: 14) {
                        Toggle("Audio Enabled", isOn: $soundEnabled)
                            .tint(.cyan)
                        VStack(spacing: 12) {
                            TuningSlider(
                                title: "Master Volume",
                                value: $masterVolume,
                                range: 0 ... 1,
                                step: 0.05,
                                readout: { "\(Int(($0 * 100).rounded()))%" }
                            )
                            TuningSlider(
                                title: "Thrusters & Engine FX",
                                value: $engineVolume,
                                range: 0 ... 1,
                                step: 0.05,
                                readout: { "\(Int(($0 * 100).rounded()))%" }
                            )
                            TuningSlider(
                                title: "SFX Volume",
                                value: $sfxVolume,
                                range: 0 ... 1,
                                step: 0.05,
                                readout: { "\(Int(($0 * 100).rounded()))%" }
                            )
                            HStack {
                                Button {
                                    SoundBank.shared.testThrustersBlip()
                                } label: {
                                    Label("Test Thrusters FX", systemImage: "flame.fill")
                                }
                                .buttonStyle(.bordered)
                                .tint(.cyan)

                                Button {
                                    SoundBank.shared.play(.offsideCyan, positionX: 0, volume: 0.8)
                                } label: {
                                    Label("Test Impact SFX", systemImage: "burst.fill")
                                }
                                .buttonStyle(.bordered)
                                .tint(.orange)
                            }
                        }
                    }
                }
                GroupBox("Rails") {
                    VStack(spacing: 14) {
                        TuningSlider(title: "Glance bounce", value: $tuning.glanceBounce, range: 0 ... 0.95, step: 0.01)
                        TuningSlider(title: "Head-on bounce", value: $tuning.headOnBounce, range: 0 ... 0.95, step: 0.01)
                        TuningSlider(
                            title: "Glance angle (still a glance up to)",
                            value: $tuning.glanceAngle,
                            range: 10 ... 70,
                            step: 1,
                            readout: { "\(Int($0.rounded()))°" }
                        )
                        TuningSlider(
                            title: "Speed kept on a head-on",
                            value: $tuning.headOnSpeedKept,
                            range: 0.3 ... 1,
                            step: 0.01,
                            readout: { "\(Int(($0 * 100).rounded()))%" }
                        )
                        TuningSlider(
                            title: "Bend per hit",
                            value: $tuning.bendPerHit,
                            range: 0 ... 0.15,
                            step: 0.001,
                            readout: { $0.formatted(.number.precision(.fractionLength(3))) }
                        )
                    }
                }
                GroupBox("Gravity Ruts, Berms & Kickers") {
                    VStack(spacing: 14) {
                        TuningSlider(
                            title: "Rut wear rate",
                            value: $tuning.rutWearRate,
                            range: 0.001 ... 0.02,
                            step: 0.001,
                            readout: { $0.formatted(.number.precision(.fractionLength(3))) }
                        )
                        TuningSlider(title: "Rut groove grip", value: $tuning.rutGrip, range: 0 ... 1, step: 0.05)
                        TuningSlider(title: "Rut drive boost", value: $tuning.rutDrive, range: 0 ... 0.3, step: 0.02)
                        TuningSlider(title: "Berm grab", value: $tuning.bermGrab, range: 0 ... 1, step: 0.05)
                        TuningSlider(title: "Berm drive", value: $tuning.bermDrive, range: 0 ... 0.3, step: 0.02)
                        TuningSlider(title: "Berm hold", value: $tuning.bermHold, range: 0 ... 4, step: 0.1)
                        TuningSlider(title: "Rail hold", value: $tuning.railHold, range: 0 ... 2.2, step: 0.1)
                        TuningSlider(title: "Rail scrape", value: $tuning.railScrape, range: 0 ... 1, step: 0.05)
                        TuningSlider(title: "Kicker launch force", value: $tuning.kickerLaunch, range: 0.2 ... 1.2, step: 0.05)
                        TuningSlider(title: "Kicker drive boost", value: $tuning.kickerDrive, range: 0 ... 0.4, step: 0.02)
                    }
                }
                GroupBox("Derby") {
                    VStack(spacing: 14) {
                        TuningSlider(title: "Weapon refire, solo (seconds)", value: $tuning.refireSeconds, range: 0.3 ... 1.5, step: 0.05)
                            .accessibilityIdentifier("refire-slider")
                        Toggle("Crash Out: any hard hit, wall or ship, blows you up", isOn: $tuning.crashOutMode)
                            .tint(.orange)
                            .accessibilityIdentifier("crash-out-toggle")
                        Group {
                            TuningSlider(
                                title: "Crash Out: wall slam speed",
                                value: $tuning.crashOutWallSpeed,
                                range: 0.6 ... 6,
                                step: 0.05
                            )
                            TuningSlider(
                                title: "Crash Out: ship hit speed",
                                value: $tuning.crashOutShipSpeed,
                                range: 0.6 ... 6,
                                step: 0.05
                            )
                        }
                        .disabled(!tuning.crashOutMode)
                        Toggle("Hull damage", isOn: $tuning.hullDamage)
                            .tint(.cyan)
                            .accessibilityIdentifier("hull-damage-toggle")
                        Group {
                            TuningSlider(title: "Damage per hit", value: $tuning.damagePerHit, range: 0 ... 0.8, step: 0.01)
                            Toggle("Wreck at 100% hull damage", isOn: $tuning.wreckAtFullDamage)
                                .tint(.orange)
                                .accessibilityIdentifier("wreck-at-full-toggle")
                            TuningSlider(
                                title: "Power when wrecked",
                                value: $tuning.powerAtWreck,
                                range: 0.3 ... 1,
                                step: 0.01,
                                readout: { "\(Int(($0 * 100).rounded()))%" }
                            )
                        }
                        .disabled(!tuning.hullDamage)
                    }
                }
                Text("""
                Drift grip is how hard your nose pulls your path round a turn: \
                zero is pure ice, and the tail always hangs out further than \
                the nose. A glance settles you onto the rail and turns your nose with it, for \
                free; kickers still throw you across. With hull damage \
                on, nose-first hits cost hull, and hull never heals before the \
                flag: each one takes thrust and steering further toward the wreck \
                floor. Turn rate is how fast every ship swings its nose. Rails \
                only bend outward, harder the faster and squarer the hit, never \
                more than most of a hull.
                """)
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                if let restart {
                    Button("Apply and Restart Race", action: restart)
                        .buttonStyle(.borderedProminent)
                        .tint(.cyan)
                        .accessibilityIdentifier("apply-race-tuning")
                }
                Button("Reset Defaults", role: .destructive) { tuning.reset() }
                    .buttonStyle(.bordered)
            }
            .padding(20)
        }
        .navigationTitle("Race Tuning")
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("race-tuning-screen")
    }
}
