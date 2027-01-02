import WARBLECore
import SpriteKit
import SwiftUI

/// The race: the scene full screen, the HUD across the top, the pads in the
/// margins, and the pause and results cards over it all.
struct TrackView: View {
    @Bindable var tuning: TrackTuningStore
    let exit: () -> Void
    /// Set for a Game Center race: no pause, no restart, and leaving leaves
    /// the match.
    let online: OnlineMatchCoordinator?
    /// A solo race flown while an invite or search is out, like ASTROSPIKE's
    /// warm-up bay. Leaving it withdraws the invite.
    let warmup: OnlineMatchCoordinator?
    /// Set for a test drive from the Track Builder: a way straight back to
    /// the track being built, instead of out to the garage.
    let backToBuilder: (() -> Void)?

    @State private var session: TrackSession
    @State private var showLeaveConfirmation = false
    /// Where the HUD ends, measured from the top of the glass.
    @State private var hudBottom: CGFloat = 0
    @AppStorage("largeControls") private var largeControls = false
    @AppStorage("leftHanded") private var leftHanded = false
    /// Dragging the pads about (`TouchControls`), from the pause card.
    @AppStorage("arrangePads") private var arrangingPads = false
    @AppStorage(ExperimentalControlStorage.modeKey) private var touchControlMode =
        ExperimentalControlStorage.Mode.classic.rawValue
    @State private var experimentalSettings = false
    @State private var specialCallout: String?
    /// The real 3D race view (phase 1, off by default).
    @AppStorage("warble.view3D") private var view3D = true
    /// The 3D camera's sliders are up over the paused race.
    @State private var settingCamera = false
    /// Online there is no pause: the corner button opens this over the live race.
    @State private var onlineMenu = false
    @Environment(\.scenePhase) private var scenePhase
    /// Spectating: the ship the camera is on, and whether a drag took it off.
    @State private var watched = 0
    @State private var lookingFree = false
    @State private var lastDrag: CGSize = .zero
    @State private var lastPinch: CGFloat = 1
    @State private var overviewOn = false
    @State private var hullDamageFlash = false
    @State private var lastHullDamage = 0.0
    /// The pit stop's repair reads as the bar filling during the lights:
    /// the bar holds the carried wear until this flips.
    @State private var startRepairApplied = true
    @State private var repairToast: Double?
    @State private var hullMending = false
    @State private var mendGeneration = 0

