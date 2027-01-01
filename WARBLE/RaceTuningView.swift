import WARBLECore
import SwiftUI

/// Race setup and the derby's dials. Any change takes a fresh grid: the track,
/// the field and the state of every rail are all decided when the lights go.
struct RaceTuningView: View {
    @Bindable var tuning: TrackTuningStore
    /// Present while a race is running, so a change can be taken.
    var restart: (() -> Void)?

    @AppStorage("warble.view3D") private var view3D = true
    @AppStorage("soundEnabled") private var soundEnabled = true
    @AppStorage("masterVolume2") private var masterVolume = PreferenceDefaults.masterVolume
    @AppStorage("engineVolume2") private var engineVolume = PreferenceDefaults.engineVolume
    @AppStorage("sfxVolume2") private var sfxVolume = PreferenceDefaults.sfxVolume
    @AppStorage(SlowMoLook.intensityKey) private var slowLookIntensity = SlowMoLook.defaultIntensity
    @AppStorage(SlowMoLook.hueKey) private var slowLookHue = SlowMoLook.defaultHue.rawValue

    @ViewBuilder private var jumpFeel: some View {
        TuningSlider(title: "Jump float", value: $tuning.jumpFloat, range: TrackTuningSnapshot.jumpFloatRange, step: 0.1,
                     readout: { $0.formatted(.number.precision(.fractionLength(1))) + "×" },
                     detail: "How long every jump hangs. 1× is the old quick hop.")
            .accessibilityIdentifier("jump-float-slider")
        TuningSlider(title: "Thrust pressure", value: $tuning.thrustPressure, range: TrackTuningSnapshot.thrustPressureRange, step: 0.02,
                     readout: { $0.formatted(.percent.precision(.fractionLength(0))) },
                     detail: "Coasting stores pressure: a full second off the gas gives this much extra push for the first half second back on it. Solo only.")
            .accessibilityIdentifier("thrust-pressure-slider")
        TuningSlider(title: "Catch-up speed", value: $tuning.trailSpeed, range: TrackTuningSnapshot.trailSpeedRange, step: 0.01,
                     readout: { $0.formatted(.percent.precision(.fractionLength(0))) },
                     detail: "The handicap: how much more thrust and top speed last place has than the leader. Everyone between gets a share by place. Online it is the host's.")
            .accessibilityIdentifier("trail-speed-slider")
        TuningSlider(title: "Catch-up weapons", value: $tuning.trailBoost, range: TrackTuningSnapshot.trailBoostRange, step: 0.05,
                     readout: { $0.formatted(.percent.precision(.fractionLength(0))) },
                     detail: "How much harder last place's bolt lands than the leader's: shove, spin, stun and hull damage. Online it is the host's.")
            .accessibilityIdentifier("trail-boost-slider")
        TuningSlider(title: "Air turn", value: $tuning.airTurn, range: TrackTuningSnapshot.airTurnRange, step: 0.05,
                     readout: { $0.formatted(.percent.precision(.fractionLength(0))) },
                     detail: "How fast you turn in the air against the ground. Online flies 120%.")
            .accessibilityIdentifier("air-turn-slider")
        TuningSlider(title: "Berm face grip", value: $tuning.bermFaceGrip, range: TrackTuningSnapshot.bermFaceGripRange, step: 0.5,
                     readout: { $0.formatted(.number.precision(.fractionLength(1))) },
                     detail: "How hard a berm's face bites, so you can bank off it. 0 is as loose as the floor. Online flies 2.")
            .accessibilityIdentifier("berm-face-grip-slider")
        TuningSlider(title: "Edge friction", value: $tuning.edgeRim, range: TrackTuningSnapshot.edgeRimRange, step: 0.05,
                     readout: { $0.formatted(.percent.precision(.fractionLength(0))) },
                     detail: "How much a bare edge slows you before you slide off it. 0% is no help at all; 100% is how it was before build 229. Only matters with edge bumpers off. Online it is the host's.")
            .accessibilityIdentifier("edge-friction-slider")
    }