    init(
        tuning: TrackTuningStore,
        online: OnlineMatchCoordinator? = nil,
        warmup: OnlineMatchCoordinator? = nil,
        backToBuilder: (() -> Void)? = nil,
        exit: @escaping () -> Void
    ) {
        self.tuning = tuning
        self.online = online
        self.warmup = warmup
        self.backToBuilder = backToBuilder
        self.exit = exit
        // The warm-up is one race over and over, never a series.
        var snapshot = online == nil ? tuning.soloSnapshot : tuning.snapshot
        if warmup != nil { snapshot.races = 1 }
        _session = State(initialValue: TrackSession(tuning: snapshot, online: online))
    }

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                RaceSpriteView(scene: session.scene, onlineFrameRate: session.onlineFrameRate)
                    .ignoresSafeArea()
                    .accessibilityHidden(true)
                if view3D {
                    Race3DView(scene: session.scene, onlineFrameRate: session.onlineFrameRate)
                        .ignoresSafeArea()
                        .accessibilityHidden(true)
                }
                if session.loadCoverUp {
                    LoadingTrackCover()
                }
                if spectating {
                    spectatorSurface
                }
                VStack(spacing: 0) {
                    TrackHUD(
                        session: session,
                        pause: { if !session.isPaused { session.togglePause() } },
                        // A test drive restarts in one tap: same track,
                        // fresh grid, rails straight again.
                        reRace: backToBuilder != nil ? { session.apply(tuning.soloSnapshot) } : nil,
                        leave: { if online != nil { onlineMenu.toggle() } else { showLeaveConfirmation = true } }
                    )
                    .overlay(alignment: .top) {
                        if let warmup { WarmupBanner(online: warmup) }
                    }
                    .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).maxY } action: { hudBottom = $0 }
                    Group {
                        if touchControlMode == ExperimentalControlStorage.Mode.experimental.rawValue {
                            ExperimentalTouchControls(
                                torque: $session.torque,
                                thrust: $session.thrust,
                                fire: $session.fire,
                                rope: $session.rope,
                                largeControls: largeControls,
                                leftHanded: leftHanded,
                                arenaFrame: ArenaLayout.arenaFrame(in: geometry),
                                windowFrame: TouchControls.windowFrame(in: geometry),
                                weaponsLocked: session.weaponsLocked,
                                ropeAttached: session.ropeAttached,
                                boltAmmo: session.boltAmmo,
                                lassoAmmo: session.lassoAmmo,
                                online: session.isOnline,
                                playerGear: { session.playerGear },
                                onFirePulse: { session.pulseExperimentalFire() },
                                onRopePulse: { session.pulseExperimentalRope() },
                                onGearStep: { session.shiftGear(by: $0, onGas: $1) },
                                onSpecial: {
                                    specialCallout = "SPECIAL"
                                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                                        if specialCallout == "SPECIAL" { specialCallout = nil }
                                    }
                                }
                            )
                        } else {
                            TouchControls(
                                torque: $session.torque,
                                thrust: $session.thrust,
                                fire: $session.fire,
                                rope: $session.rope,
                                largeControls: largeControls,
                                leftHanded: leftHanded,
                                arenaFrame: ArenaLayout.arenaFrame(in: geometry),
                                windowFrame: TouchControls.windowFrame(in: geometry),
                                loadout: .racer,
                                weaponsLocked: session.weaponsLocked,
                                ropeAttached: session.ropeAttached,
                                boltAmmo: session.boltAmmo,
                                lassoAmmo: session.lassoAmmo,
                                online: session.isOnline
                            )
                        }
                    }
                    // Out of the race, the glass is the spectator's to drag.
                    .allowsHitTesting(!spectating)
                    .opacity(spectating ? 0 : 1)
                    .animation(.easeOut(duration: 0.3), value: spectating)
                }
                KeyboardControls(
                    torque: $session.torque,
                    thrust: $session.thrust,
                    fire: $session.fire,
                    rope: $session.rope,
                    onCommand: nil,
                    onGearStep: { session.shiftGear(by: $0) }
                )
                .frame(width: 0, height: 0)
                .allowsHitTesting(false)

                if session.tuning.hullDamage {
                    // Hangs under the pause button, in the corner above the
                    // steering pad. Centred down the side it sat on the
                    // slider's knob, and inset by the safe area a second time
                    // (the stack is already inside it) it straddled the pad's
                    // inner edge on the Duo's outer screen.
                    ThinEdgeHullMeter(damage: shownHullDamage, flash: hullDamageFlash, mending: hullMending)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .padding(.leading, 18)
                        .padding(.top, hudBottom + 10)
                        .allowsHitTesting(false)
                    if let restored = repairToast {
                        RepairToast(restored: restored)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                            .padding(.leading, 18)
                            .padding(.top, hudBottom + 10 + 176)
                            .transition(.move(edge: .leading).combined(with: .opacity))
                            .allowsHitTesting(false)
                    }
                }

                if session.limitedFuel {
                    FuelGauge(fuel: session.playerFuel)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                        .padding(.trailing, 18)
                        .padding(.top, hudBottom + 10)
                        .allowsHitTesting(false)
                        .transition(.opacity)
                }

                if let specialCallout {
                    Text(specialCallout)
                        .font(.display(22, weight: 700))
                        .foregroundStyle(.yellow)
                        .padding(.horizontal, 16).padding(.vertical, 8)
                        .background(.black.opacity(0.6), in: Capsule())
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                        .allowsHitTesting(false)
                        .transition(.scale.combined(with: .opacity))
                }

                if session.playerKills > 0 {
                    Text("KILLS \(session.playerKills)  +\(session.playerKills) PT")
                        .font(.display(13, weight: 700))
                        .foregroundStyle(Color(red: 1, green: 0.35, blue: 0.3))
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .background(.black.opacity(0.55), in: Capsule())
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                        .padding(.top, hudBottom + 10)
                        .allowsHitTesting(false)
                        .transition(.scale.combined(with: .opacity))
                }

                FlipMeter(charge: session.flipCharge, ready: session.flipReady)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .padding(.leading, session.tuning.hullDamage ? 66 : 18)
                    .padding(.top, hudBottom + 10)
                    .allowsHitTesting(false)

                if session.phase == .countdown {
                    StartLightsView(lit: session.redLights, green: false)
                        .allowsHitTesting(false)
                    TrackTitleCard(session: session)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                        .padding(.bottom, 18)
                        .allowsHitTesting(false)
                        .transition(.opacity)
                } else if session.showingGo {
                    StartLightsView(lit: 3, green: true)
                        .allowsHitTesting(false)
                        .transition(.opacity)
                } else if session.showingFinalLap {
                    Text("FINAL LAP")
                        .font(.display(34, weight: 700))
                        .tracking(3)
                        .foregroundStyle(.yellow)
                        .shadow(color: .black.opacity(0.6), radius: 6)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                        .padding(.top, hudBottom + 14)
                        .allowsHitTesting(false)
                        .transition(.opacity)
                        .accessibilityIdentifier("final-lap")
                }
                if session.showingWeaponsFree {
                    WeaponsFreeGlow()
                        .allowsHitTesting(false)
                    Label("WEAPONS FREE", systemImage: "scope")
                        .font(.figure(15, weight: 700))
                        .tracking(2)
                        .foregroundStyle(WeaponsFreeGlow.tint)
                        .shadow(color: .black.opacity(0.6), radius: 4)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                        // A two-lap race unlocks as FINAL LAP goes up: sit under it.
                        .padding(.top, hudBottom + (session.showingFinalLap ? 60 : 10))
                        .allowsHitTesting(false)
                        .transition(.opacity)
                        .accessibilityIdentifier("weapons-free")
                }
                if session.phase != .finished, session.launchCall != nil || session.phase == .racing && session.weaponsColdSecondsRemaining > 0 {
                    LaunchCallout(grade: session.launchCall, reaction: session.launchReaction,
                                  pumpsLeft: session.flooded ? session.pumpsLeft : nil,
                                  weaponsCold: session.weaponsColdSecondsRemaining,
                                  coldFirstLap: session.weaponsColdFirstLap)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                        .padding(.top, hudBottom + 10)
                        .allowsHitTesting(false)
                        .animation(.easeOut(duration: 0.2), value: session.launchCall)
                }
                if session.phase == .finished, warmup == nil, !session.everyPilotFinished {
                    LiveFinishBoard(session: session)
                        .padding(.top, hudBottom + 10)
                        .padding(.trailing, max(geometry.safeAreaInsets.trailing, 16))
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                        .allowsHitTesting(false)
                    SpectatorBar(
                        session: session,
                        watched: watched,
                        lookingFree: lookingFree,
                        overview: overviewOn,
                        step: stepWatched,
                        follow: { watch(watched) },
                        overviewToggle: {
                            session.scene.toggleOverview()
                            overviewOn = session.scene.isOverview
                            lookingFree = session.scene.freeLook
                        }
                    )
                    .padding(.bottom, max(geometry.safeAreaInsets.bottom, 12))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                } else if session.phase == .finished, warmup == nil {
                    RaceResultsOverlay(
                        session: session,
                        again: online == nil ? { session.nextRound() } : nil,
                        builder: backToBuilder.map { _ in toBuilder },
                        // Online one stray tap here ended the whole table
                        // (b219 link logs): ask first, like every other way out.
                        exit: online != nil ? { showLeaveConfirmation = true } : leave
                    )
                }
                if let failure = linkFailure {
                    LinkLostOverlay(
                        message: failure,
                        leave: leave,
                        rematch: online?.canRematch == true ? {
                            leave()
                            if let online { LobbyService.shared.rematch(using: online) }
                        } : nil
                    )
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Color.black.opacity(0.35).ignoresSafeArea())
                }
                // Online the race never stops (Ian 2026-12-27: "you can't change any
                // settings when you're online"): a small card over it, clear of the pads.
                if onlineMenu, online != nil, session.phase != .finished {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("RACE MENU").font(.text(12, .bold)).foregroundStyle(.secondary)
                        if view3D { Race3DCameraSliders(details: false) }
                        HStack {
                            Button("Leave Match", role: .destructive) { onlineMenu = false; showLeaveConfirmation = true }
                                .buttonStyle(.bordered)
                                .accessibilityIdentifier("online-menu-leave")
                            Spacer()
                            Button("Done") { onlineMenu = false }
                                .buttonStyle(.borderedProminent)
                                .accessibilityIdentifier("online-menu-done")
                        }
                    }
                    .padding(14)
                    .frame(width: 340)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
                    .padding(.top, 64)
                    .padding(.leading, 16)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .accessibilityIdentifier("online-menu")
                }
                // Out of the way while the pads are being arranged over the
                // paused race; DONE on the pads brings it back.
                if session.isPaused, session.phase != .finished, settingCamera {
                    // Clear glass in front of the pads: a miss is not a burn.
                    Color.clear.contentShape(Rectangle()).ignoresSafeArea()
                    Race3DCameraPanel(redraw: { session.scene.showStage3D() }, done: { settingCamera = false })
                        .padding(.bottom, 8)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                } else if session.isPaused, session.phase != .finished, !arrangingPads {
                    RacePauseOverlay(
                        tuning: tuning,
                        resume: applyAndResume,
                        restart: { session.apply(tuning.soloSnapshot) },
                        arrangePads: { arrangingPads = true },
                        camera: view3D ? { settingCamera = true } : nil,
                        builder: backToBuilder.map { _ in toBuilder },
                        leave: { showLeaveConfirmation = true }
                    )
                }
            }
            .accessibilityIdentifier("track-screen")
            .confirmationDialog(
                online != nil ? "Leave Match?" : warmup != nil ? "Leave Warm-Up?" : "Leave the Race?",
                isPresented: $showLeaveConfirmation,
                titleVisibility: .visible
            ) {
                if backToBuilder != nil {
                    Button("Back to Builder", action: toBuilder)
                }
                if warmup != nil {
                    // Waiting in the garage must not cost the invite: the
                    // whole point is that one ask stands until they answer.
                    Button("Wait in the Garage") {
                        session.stop()
                        exit()
                    }
                }
                Button(
                    online != nil ? "Leave Match" : warmup != nil ? "Withdraw Invites" : "Leave Race",
                    role: .destructive,
                    action: leave
                )
                Button(warmup != nil ? "Keep Warming Up" : "Keep Racing", role: .cancel) {}
            } message: {
                if warmup != nil {
                    Text("Waiting in the garage keeps every invite out. Withdrawing ends them.")
                }
            }
            .onChange(of: online?.status) { _, status in
                guard let online, !online.isAuthoritative, case .failed = status else { return }
                session.stop()
            }
            .onChange(of: warmup?.status) { _, status in
                // Picker cancelled, invite declined, search failed: nothing is
                // pending, so there is nothing to warm up for. Home shows why.
                // Not `== .idle`: a decline passes through idle to failed in
                // one stretch and only the last value may arrive here.
                guard let status else { return }
                switch status {
                case .matching, .connected: break
                case .idle, .failed: session.stop(); exit()
                }
            }
            .task(id: session.phase) {
                // Online, the table goes back to the lobby by itself a few
                // seconds after the last pilot is in -- never before, however
                // long they take. Nobody re-invites anybody.
                if let online, online.isAuthoritative, session.phase == .finished {
                    // ...and then for the rest of the field to race on, so
                    // a pilot wrecked in the lead gets passed by whoever
                    // would have passed them before the points are dealt.
                    while !Task.isCancelled, !session.everyPilotFinished || !session.raceSettled {
                        try? await Task.sleep(for: .seconds(1))
                    }
                    // A series' last round shows its results and then the
                    // final table (`RaceResultsOverlay`); give both a read.
                    let series = session.seriesAfterThisRace
                    try? await Task.sleep(for: .seconds(!series.isSingleRace && series.isComplete ? 14 : 6))
                    guard !Task.isCancelled else { return }
                    online.openLobby(recording: session.hostFinishingOrder, cars: session.hostCars)
                    return
                }
                // The warm-up never ends on a results card: a results exit
                // would withdraw the invite. Back to the grid instead.
                guard warmup != nil, session.phase == .finished else { return }
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled else { return }
                session.restart()
            }
            .onAppear {
                // A race never opens with its pads dead from an arrange left
                // on when the app last closed.
                arrangingPads = false
                session.setExperimentalTouchActive(
                    touchControlMode == ExperimentalControlStorage.Mode.experimental.rawValue
                )
                session.start()
            }
            .onChange(of: touchControlMode) { _, mode in
                session.setExperimentalTouchActive(mode == ExperimentalControlStorage.Mode.experimental.rawValue)
            }
            .onDisappear { session.stop() }
            .onChange(of: playInsets(in: geometry), initial: true) { _, insets in
                session.scene.playInsets = insets
            }
            .accessibilityAction(named: "Pause race") {
                if !session.isPaused { session.togglePause() }
            }
            .onChange(of: scenePhase) { _, phase in
                session.setApplicationActive(phase == .active)
            }
            .onChange(of: session.startRepair, initial: true) { _, repair in
                guard let repair else { startRepairApplied = true; return }
                // Show the wear the hull came in with, say what the pit stop
                // did, then let the bar fill to what it starts with.
                startRepairApplied = false
                showRepaired(repair.restored, holdSeconds: 2.4)
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(900))
                    startRepairApplied = true
                    hullMending = true
                    FeedbackCenter.shared.tap()
                    try? await Task.sleep(for: .milliseconds(1300))
                    hullMending = false
                }
            }
            .onChange(of: session.playerDamage) { old, damage in
                // Hull coming back: a lap's repair lands in one step, a quiet
                // spell's creeps. Either way the bar glows green while it fills.
                if damage < old - 0.0005, session.phase != .countdown {
                    // A lap's repair (2% by default) is worth saying; a quiet
                    // spell's creep (a fraction of a percent a frame) is not.
                    if old - damage >= 0.015 { showRepaired(old - damage, holdSeconds: 1.6) }
                    mendGeneration += 1
                    let generation = mendGeneration
                    hullMending = true
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(1400))
                        if generation == mendGeneration { hullMending = false }
                    }
                }
                if damage < lastHullDamage { lastHullDamage = damage }
                guard damage > lastHullDamage + 0.004 else { return }
                lastHullDamage = damage
                hullDamageFlash = true
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(280))
                    hullDamageFlash = false
                }
                FeedbackCenter.shared.damageTaken()
            }
            .onChange(of: spectating, initial: true) { _, now in
                session.scene.spectating = now
                lookingFree = false
                overviewOn = session.scene.isOverview
                guard now else { return }
                watched = defaultWatch
            }
            .onChange(of: watchedIsOut) { _, out in
                // The ship being watched wrecked: on to the next still flying.
                if out, spectating, !lookingFree { stepWatched(1) }
            }
        }
    }

    // MARK: Spectating

    /// The pilot's own race is over but the table's is not: they watch.
    /// Never solo (the results card comes straight up) or in a warm-up.
    private var spectating: Bool {
        online != nil && warmup == nil && session.phase == .finished && !session.everyPilotFinished
    }

    /// Every ship worth a look, in race order: anyone but us not wrecked.
    private var watchable: [Int] {
        session.board.standings.filter { $0 != 0 && !session.board.cars[$0].wrecked }
    }

    /// The first pilot still racing, else any ship still racing.
    private var defaultWatch: Int {
        let cars = session.board.cars
        let racing = watchable.filter { cars[$0].finishSeconds == nil }
        return racing.first { session.pilotName(ofCar: $0) != nil } ?? racing.first ?? watchable.first ?? 0
    }

    private var watchedIsOut: Bool {
        guard spectating else { return false }
        let cars = session.board.cars
        return !cars.indices.contains(watched) || cars[watched].wrecked
    }

    private func watch(_ car: Int) {
        watched = car
        lookingFree = false
        session.scene.watch(car: car)
        overviewOn = session.scene.isOverview
    }

    private func stepWatched(_ direction: Int) {
        let list = watchable
        guard !list.isEmpty else { return }
        let here = list.firstIndex(of: watched) ?? (direction > 0 ? -1 : 0)
        watch(list[(here + direction + list.count) % list.count])
    }

    /// Drag to look round the lap, pinch to zoom.
    private var spectatorSurface: some View {
        Color.clear
            .contentShape(Rectangle())
            .ignoresSafeArea()
            .gesture(
                DragGesture(minimumDistance: 6)
                    .onChanged { drag in
                        let move = CGSize(width: drag.translation.width - lastDrag.width, height: drag.translation.height - lastDrag.height)
                        lastDrag = drag.translation
                        session.scene.look(by: move)
                        lookingFree = true
                    }
                    .onEnded { _ in lastDrag = .zero }
                    .simultaneously(with: MagnifyGesture()
                        .onChanged { pinch in
                            session.scene.zoomView(by: pinch.magnification / lastPinch)
                            lastPinch = pinch.magnification
                        }
                        .onEnded { _ in lastPinch = 1 })
            )
            .accessibilityHidden(true)
    }

    private func leave() {
        session.stop()
        online?.note("LEFT BY PILOT · \(session.phase == .finished ? "RESULTS" : "MID-RACE")")
        online?.leaveMatch()
        warmup?.cancelMatchmaking()
        exit()
    }

    /// Out of a test drive and back to the track it drove, which the
    /// builder saved before the grid.
    private func toBuilder() {
        session.stop()
        backToBuilder?()
    }

    /// A guest whose host has gone has nothing left to draw.
    private var linkFailure: String? {
        // Host as well: a match that failed mid-race used to leave the host
        // racing alone with nothing said.
        guard let online, case let .failed(reason) = online.status else { return nil }
        return reason.userMessage
    }

    /// The lap fills everything below the HUD and between the pad columns:
    /// on a phone the pads own a column down each side and the map shrinks
    /// to stay out from under them. Station pads (iPad, a Duo opened out)
    /// float in the lower corners. Same grip rule as `TouchControls`.
    private func playInsets(in geometry: GeometryProxy) -> UIEdgeInsets {
        let window = TouchControls.windowFrame(in: geometry)
        let arena = ArenaLayout.arenaFrame(in: geometry)
        let phone = !ArenaLayout.holdsLikeAPad(window.size)
        return UIEdgeInsets(
            top: hudBottom + 6,
            left: phone ? max(geometry.safeAreaInsets.leading, arena.minX - window.minX) : geometry.safeAreaInsets.leading,
            bottom: 6,
            right: phone ? max(geometry.safeAreaInsets.trailing, window.maxX - arena.maxX) : geometry.safeAreaInsets.trailing
        )
    }

    /// The wear the bar shows: what the hull carried in until the pit stop's
    /// repair is revealed, then the live figure.
    private var shownHullDamage: Double {
        if !startRepairApplied, let repair = session.startRepair { return repair.before }
        return session.playerDamage
    }

    private func showRepaired(_ restored: Double, holdSeconds: Double) {
        withAnimation(.spring(duration: 0.35)) { repairToast = restored }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(holdSeconds))
            withAnimation(.easeIn(duration: 0.3)) { repairToast = nil }
        }
    }

    /// Untouched sliders just resume; changing physics updates live; changing track or grid restarts.
    private func applyAndResume() {
        if tuning.soloSnapshot == session.tuning {
            session.resume()
        } else {
            session.updateLiveTuning(tuning.soloSnapshot)
        }
    }
}

/// The rim of the screen flares once and fades as the weapons lock lifts:
/// seen from the corner of an eye, never over the track.
struct WeaponsFreeGlow: View {
    static let tint = Color(red: 1, green: 0.42, blue: 0.2)
    @State private var faded = false

    var body: some View {
        RoundedRectangle(cornerRadius: 40, style: .continuous)
            .strokeBorder(Self.tint, lineWidth: 8)
            .blur(radius: 12)
            .opacity(faded ? 0 : 0.85)
            .ignoresSafeArea()
            .onAppear { withAnimation(.easeOut(duration: 2.2)) { faded = true } }
    }
}