    private var edgeBumpers: some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle("Edge bumpers", isOn: $tuning.edgeBumpers)
                .accessibilityIdentifier("edge-bumpers-toggle")
            Text("Off, a bare edge holds nothing back: go over it and you are out, placed by how far you got. Put a ship out within 3 seconds of bumping, shooting or lassoing it and you score a point. Only berms, jumps, bunker teeth and guard rails hold you in. Online it is the host's choice; takes effect on the next grid.")
                .font(.text(12)).foregroundStyle(.secondary)
        }
    }

    private var thrustControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            TuningSlider(title: "Starting thrust", value: $tuning.glideStart,
                         range: GlideMode.startRange, step: 0.05,
                         readout: { $0.formatted(.percent.precision(.fractionLength(0))) })
            TuningSlider(title: "Thrust buildup", value: $tuning.glideBuildup,
                         range: GlideMode.buildupRange, step: 0.05,
                         readout: { $0.formatted(.percent.precision(.fractionLength(0))) },
                         detail: "Higher adds more thrust as you gain speed. At 0% the burn stays steady until you approach top speed.")
            Button("Reset thrust to 100%") {
                tuning.glideStart = GlideMode.stockStart
                tuning.glideBuildup = 1
            }
            .disabled(tuning.glideStart == GlideMode.stockStart && tuning.glideBuildup == 1)
        }
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                // Paused: what a pilot tweaks mid-race, first (Ian 2026-12-26).
                if restart != nil {
                    GroupBox("Quick settings") {
                        VStack(spacing: 14) {
                            edgeBumpers
                            if view3D { Race3DCameraSliders(details: false) }
                            jumpFeel
                        }
                    }
                    Text("Resume keeps your place and takes the changes.")
                        .font(.text(13)).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                GroupBox("Solo flight") {
                    VStack(alignment: .leading, spacing: 8) {
                        Toggle("Ice slide", isOn: $tuning.iceSlide)
                        if tuning.iceSlide {
                            Text("Coast without drag or sideways grip. Classic uses Surge thrust while ice slide is on. Online handling stays unchanged.")
                                .font(.text(13)).foregroundStyle(.secondary)
                        }
                        Picker("Solo flight", selection: $tuning.glideMode) {
                            Text("Classic").tag(GlideMode?.none)
                            ForEach(GlideMode.allCases, id: \.self) { mode in
                                Text(mode.rawValue.capitalized).tag(Optional(mode))
                            }
                        }
                        .pickerStyle(.segmented)
                        if tuning.glideMode != nil {
                            thrustControls
                        } else {
                            Text("Select Float, Flow or Surge to tune starting thrust and buildup.")
                                .font(.text(13)).foregroundStyle(.secondary)
                        }
                        if let restart {
                            Button("Apply and Restart Race", action: restart)
                                .buttonStyle(.borderedProminent)
                        }
                    }
                }
                Button {
                    tuning.reset()
                } label: {
                    Label("Reset to defaults", systemImage: "arrow.counterclockwise")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(.orange)
                .accessibilityIdentifier("reset-tuning-top")
                Text("Glide modes let you slide up the berm and back down. Carry more speed to ride higher. Bolts travel slower and the lasso pulls more gently.")
                    .font(.text(13))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                GroupBox("Race") {
                    VStack(spacing: 14) {
                        Menu {
                            Picker("Track", selection: $tuning.trackID) {
                                ForEach(TrackCatalog.blueprints, id: \.id) { blueprint in
                                    Text(blueprint.name).tag(blueprint.id)
                                }
                            }
                            .pickerStyle(.inline)
                        } label: {
                            HStack {
                                Text("Track").foregroundStyle(.primary)
                                Spacer()
                                Text(TrackCatalog.track(id: tuning.trackID).name)
                                    .multilineTextAlignment(.trailing)
                                Image(systemName: "chevron.up.chevron.down")
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.bordered)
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
                        if restart == nil { edgeBumpers }
                        TuningSlider(title: "Rival pace", value: $tuning.rivalPace, range: 0.6 ... 3.0, step: 0.01, detail: "How fast the bots fly. Higher is a tougher field.")
                        Text("Online frame rate isn't a setting: every board in a race draws at 120, or at 60 if any board can't do 120. Online, everyone flies the host's track, laps, speed and jump guidance, the host's berm curve, speed and squish, and the standard feel for everything else here.")
                            .font(.text(13))
                            .foregroundStyle(.secondary)
                    }
                }
                GroupBox("Flight") {
                    VStack(spacing: 14) {
                        TuningSlider(title: "Terminal speed", value: $tuning.terminalSpeed, range: TrackTuningSnapshot.terminalSpeedRange, step: 0.05, detail: "Top speed a ship settles at on full burn, relative to the original 1.0 cap. Default is 0.5 (half speed); down to 0.1. Kickers and slopes can still push past it.")
                            .disabled(tuning.glideMode != nil)
                        TuningSlider(title: "Turn rate", value: $tuning.turnRate, range: 2 ... 12, step: 0.25, detail: "How fast every ship swings its nose at full lock.")
                        TuningSlider(title: "Counter-turn burst (seconds)", value: $tuning.counterTurnBoostDuration, range: 0 ... 2, step: 0.1, detail: "Turn at least 270° against your travel to charge a forward burst (the flame glows), then press the gas to fire it when you choose. Set to 0 to disable.")
                        TuningSlider(title: "Friction (course drag)", value: $tuning.friction, range: 0 ... 5, step: 0.05, detail: "How hard drag pulls you back to cruise speed while burning above it. Coasting never drags.")
                            .disabled(tuning.glideMode != nil)
                        // The default sits at 3.0; the ceiling is above it so the slider can
                        // still go somewhere. Hull size is cosmetic -- every ship
                        // collides as `TrackConfiguration.shipRadius` whatever this says.
                        TuningSlider(title: "Ship size", value: $tuning.shipScale, range: TrackTuningSnapshot.shipScaleRange, step: 0.05, detail: "How big every ship really is: the size it collides at, and the size it is drawn.")
                        TuningSlider(title: "Drift grip", value: $tuning.drift, range: 0 ... 1, step: 0.05, detail: "How hard your path follows your nose round a turn. 0 is pure ice; higher is grippier.")
                            .disabled(tuning.glideMode != nil)
                        TuningSlider(title: "Carve edge buildup", value: $tuning.carveEdgeBuild, range: TrackTuningSnapshot.carveEdgeBuildRange, step: 0.05, detail: "How fast the carving edge packs under your hull when held across your path. Higher builds an edge sooner; 0 keeps it feathery with no buildup.")
                        TuningSlider(title: "Carve scrub bite", value: $tuning.carveScrub, range: TrackTuningSnapshot.carveScrubRange, step: 0.05, detail: "How hard a sideways hull checks speed and bites into a carve. Pointing along your path still glides freely.")
                        TuningSlider(title: "Ship weight", value: $tuning.shipWeight, range: 0.4 ... 3, step: 0.05, detail: "How heavy ships are in a bump. Light touches are a lean: you push the other ship off its line without anyone spinning or bouncing. Only hard hits, or a knock on a rear corner, spin a ship. Heavier takes a harder hit to spin and moves slower when leaned on.")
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
                                title: "SFX Volume",
                                value: $sfxVolume,
                                range: 0 ... 1,
                                step: 0.05,
                                readout: { "\(Int(($0 * 100).rounded()))%" },
                                detail: "Loudness of hits, bolts, beams and wrecks."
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
                                    SoundBank.shared.play(.railScrape, positionX: 0, volume: 0.8)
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
                        TuningSlider(title: "Glance bounce", value: $tuning.glanceBounce, range: 0 ... 0.95, step: 0.01, detail: "How much you bounce off a rail you hit at a shallow angle.")
                        TuningSlider(title: "Head-on bounce", value: $tuning.headOnBounce, range: 0 ... 0.95, step: 0.01, detail: "How much you bounce off a rail you hit square on.")
                        TuningSlider(
                            title: "Glance angle (still a glance up to)",
                            value: $tuning.glanceAngle,
                            range: 10 ... 70,
                            step: 1,
                            readout: { "\(Int($0.rounded()))°" },
                            detail: "Hits shallower than this are glances; steeper ones count as head-on."
                        )
                        TuningSlider(
                            title: "Speed kept on a head-on",
                            value: $tuning.headOnSpeedKept,
                            range: 0.3 ... 1,
                            step: 0.01,
                            readout: { "\(Int(($0 * 100).rounded()))%" },
                            detail: "Share of your along-rail speed you keep after a square rail hit."
                        )
                    }
                }
                GroupBox("Berm bowls (pink, outside)") {
                    VStack(spacing: 14) {
                        TuningSlider(title: "Berm height", value: $tuning.bermBowlSlope, range: 0 ... 6, step: 0.1, detail: "How much speed the climb to the rail eats. Higher = a taller wall that is harder to top. 0 = no bowl (the old flat rail). Each berm scales this with its own Slope in the builder.")
                        TuningSlider(title: "Berm steepness curve", value: $tuning.bermBowlCurve, range: TrackTuningSnapshot.bermBowlCurveRange, step: 0.25, detail: "How the face ramps up toward the rail. 1 = even (the old bowl). Higher = gentle low on the face, then a steep wall near the rail that shoves you back hard.")
                        TuningSlider(title: "Berm speed", value: $tuning.bermBowlSpeed, range: TrackTuningSnapshot.bermBowlSpeedRange, step: 0.05, detail: "The speed a bowl is built for. Raise it and the bowls hold faster ships off the rail; lower it and they're easier to top. Full burn is about 4-5.")
                        TuningSlider(title: "Berm drop soak", value: $tuning.bermBowlCarve, range: TrackTuningSnapshot.bermBowlCarveRange, step: 1, detail: "Coming back down off the bowl: how much of the drop bleeds off. It never adds forward speed and leaves rhythm pockets alone. 0 = off.")
                        TuningSlider(title: "Berm rebound", value: $tuning.bermBowlReturn, range: TrackTuningSnapshot.bermBowlReturnRange, step: 0.05, readout: { "\(Int(($0 * 100).rounded()))%" }, detail: "Corner berms: how much of the bowl's push you still get once you're heading back down. 100% hands back the whole climb and throws you back across the road (build 159). Lower = a softer drop.")
                        TuningSlider(title: "Jump repulsion", value: $tuning.bermPocketReturn, range: TrackTuningSnapshot.bermPocketReturnRange, step: 0.05, readout: { "\(Int(($0 * 100).rounded()))%" }, detail: "How hard the thin strip at a jump pushes you off the rail and forward. The approach stays open.")
                        TuningSlider(title: "Berm width", value: $tuning.bermBowlWidth, range: TrackTuningSnapshot.bermBowlWidthRange, step: 0.1, readout: { "\(Int(($0 * 50).rounded()))%" }, detail: "How far the face reaches in from the rail. 50% reaches the centreline; 100% reaches right across the road. Wider is a longer, bigger wave (the old 100% is 50%).")
                        TuningSlider(title: "Berm pump", value: $tuning.bermPump, range: TrackTuningSnapshot.bermPumpRange, step: 0.05, readout: { "\(Int(($0 * 100).rounded()))%" }, detail: "Share of the drop off a corner berm's face turned into speed along the road. Paid by height lost, so a berm ridden high gives more; never more than the climb took.")
                        TuningSlider(title: "Impact soak", value: $tuning.impactSoak, range: TrackTuningSnapshot.impactSoakRange, step: 0.05, readout: { "\(Int(($0 * 100).rounded()))%" }, detail: "Most of a hit's speed into a wall, jump face or landing that is soaked instead of bounced back. Reached by a hard square hit; a glance or soft touch keeps it all, and speed along the wall is never touched.")
                        TuningSlider(title: "Soft impact", value: $tuning.impactSoft, range: TrackTuningSnapshot.impactSoftRange, step: 0.1, readout: { String(format: "%.1f", $0) }, detail: "Speed into the wall under which a hit soaks nothing.")
                        TuningSlider(title: "Hard impact", value: $tuning.impactHard, range: TrackTuningSnapshot.impactHardRange, step: 0.1, readout: { String(format: "%.1f", $0) }, detail: "Speed into the wall from which a square hit soaks the most.")
                        TuningSlider(title: "Berm lip hold", value: $tuning.bermHold, range: 0 ... 4, step: 0.1, detail: "How firmly a berm holds a ship riding its rail through a corner. The mint lip rail itself always holds. Float, Flow and Surge turn this pull off.")
                        TuningSlider(title: "Berm drive", value: $tuning.bermDrive, range: 0 ... 0.3, step: 0.02, detail: "Extra along-the-rail speed when you do touch the rail on a berm.")
                    }
                }
                GroupBox("Ruts (cyan, inside)") {
                    VStack(spacing: 14) {
                        TuningSlider(title: "Rut drive", value: $tuning.insideBermDrive, range: 0 ... 0.3, step: 0.02, detail: "How fast the cut adds speed while your nose is in it. 0 = none.")
                        TuningSlider(title: "Rut hold", value: $tuning.insideBermHold, range: 0 ... 16, step: 0.5, detail: "0 turns the cuts off. Otherwise a cut takes your nose until you steer well off it.")
                        TuningSlider(title: "Rut steer", value: $tuning.insideBermSteer, range: 0 ... 8, step: 0.25, detail: "How fast the tail swings out to its slide once your nose is in.")
                    }
                }
                GroupBox("Rails") {
                    VStack(spacing: 14) {
                        TuningSlider(title: "Rail hold", value: $tuning.railHold, range: 0 ... 2.2, step: 0.1, detail: "How hard a plain rail pulls a riding ship against it.")
                        TuningSlider(title: "Rail scrape", value: $tuning.railScrape, range: 0 ... 1, step: 0.05, detail: "How much speed per second a plain rail scrapes off a ship riding it.")
                        TuningSlider(title: "Flat berm grab", value: $tuning.bermGrab, range: 0 ... 1, step: 0.05, detail: "Only berms with no bowl (hairpins, or Slope 0 in the builder): how much of a rail bounce they soak up.")
                    }
                }
                GroupBox("Slow-mo look") {
                    VStack(spacing: 14) {
                        TuningSlider(
                            title: "Slow-mo tint",
                            value: $slowLookIntensity,
                            range: SlowMoLook.intensityRange,
                            step: 0.05,
                            readout: { $0 == 0 ? "Off" : "\(Int(($0 * 100).rounded()))%" },
                            detail: "How strongly the screen washes with colour and darkens at the edges as the clock slows. It follows your own road, deeper in a tight corner and clear on a straight. 0 turns it off; this phone only, nothing is sent to other players."
                        )
                        VStack(alignment: .leading, spacing: 6) {
                            Picker("Slow-mo colour", selection: $slowLookHue) {
                                ForEach(SlowMoLook.Hue.allCases, id: \.rawValue) { hue in
                                    Text(hue.title).tag(hue.rawValue)
                                }
                            }
                            .pickerStyle(.segmented)
                            .accessibilityIdentifier("slow-look-hue")
                            Text("Ice is a cold blue, Violet and Amber are warm tones, Mono drains the colour.")
                                .font(.text(13))
                                .foregroundStyle(.secondary)
                        }
                        Button("Reset slow-mo look") {
                            slowLookIntensity = SlowMoLook.defaultIntensity
                            slowLookHue = SlowMoLook.defaultHue.rawValue
                        }
                        .buttonStyle(.bordered)
                    }
                }
                GroupBox("Jumps") {
                    VStack(spacing: 14) {
                        jumpFeel
                        TuningSlider(
                            title: "Jump guidance",
                            value: $tuning.jumpGuidance,
                            range: TrackTuningSnapshot.jumpGuidanceRange,
                            step: 0.5,
                            detail: "How firmly a ship thrown off a lip is steered along the jump's curve. 0 is off, a jump flies straight as in build 149. High values pull ships into the far wall. Online uses the host's value."
                        )
                        .accessibilityIdentifier("jump-guidance-slider")
                        TuningSlider(
                            title: "Jump guidance reach",
                            value: $tuning.jumpGuidanceReach,
                            range: TrackTuningSnapshot.jumpGuidanceReachRange,
                            step: 0.05,
                            detail: "How far off the curve a ship still counts as flying it. 0 turns the guidance off."
                        )
                        .accessibilityIdentifier("jump-guidance-reach-slider")
                    }
                }
                GroupBox("Hull repair") {
                    VStack(spacing: 14) {
                        TuningSlider(
                            title: "Repair each race",
                            value: $tuning.repairPerRace,
                            range: TrackTuningSnapshot.repairPerRaceRange,
                            step: 0.05,
                            readout: { "+\(Int(($0 * 100).rounded()))%" },
                            detail: "Hull restored at the start of every race after the first of a series."
                        )
                        TuningSlider(
                            title: "Starting hull floor",
                            value: $tuning.startHealthFloor,
                            range: TrackTuningSnapshot.startHealthFloorRange,
                            step: 0.05,
                            readout: { "\(Int(($0 * 100).rounded()))%" },
                            detail: "No ship starts a race with less hull than this, so a worn one does not blow up on its first touch after the green."
                        )
                        TuningSlider(
                            title: "Repair each lap",
                            value: $tuning.lapRepair,
                            range: TrackTuningSnapshot.lapRepairRange,
                            step: 0.01,
                            readout: { "+\(Int(($0 * 100).rounded()))%" },
                            detail: "Hull restored each time a ship crosses the start line to finish a lap."
                        )
                        TuningSlider(
                            title: "Self-repair",
                            value: $tuning.selfRepairRate,
                            range: TrackTuningSnapshot.selfRepairRateRange,
                            step: 0.002,
                            readout: { String(format: "%.1f%%/s", $0 * 100) },
                            detail: "Hull knit back each second once a ship has gone four seconds without taking damage. Online every board uses the standard values."
                        )
                    }
                    .disabled(!tuning.hullDamage)
                }
                GroupBox("Fuel (experimental)") {
                    VStack(alignment: .leading, spacing: 14) {
                        Toggle("Limited fuel: one tank a race", isOn: $tuning.limitedFuel)
                            .tint(.cyan)
                            .accessibilityIdentifier("limited-fuel-toggle")
                        Text("A full tank lasts about 22 seconds of nonstop thrust. At empty the engine cuts out (no thrust, no flame) until fuel is back.")
                            .font(.text(13))
                            .foregroundStyle(.secondary)
                        Toggle("Coast regen: refill while coasting", isOn: $tuning.fuelCoastRegen)
                            .tint(.green)
                            .accessibilityIdentifier("fuel-coast-regen-toggle")
                        Text("Off the gas and still moving, the tank refills about 2.8% a second. Needs Limited fuel.")
                            .font(.text(13))
                            .foregroundStyle(.secondary)
                        Toggle("Lap top-up: +10% at the start line", isOn: $tuning.fuelLapTopUp)
                            .tint(.orange)
                            .accessibilityIdentifier("fuel-lap-top-up-toggle")
                        Text("Each lap finished adds a tenth of a tank. Needs Limited fuel.")
                            .font(.text(13))
                            .foregroundStyle(.secondary)
                    }
                }
                GroupBox("Slow motion") {
                    VStack(spacing: 14) {
                        TuningSlider(
                            title: "Race speed",
                            value: $tuning.raceSpeed,
                            range: TrackTuningSnapshot.raceSpeedRange,
                            step: 0.05,
                            readout: { "\(Int(($0 * 100).rounded()))%" },
                            detail: "How fast the race clock runs. The physics never change, only how many ticks fly each second."
                        )
                        .accessibilityIdentifier("race-speed-slider")
                        Text("The race clock follows the road: the average of every pilot's bend. Your own screen slows by your own corner.")
                            .font(.text(12))
                            .foregroundStyle(.white.opacity(0.55))
                    }
                }
                GroupBox("Derby") {
                    VStack(spacing: 14) {
                        TuningSlider(title: "Weapon refire, solo (seconds)", value: $tuning.refireSeconds, range: 0.3 ... 1.5, step: 0.05, detail: "Wait between shots of bolt or beam. Online races use the default.")
                            .accessibilityIdentifier("refire-slider")
                        Toggle("Crash Out: any hard hit, wall or ship, blows you up", isOn: $tuning.crashOutMode)
                            .tint(.orange)
                            .accessibilityIdentifier("crash-out-toggle")
                        Group {
                            TuningSlider(
                                title: "Crash Out: wall slam speed",
                                value: $tuning.crashOutWallSpeed,
                                range: 0.6 ... 6,
                                step: 0.05,
                                detail: "Rail hit speed (square on) that blows your ship up. Glances never count."
                            )
                            TuningSlider(
                                title: "Crash Out: ship hit speed",
                                value: $tuning.crashOutShipSpeed,
                                range: 0.6 ... 6,
                                step: 0.05,
                                detail: "Closing speed between two ships that blows both up."
                            )
                        }
                        .disabled(!tuning.crashOutMode)
                        Toggle("Hull damage", isOn: $tuning.hullDamage)
                            .tint(.cyan)
                            .accessibilityIdentifier("hull-damage-toggle")
                        Group {
                            TuningSlider(title: "Damage per hit", value: $tuning.damagePerHit, range: 0 ... 0.8, step: 0.01, detail: "Hull lost on each nose-first hit. Hull repairs are under Hull repair, below.")
                            Toggle("Wreck at 100% hull damage", isOn: $tuning.wreckAtFullDamage)
                                .tint(.orange)
                                .accessibilityIdentifier("wreck-at-full-toggle")
                            TuningSlider(
                                title: "Power when wrecked",
                                value: $tuning.powerAtWreck,
                                range: 0.3 ... 1,
                                step: 0.01,
                                readout: { "\(Int(($0 * 100).rounded()))%" },
                                detail: "Thrust and steering left on a fully worn hull."
                            )
                        }
                        .disabled(!tuning.hullDamage)
                    }
                }
                Text("""
                Drift grip is how hard your nose pulls your path round a turn: \
                zero is pure ice, and the tail always hangs out further than \
                the nose. A glance settles you onto the rail and turns your nose with it, for \
                free. With hull damage \
                on, nose-first hits cost hull: each one takes thrust and steering \
                further toward the wreck floor, until a repair (below) mends it. Turn rate is how fast every ship swings its nose. Rails \
                only bend outward, harder the faster and squarer the hit, never \
                more than most of a hull.
                """)
                .font(.text(12))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                if let restart {
                    Button("Apply and Restart Race", action: restart)
                        .buttonStyle(.borderedProminent)
                        .tint(.cyan)
                        .accessibilityIdentifier("apply-race-tuning")
                }
                Button("Reset to defaults", role: .destructive) { tuning.reset() }
                    .buttonStyle(.bordered)
            }
            .padding(20)
        }
        .navigationTitle("Race Tuning")
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("race-tuning-screen")
    }
}
