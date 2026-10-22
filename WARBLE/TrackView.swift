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
    @Environment(\.scenePhase) private var scenePhase
    /// Spectating: the ship the camera is on, and whether a drag took it off.
    @State private var watched = 0
    @State private var lookingFree = false
    @State private var lastDrag: CGSize = .zero
    @State private var lastPinch: CGFloat = 1
    @State private var overviewOn = false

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
        var snapshot = tuning.snapshot
        if warmup != nil { snapshot.races = 1 }
        _session = State(initialValue: TrackSession(tuning: snapshot, online: online))
    }

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                SpriteView(scene: session.scene, options: [.ignoresSiblingOrder])
                    .ignoresSafeArea()
                    .accessibilityHidden(true)
                if spectating {
                    spectatorSurface
                }
                VStack(spacing: 0) {
                    TrackHUD(
                        session: session,
                        pause: { if !session.isPaused { session.togglePause() } },
                        // A test drive restarts in one tap: same track,
                        // fresh grid, rails straight again.
                        reRace: backToBuilder != nil ? { session.apply(tuning.snapshot) } : nil,
                        leave: { showLeaveConfirmation = true }
                    )
                    .overlay(alignment: .top) {
                        if let warmup { WarmupBanner(online: warmup) }
                    }
                    .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).maxY } action: { hudBottom = $0 }
                    TouchControls(
                        torque: $session.torque,
                        thrust: $session.thrust,
                        brake: $session.brake,
                        fire: $session.fire,
                        rope: $session.rope,
                        largeControls: largeControls,
                        leftHanded: leftHanded,
                        arenaFrame: ArenaLayout.arenaFrame(in: geometry),
                        windowFrame: TouchControls.windowFrame(in: geometry),
                        loadout: .racer,
                        weaponsLocked: session.state.phase != .finished && session.weaponsColdSecondsRemaining > 0,
                        ropeAttached: session.state.ropes.contains { $0.owner == 0 }
                    )
                    // Out of the race, the glass is the spectator's to drag.
                    .allowsHitTesting(!spectating)
                    .opacity(spectating ? 0 : 1)
                    .animation(.easeOut(duration: 0.3), value: spectating)
                }
                KeyboardControls(
                    torque: $session.torque,
                    thrust: $session.thrust,
                    brake: $session.brake,
                    fire: $session.fire,
                    rope: $session.rope,
                    onCommand: nil
                )
                .frame(width: 0, height: 0)
                .allowsHitTesting(false)

                if session.tuning.hullDamage {
                    // Hangs under the pause button, in the corner above the
                    // steering pad. Centred down the side it sat on the
                    // slider's knob, and inset by the safe area a second time
                    // (the stack is already inside it) it straddled the pad's
                    // inner edge on the Duo's outer screen.
                    ThinEdgeHullMeter(damage: session.state.player.damage)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .padding(.leading, 18)
                        .padding(.top, hudBottom + 10)
                        .allowsHitTesting(false)
                }

                if session.state.phase == .countdown {
                    StartLightsView(lit: session.redLights, green: false)
                        .allowsHitTesting(false)
                } else if session.showingGo {
                    StartLightsView(lit: 3, green: true)
                        .allowsHitTesting(false)
                        .transition(.opacity)
                } else if session.showingFinalLap {
                    Text("FINAL LAP")
                        .font(.system(size: 34, weight: .black, design: .rounded))
                        .tracking(3)
                        .foregroundStyle(.yellow)
                        .shadow(color: .black.opacity(0.6), radius: 6)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                        .padding(.top, hudBottom + 14)
                        .allowsHitTesting(false)
                        .transition(.opacity)
                        .accessibilityIdentifier("final-lap")
                }
                if session.state.phase != .finished, session.launchCall != nil || session.state.phase == .racing && session.weaponsColdSecondsRemaining > 0 {
                    LaunchCallout(grade: session.launchCall, reaction: session.launchReaction,
                                  pumpsLeft: session.flooded ? session.pumpsLeft : nil,
                                  weaponsCold: session.weaponsColdSecondsRemaining)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                        .padding(.top, hudBottom + 10)
                        .allowsHitTesting(false)
                        .animation(.easeOut(duration: 0.2), value: session.launchCall)
                }
                if session.state.phase == .finished, warmup == nil, !session.everyPilotFinished {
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
                } else if session.state.phase == .finished, warmup == nil {
                    RaceResultsOverlay(
                        session: session,
                        again: online == nil ? { session.nextRound() } : nil,
                        builder: backToBuilder.map { _ in toBuilder },
                        exit: leave
                    )
                }
                if let failure = linkFailure, session.state.phase != .finished {
                    LinkLostOverlay(message: failure, leave: leave)
                }
                // Out of the way while the pads are being arranged over the
                // paused race; DONE on the pads brings it back.
                if session.isPaused, session.state.phase != .finished, !arrangingPads {
                    RacePauseOverlay(
                        tuning: tuning,
                        resume: applyAndResume,
                        restart: { session.apply(tuning.snapshot) },
                        arrangePads: { arrangingPads = true },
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
            .task(id: session.state.phase) {
                // Online, the table goes back to the lobby by itself a few
                // seconds after the last pilot is in -- never before, however
                // long they take. Nobody re-invites anybody.
                if let online, online.isAuthoritative, session.state.phase == .finished {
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
                    online.openLobby(recording: session.hostFinishingOrder)
                    return
                }
                // The warm-up never ends on a results card: a results exit
                // would withdraw the invite. Back to the grid instead.
                guard warmup != nil, session.state.phase == .finished else { return }
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled else { return }
                session.restart()
            }
            .onAppear {
                // A race never opens with its pads dead from an arrange left
                // on when the app last closed.
                arrangingPads = false
                session.start()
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
            .onChange(of: spectating, initial: true) { _, now in
                session.scene.spectating = now
                lookingFree = false
                overviewOn = false
                guard now else { return }
                watch(defaultWatch)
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
        online != nil && warmup == nil && session.state.phase == .finished && !session.everyPilotFinished
    }

    /// Every ship worth a look, in race order: anyone but us not wrecked.
    private var watchable: [Int] {
        session.state.standings.filter { $0 != 0 && !session.state.cars[$0].wrecked }
    }

    /// The first pilot still racing, else any ship still racing.
    private var defaultWatch: Int {
        let cars = session.state.cars
        let racing = watchable.filter { cars[$0].finishSeconds == nil }
        return racing.first { session.pilotName(ofCar: $0) != nil } ?? racing.first ?? watchable.first ?? 0
    }

    private var watchedIsOut: Bool {
        let cars = session.state.cars
        return !cars.indices.contains(watched) || cars[watched].wrecked
    }

    private func watch(_ car: Int) {
        watched = car
        lookingFree = false
        session.scene.watch(car: car)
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
        guard let online, !online.isAuthoritative, case let .failed(reason) = online.status else { return nil }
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

    /// Untouched sliders just resume; changing physics updates live; changing track or grid restarts.
    private func applyAndResume() {
        if tuning.snapshot == session.tuning {
            session.resume()
        } else {
            session.updateLiveTuning(tuning.snapshot)
        }
    }
}

/// The invite's state over a warm-up race: who was asked, what each of them
/// said, and how long their seat is held. This is the screen Ian is actually
/// looking at while an invite is out, so it says everything the garage would.
private struct WarmupBanner: View {
    let online: OnlineMatchCoordinator
    @State private var now = ProcessInfo.processInfo.systemUptime

    var body: some View {
        VStack(spacing: 2) {
            Text(bannerTitle)
                .foregroundStyle(isFailed ? .orange : .yellow)
            if let summary = online.inviteRoster.waitingSummary(at: now) {
                Text(summary).foregroundStyle(.white.opacity(0.85))
            }
            ForEach(answered) { ticket in
                Text(ticket.line(at: now)).foregroundStyle(.white.opacity(0.6))
            }
            if let door = online.doorSecondsRemaining {
                Text("SEAT HELD · \(door / 60):\(String(format: "%02d", door % 60)) LEFT")
                    .foregroundStyle(.yellow.opacity(0.9))
            }
            if let notice = online.inviteNotice, online.inviteRoster.isEmpty {
                Text(notice.message).foregroundStyle(.white.opacity(0.85))
            }
        }
        .font(.system(size: 10, weight: .heavy, design: .monospaced))
        .lineLimit(1)
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 14))
        .padding(.top, 8)
        .allowsHitTesting(false)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("warmup-banner")
        .task {
            while !Task.isCancelled {
                now = ProcessInfo.processInfo.systemUptime
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    /// Pilots who have said something final, so the banner is not silent
    /// about a decline just because someone else is still thinking.
    private var answered: [InviteTicket] {
        online.inviteRoster.tickets.filter { !$0.state.isWaiting }
    }

    private var isFailed: Bool {
        if case .failed = online.status { return true }
        return false
    }

    private var bannerTitle: String {
        switch online.status {
        case .matching: "WARM-UP · WAITING FOR PILOT"
        case .connected: "WARM-UP · PILOT JOINED"
        case let .failed(reason): "WARM-UP · \(reason.userMessage.uppercased())"
        case .idle: "WARM-UP"
        }
    }
}

private struct TrackHUD: View {
    let session: TrackSession
    let pause: () -> Void
    /// Set on a test drive.
    let reRace: (() -> Void)?
    let leave: () -> Void

    var body: some View {
        let state = session.state
        let car = state.player
        HStack(alignment: .top, spacing: 16) {
            roundButton(
                "pause.fill",
                label: session.isOnline ? "Leave match" : "Pause and open race settings",
                id: "pause-race",
                action: session.isOnline ? leave : pause
            )
            if let reRace {
                roundButton(
                    "arrow.counterclockwise",
                    label: "Re-race from the grid",
                    id: "re-race",
                    action: reRace
                )
            }

            if session.fieldSize > 1 {
                stat(
                    "P\(state.place(of: 0))",
                    suffix: "/\(session.fieldSize)",
                    caption: "POSITION",
                    tint: session.color(ofCar: 0)
                )
                .accessibilityIdentifier("hud-position")
            }
            stat(
                "\(min(state.lapsToWin, car.lapsCompleted + 1))",
                suffix: "/\(state.lapsToWin)",
                caption: "LAP",
                tint: .white
            )
            .accessibilityIdentifier("hud-lap")

            let speedUnit = UserDefaults.standard.string(forKey: "speedUnit") ?? "KM/H"
            let displaySpeed = speedUnit == "MPH" ? Int((car.speed * 124.27).rounded()) : Int((car.speed * 200).rounded())
            let terminal = session.tuning.terminalSpeed
            let speedRatio = car.speed / max(terminal, 0.1)
            let speedTint: Color = speedRatio >= 1.0
                ? Color(red: 1.0, green: 0.35, blue: 0.1)
                : speedRatio >= 0.75
                ? .yellow
                : .cyan
            stat(
                "\(displaySpeed)",
                suffix: speedUnit,
                caption: "SPEED",
                tint: speedTint
            )
            .accessibilityIdentifier("hud-speed")
            VStack(alignment: .leading, spacing: 1) {
                HStack(alignment: .firstTextBaseline, spacing: 2) {
                    Text(String(format: "%.2f", car.lapClock))
                        .font(.system(size: 18, weight: .black, design: .monospaced))
                    Text("s")
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.6))
                }
                Text(Self.clock(car.bestLapSeconds))
                    .font(.system(size: 10, weight: .heavy, design: .monospaced))
                    .foregroundStyle(car.bestLapSeconds != nil ? Color.cyan : .white.opacity(0.6))
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 0)
            if let line = session.linkLine {
                VStack(alignment: .trailing, spacing: 2) {
                    Text(line)
                    if let meter = session.meterLine {
                        Text(meter).foregroundStyle(.white.opacity(0.7))
                    }
                    if let notice = session.online?.inviteNotice {
                        Text(notice.message).foregroundStyle(.orange)
                    }
                    // Who is who: each pilot in their ship's colour, in race order.
                    HStack(spacing: 8) {
                        ForEach(session.roster) { entry in
                            HStack(spacing: 3) {
                                Circle().fill(session.color(ofCar: entry.car)).frame(width: 8, height: 8)
                                Text("P\(entry.place) \(entry.name.prefix(10))")
                                    .foregroundStyle(session.color(ofCar: entry.car))
                            }
                        }
                    }
                    .accessibilityIdentifier("hud-roster")
                }
                .font(.system(size: 10, weight: .heavy, design: .monospaced))
                .multilineTextAlignment(.trailing)
                .lineLimit(2)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("hud-link")
            }
        }
        .padding(.horizontal, 18)
        .padding(.top, 8)
        .foregroundStyle(.white)
        .shadow(color: .black.opacity(0.6), radius: 3)
    }

    private func roundButton(_ symbol: String, label: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .bold))
                .frame(width: 38, height: 38)
                .background(.black.opacity(0.45), in: Circle())
                .overlay(Circle().stroke(.white.opacity(0.25)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityIdentifier(id)
    }

    private func stat(_ value: String, suffix: String, caption: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 1) {
                Text(value).font(.system(size: 24, weight: .black, design: .rounded))
                Text(suffix).font(.system(size: 13, weight: .bold, design: .rounded)).foregroundStyle(.white.opacity(0.6))
            }
            .monospacedDigit()
            Text(caption)
                .font(.system(size: 9, weight: .heavy, design: .rounded)).tracking(1.2)
                .foregroundStyle(tint)
        }
        .accessibilityElement(children: .combine)
    }

    /// A finishing time the way a board shows it: 1:23.45.
    static func raceClock(_ seconds: Double) -> String {
        let hundredths = Int((seconds * 100).rounded())
        return String(format: "%d:%02d.%02d", hundredths / 6000, hundredths / 100 % 60, hundredths % 100)
    }

    static func clock(_ seconds: Double?) -> String {
        guard let seconds else { return "BEST LAP --.--s" }
        return String(format: "BEST LAP %.2fs", seconds)
    }
}

/// Thin vertical edge meter: keeps top center clear while tracking hull damage.
private struct ThinEdgeHullMeter: View {
    let damage: Double

    var body: some View {
        let integrity = max(0, min(1, 1 - damage))
        let tint: Color = integrity > 0.66 ? .green : integrity > 0.33 ? .yellow : .red
        VStack(spacing: 5) {
            Text("HULL")
                .font(.system(size: 8, weight: .black, design: .rounded)).tracking(1)
                .foregroundStyle(tint)
            Text("\(Int((integrity * 100).rounded()))%")
                .font(.system(size: 8, weight: .bold, design: .monospaced))
                .foregroundStyle(.white.opacity(0.85))
            ZStack(alignment: .bottom) {
                Capsule()
                    .fill(.white.opacity(0.15))
                    .frame(width: 4, height: 110)
                Capsule()
                    .fill(tint)
                    .frame(width: 4, height: 110 * integrity)
                    .shadow(color: tint.opacity(0.7), radius: 3)
            }
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 5)
        .background(.black.opacity(0.4), in: Capsule())
        .overlay(Capsule().stroke(.white.opacity(0.2), lineWidth: 0.8))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Hull \(Int((integrity * 100).rounded())) percent")
        .accessibilityIdentifier("hud-hull")
    }
}

/// Paused mid-race: the sliders, a way back in, and a way out.
private struct RacePauseOverlay: View {
    @Bindable var tuning: TrackTuningStore
    let resume: () -> Void
    let restart: () -> Void
    /// Hides this card and lets the pads be dragged over the paused race.
    let arrangePads: () -> Void
    /// Set on a test drive.
    let builder: (() -> Void)?
    let leave: () -> Void

    var body: some View {
        ZStack {
            Color.black.opacity(0.65).ignoresSafeArea()
            NavigationStack {
                RaceTuningView(tuning: tuning, restart: restart)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Resume", action: resume)
                                .accessibilityIdentifier("resume-race")
                        }
                        ToolbarItem(placement: .primaryAction) {
                            Button("Arrange Pads", action: arrangePads)
                                .accessibilityIdentifier("arrange-pads-paused")
                        }
                        if let builder {
                            ToolbarItem(placement: .primaryAction) {
                                Button("Back to Builder", action: builder)
                                    .accessibilityIdentifier("back-to-builder-paused")
                            }
                        }
                        ToolbarItem(placement: .primaryAction) {
                            Button("Leave", role: .destructive, action: leave)
                                .accessibilityIdentifier("leave-race-paused")
                        }
                    }
            }
            .frame(maxWidth: 620, maxHeight: 460)
            .background(.black.opacity(0.9), in: RoundedRectangle(cornerRadius: 22))
            .clipShape(RoundedRectangle(cornerRadius: 22))
            .overlay(RoundedRectangle(cornerRadius: 22).stroke(.white.opacity(0.25)))
            .padding(20)
        }
        .accessibilityIdentifier("race-pause")
    }
}

/// After the flag: this round's results first, then -- in a Grand Prix --
/// the table re-sorted on the points just won, like Mario Kart. On a
/// series' last round the table flips over by itself and is the only way
/// on to a new series, so nobody misses who took the cup.
private struct RaceResultsOverlay: View {
    let session: TrackSession
    /// Nil online: the grid belongs to the whole table.
    let again: (() -> Void)?
    /// Set on a test drive.
    let builder: (() -> Void)?
    let exit: () -> Void

    @State private var showingStandings = false
    /// Seconds the final round's own results stay up before the table.
    private static let finalRoundSeconds = 5.0

    var body: some View {
        let series = session.seriesAfterThisRace
        let inSeries = !series.isSingleRace
        let seriesOver = inSeries && series.isComplete
        VStack(spacing: 12) {
            if inSeries, showingStandings {
                standings(series)
                    .transition(.asymmetric(insertion: .move(edge: .trailing), removal: .move(edge: .leading)).combined(with: .opacity))
            } else {
                roundResults(series)
                    .transition(.asymmetric(insertion: .move(edge: .leading), removal: .move(edge: .leading)).combined(with: .opacity))
            }
            if session.fieldRacingOn {
                Text("THE FIELD RACES ON · PLACES SETTLE WHEN THEY ARE IN")
                    .font(.system(size: 10, weight: .heavy, design: .monospaced))
                    .foregroundStyle(.orange.opacity(0.85))
            } else if session.online != nil {
                Text(seriesOver ? "EVERY PILOT IS IN · FINAL TABLE · THEN THE LOBBY" : "EVERY PILOT IS IN · SAME TABLE · BACK TO THE VOTE")
                    .font(.system(size: 10, weight: .heavy, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.65))
            }
            buttons(series)
        }
        .padding(20)
        .frame(maxWidth: 560)
        .background(.black.opacity(0.85), in: RoundedRectangle(cornerRadius: 22))
        .overlay(RoundedRectangle(cornerRadius: 22).stroke(.white.opacity(0.25)))
        .padding(.vertical, 8)
        .foregroundStyle(.white)
        .accessibilityIdentifier("race-results")
        .task {
            guard seriesOver else { return }
            try? await Task.sleep(for: .seconds(Self.finalRoundSeconds))
            guard !Task.isCancelled, !showingStandings else { return }
            withAnimation(.spring(duration: 0.45)) { showingStandings = true }
        }
    }

    // MARK: The round

    private func roundResults(_ series: GrandPrix) -> some View {
        let state = session.state
        let place = state.place(of: 0)
        let solo = session.fieldSize == 1
        let inSeries = !series.isSingleRace
        let seriesPlace = (series.standings.firstIndex(of: 0) ?? 0) + 1
        let round = series.isComplete ? "FINAL ROUND" : "ROUND \(series.roundsDone) OF \(series.rounds)"
        return VStack(spacing: 10) {
            if session.isNewPersonalBest, let pbTime = session.newPersonalBestSeconds, let hundredths = session.newPersonalBestHundredths {
                PersonalBestBanner(time: pbTime, hundredths: hundredths, trackID: session.tuning.trackID)
            }
            VStack(spacing: 2) {
                Text(state.cars[0].wrecked ? "WRECKED · P\(place)" : solo ? "TIME TRIAL" : place == 1 ? "CHEQUERED FLAG" : "FINISHED P\(place)")
                    .font(.system(size: 28, weight: .black, design: .rounded)).tracking(2)
                    .foregroundStyle(place == 1 ? Color.cyan : .orange)
                if inSeries {
                    Text("GRAND PRIX · \(round)" + (solo ? "" : " · YOU ARE P\(seriesPlace) ON \(series.points(of: 0)) PTS"))
                        .font(.system(size: 11, weight: .heavy, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.7))
                }
            }
            VStack(spacing: 4) {
                HStack(spacing: 10) {
                    Spacer(minLength: 0)
                    Text("RACE").frame(width: 70, alignment: .trailing)
                    Text("BEST LAP").frame(width: 70, alignment: .trailing)
                    if inSeries {
                        Text("+PTS").frame(width: 42, alignment: .trailing)
                        Text("TOTAL").frame(width: 48, alignment: .trailing)
                    }
                    if session.tuning.hullDamage {
                        Text("HULL").frame(width: 42, alignment: .trailing)
                    }
                }
                .font(.system(size: 9, weight: .heavy, design: .monospaced))
                .foregroundStyle(.white.opacity(0.5))
                fitted(VStack(spacing: 4) {
                    ForEach(Array(state.standings.enumerated()), id: \.element) { position, car in
                        raceRow(place: position + 1, car: car, state: state, series: inSeries ? series : nil)
                    }
                })
            }
            .font(.system(size: 13, weight: .semibold, design: .monospaced))
        }
    }

    private func raceRow(place: Int, car index: Int, state: TrackState, series: GrandPrix?) -> some View {
        let car = state.cars[index]
        let result = car.finishSeconds.map(TrackHUD.raceClock)
            ?? (car.wrecked ? "WRECKED" : "LAP \(min(state.lapsToWin, car.lapsCompleted + 1))")
        return HStack(spacing: 10) {
            Text("P\(place)").frame(width: 34, alignment: .leading)
            Circle().fill(session.color(ofCar: index)).frame(width: 10, height: 10)
            name(of: index)
            Spacer(minLength: 8)
            Text(result).frame(width: 70, alignment: .trailing)
            Text(Self.lapTime(car.bestLapSeconds)).frame(width: 70, alignment: .trailing)
                .foregroundStyle(.white.opacity(0.7))
            if let series {
                Text("+\(GrandPrix.points(forPlace: place))").frame(width: 42, alignment: .trailing)
                    .foregroundStyle(.white.opacity(0.7))
                Text("\(series.points(of: index))").frame(width: 48, alignment: .trailing)
                    .fontWeight(.black)
            }
            if session.tuning.hullDamage {
                Text("\(Int((max(0, 1 - car.damage) * 100).rounded()))%").frame(width: 42, alignment: .trailing)
                    .foregroundStyle(.white.opacity(0.7))
            }
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: The table

    private func standings(_ series: GrandPrix) -> some View {
        let solo = session.fieldSize == 1
        let seriesPlace = (series.standings.firstIndex(of: 0) ?? 0) + 1
        let over = series.isComplete
        return VStack(spacing: 10) {
            VStack(spacing: 2) {
                if over {
                    Text(solo ? "GRAND PRIX OVER" : seriesPlace == 1 ? "CHAMPION" : "GRAND PRIX P\(seriesPlace)")
                        .font(.system(size: 30, weight: .black, design: .rounded)).tracking(2)
                        .foregroundStyle(seriesPlace == 1 ? Color.yellow : .orange)
                    Text("FINAL STANDINGS · \(series.rounds) ROUNDS")
                        .font(.system(size: 11, weight: .heavy, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.7))
                } else {
                    Text("GRAND PRIX STANDINGS")
                        .font(.system(size: 24, weight: .black, design: .rounded)).tracking(2)
                        .foregroundStyle(.cyan)
                    Text("AFTER ROUND \(series.roundsDone) OF \(series.rounds) · NEXT GRID IN THIS ORDER")
                        .font(.system(size: 11, weight: .heavy, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.7))
                }
            }
            VStack(spacing: 4) {
                HStack(spacing: 6) {
                    Spacer(minLength: 0)
                    ForEach(0 ..< series.rounds, id: \.self) { round in
                        Text("R\(round + 1)").frame(width: 26, alignment: .trailing)
                    }
                    Text("PTS").frame(width: 44, alignment: .trailing)
                }
                .font(.system(size: 9, weight: .heavy, design: .monospaced))
                .foregroundStyle(.white.opacity(0.5))
                fitted(VStack(spacing: 4) {
                    ForEach(Array(series.standings.enumerated()), id: \.element) { position, car in
                        standingsRow(place: position + 1, car: car, series: series)
                    }
                })
            }
            .font(.system(size: 13, weight: .semibold, design: .monospaced))
        }
    }

    private func standingsRow(place: Int, car index: Int, series: GrandPrix) -> some View {
        let medal: Color? = series.isComplete
            ? [Color.yellow, Color(white: 0.8), Color(red: 0.85, green: 0.55, blue: 0.3)].dropFirst(place - 1).first
            : nil
        return HStack(spacing: 6) {
            Text("P\(place)").frame(width: 34, alignment: .leading)
                .foregroundStyle(medal ?? .white)
                .fontWeight(medal == nil ? .semibold : .black)
            Circle().fill(session.color(ofCar: index)).frame(width: 10, height: 10)
            name(of: index)
            Spacer(minLength: 8)
            ForEach(0 ..< series.rounds, id: \.self) { round in
                let finish = round < series.results.count ? series.results[round].firstIndex(of: index).map { "\($0 + 1)" } : nil
                Text(finish ?? "·").frame(width: 26, alignment: .trailing)
                    .foregroundStyle(finish == "1" ? Color.yellow : .white.opacity(0.7))
            }
            Text("\(series.points(of: index))").frame(width: 44, alignment: .trailing)
                .fontWeight(.black)
                .foregroundStyle(medal ?? .white)
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: Shared

    @ViewBuilder
    private func buttons(_ series: GrandPrix) -> some View {
        let inSeries = !series.isSingleRace
        let over = inSeries && series.isComplete
        HStack(spacing: 12) {
            if inSeries {
                Button {
                    withAnimation(.spring(duration: 0.4)) { showingStandings.toggle() }
                } label: {
                    Text(showingStandings ? "RACE RESULTS" : over ? "FINAL STANDINGS" : "STANDINGS")
                        .frame(minWidth: 110, minHeight: 34).contentShape(Rectangle())
                }
                .buttonStyle(.bordered)
                .tint(.yellow)
                .accessibilityIdentifier("results-standings")
            }
            if let online = session.online, online.isAuthoritative {
                Button { online.openLobby(recording: session.hostFinishingOrder) } label: {
                    Text("VOTE NEXT TRACK").frame(minWidth: 150, minHeight: 34).contentShape(Rectangle())
                }
                .buttonStyle(.borderedProminent)
                .tint(.cyan)
                .accessibilityIdentifier("results-next-vote")
            }
            // A finished series starts over only from its final table.
            if let again, !over || showingStandings {
                Button(action: again) {
                    Text(!inSeries ? "RACE AGAIN" : over ? "NEW GRAND PRIX" : "NEXT RACE")
                        .frame(minWidth: 120, minHeight: 34).contentShape(Rectangle())
                }
                .buttonStyle(.borderedProminent)
                .tint(.cyan)
                .disabled(session.fieldRacingOn)
                .accessibilityIdentifier("race-again")
            }
            if let builder {
                Button(action: builder) {
                    Text("BACK TO BUILDER").frame(minWidth: 140, minHeight: 34).contentShape(Rectangle())
                }
                .buttonStyle(.bordered)
                .tint(.cyan)
                .accessibilityIdentifier("results-builder")
            }
            Button(action: exit) {
                Text(again == nil ? "LEAVE MATCH" : "LEAVE").frame(minWidth: 90, minHeight: 34).contentShape(Rectangle())
            }
            .buttonStyle(.bordered)
            .tint(.white)
            .accessibilityIdentifier("results-leave")
        }
        .font(.system(size: 14, weight: .bold, design: .rounded))
    }

    private func name(of index: Int) -> some View {
        Text(index == 0 ? "YOU" : session.racerName(ofCar: index))
            .lineLimit(1)
            .fontWeight(index == 0 ? .black : .semibold)
    }

    /// A full field does not fit a landscape phone with the banner and the
    /// buttons; then, and only then, the rows scroll.
    private func fitted<Rows: View>(_ rows: Rows) -> some View {
        ViewThatFits(in: .vertical) {
            rows
            ScrollView(.vertical, showsIndicators: true) { rows }
        }
    }

    /// The column is headed BEST LAP, so the cell is just the time.
    static func lapTime(_ seconds: Double?) -> String {
        seconds.map { String(format: "%.2fs", $0) } ?? "--.--"
    }
}

/// Three reds coming on a second apart, then -- after a hold nobody can
/// count -- all green. Replaces the old 3-2-1: the start is a reaction.
struct StartLightsView: View {
    /// Reds lit: none while staging, then one to three.
    let lit: Int
    let green: Bool

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 14) {
                ForEach(0 ..< 3, id: \.self) { index in
                    light(on: green || index < lit)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(.black.opacity(0.7), in: Capsule())
            .overlay(Capsule().stroke(.white.opacity(0.2)))
            Text(green ? "GO" : lit == 0 ? "STAGING" : lit < 3 ? "GET READY" : "WAIT FOR GREEN")
                .font(.system(size: green ? 40 : 14, weight: .black, design: .rounded))
                .tracking(green ? 4 : 2)
                .foregroundStyle(green ? Color.green : .white.opacity(0.75))
            if !green {
                Text("GAS ON THE GREEN FOR A LAUNCH · TOO EARLY STALLS")
                    .font(.caption2.monospaced().weight(.bold))
                    .tracking(1)
                    .foregroundStyle(.white.opacity(0.55))
            }
        }
        .animation(.easeOut(duration: 0.08), value: lit)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(green ? "Go" : "\(lit) red lights")
        .accessibilityIdentifier("countdown")
    }

    private func light(on: Bool) -> some View {
        let color: Color = green ? .green : .red
        return Circle()
            .fill(on ? color : Color.white.opacity(0.08))
            .frame(width: 34, height: 34)
            .overlay(Circle().stroke(.white.opacity(on ? 0.5 : 0.15), lineWidth: 1.5))
            .shadow(color: on ? color.opacity(0.9) : .clear, radius: 12)
    }
}

/// The pilot's start, called under the HUD, and how long the weapons stay
/// cold after it.
private struct LaunchCallout: View {
    let grade: LaunchGrade?
    let reaction: Double
    /// A flooded engine: pumps of the gas still owed, nil once it runs.
    let pumpsLeft: Int?
    let weaponsCold: Double

    var body: some View {
        VStack(spacing: 4) {
            if let grade {
                Text(title(grade))
                    .font(.system(size: 26, weight: .black, design: .rounded))
                    .tracking(2.5)
                    .foregroundStyle(tint(grade))
                    .shadow(color: tint(grade).opacity(0.6), radius: 8)
                    .transition(.scale(scale: 1.3).combined(with: .opacity))
                    .accessibilityIdentifier("launch-call")
                if grade != .jumped {
                    Text("\(Int((min(max(reaction.isFinite ? reaction : 0, 0), 10) * 1000).rounded())) ms")
                        .font(.system(size: 14, weight: .heavy, design: .monospaced))
                        .foregroundStyle(tint(grade))
                        .accessibilityIdentifier("launch-reaction")
                }
            }
            if let pumpsLeft {
                Text(pumpsLeft > 0 ? "PUMP THE GAS  " + String(repeating: "●", count: pumpsLeft) : "ENGINE CATCHING…")
                    .font(.system(size: 13, weight: .heavy, design: .monospaced))
                    .foregroundStyle(.orange)
                    .accessibilityIdentifier("relight-pumps")
            }
            if weaponsCold > 0 {
                Label("WEAPONS ARM IN \(Int(weaponsCold.rounded(.up)))", systemImage: "lock.fill")
                    .font(.system(size: 10, weight: .heavy, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.6))
                    .accessibilityIdentifier("weapons-cold")
            }
        }
        .shadow(color: .black.opacity(0.6), radius: 4)
    }

    private func title(_ grade: LaunchGrade) -> String {
        switch grade {
        case .perfect: "PERFECT LAUNCH"
        case .good: "GOOD LAUNCH"
        case .late: "LATE LAUNCH"
        case .jumped: "ENGINE FLOODED"
        }
    }

    private func tint(_ grade: LaunchGrade) -> Color {
        switch grade {
        case .perfect: .green
        case .good: .cyan
        case .late: .yellow
        case .jumped: .red
        }
    }
}

/// Mario Kart's finish: the race runs on behind a narrow board, and each
/// pilot's time drops into it as they cross. The full results card, and the
/// vote after it, wait for the last pilot at the table.
private struct LiveFinishBoard: View {
    let session: TrackSession

    var body: some View {
        let state = session.state
        let place = state.place(of: 0)
        let waiting = session.pilotsStillRacing
        VStack(alignment: .leading, spacing: 8) {
            Text(state.cars[0].wrecked ? "WRECKED · P\(place)" : place == 1 ? "CHEQUERED FLAG" : "FINISHED P\(place)")
                .font(.system(size: 20, weight: .black, design: .rounded)).tracking(1.5)
                .foregroundStyle(place == 1 ? Color.cyan : .orange)
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(state.standings.enumerated()), id: \.element) { position, index in
                    row(place: position + 1, car: index, state: state)
                }
            }
            .font(.system(size: 12, weight: .semibold, design: .monospaced))
            .animation(.spring(duration: 0.35), value: state.finishOrder)
            Text(waiting == 1 ? "WAITING ON 1 PILOT" : "WAITING ON \(waiting) PILOTS")
                .font(.system(size: 10, weight: .heavy, design: .monospaced))
                .foregroundStyle(.white.opacity(0.65))
        }
        .padding(14)
        .frame(width: 250, alignment: .leading)
        .background(.black.opacity(0.75), in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(.white.opacity(0.2)))
        .foregroundStyle(.white)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("live-finish-board")
    }

    private func row(place: Int, car index: Int, state: TrackState) -> some View {
        let car = state.cars[index]
        let finished = car.finishSeconds != nil
        let status = car.finishSeconds.map(TrackHUD.raceClock)
            ?? (car.wrecked ? "WRECKED" : "LAP \(min(state.lapsToWin, car.lapsCompleted + 1))/\(state.lapsToWin)")
        return HStack(spacing: 6) {
            Text("P\(place)").frame(width: 26, alignment: .leading)
            Circle().fill(session.color(ofCar: index)).frame(width: 8, height: 8)
            Text(index == 0 ? "YOU" : session.racerName(ofCar: index))
                .lineLimit(1)
                .fontWeight(index == 0 ? .black : .semibold)
            Spacer(minLength: 6)
            Text(status)
                .foregroundStyle(finished ? .white : car.wrecked ? .orange : .white.opacity(0.5))
        }
        .transition(.move(edge: .trailing).combined(with: .opacity))
    }
}

/// Out of the race while the table still flies: whose ship the camera is
/// on, arrows to the next, a way back onto it after a drag, and the whole
/// lap at a tap.
private struct SpectatorBar: View {
    let session: TrackSession
    let watched: Int
    let lookingFree: Bool
    let overview: Bool
    let step: (Int) -> Void
    let follow: () -> Void
    let overviewToggle: () -> Void

    var body: some View {
        let state = session.state
        let car = state.cars.indices.contains(watched) ? state.cars[watched] : nil
        VStack(spacing: 6) {
            HStack(spacing: 8) {
                arrow("chevron.left", label: "Previous ship") { step(-1) }
                    .accessibilityIdentifier("spectate-previous")
                Button(action: follow) {
                    HStack(spacing: 8) {
                        if watched != 0 {
                            Circle().fill(session.color(ofCar: watched)).frame(width: 12, height: 12)
                        }
                        VStack(alignment: .leading, spacing: 1) {
                            Text(lookingFree ? "FREE LOOK" : "WATCHING")
                                .font(.system(size: 9, weight: .heavy, design: .monospaced))
                                .foregroundStyle(.white.opacity(0.6))
                            Text(watched == 0 ? "NOBODY LEFT FLYING" : session.racerName(ofCar: watched))
                                .font(.system(size: 15, weight: .black, design: .rounded))
                                .lineLimit(1)
                        }
                        Spacer(minLength: 4)
                        if lookingFree {
                            Label("FOLLOW", systemImage: "scope")
                                .font(.system(size: 11, weight: .heavy, design: .rounded))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5)
                                .background(.cyan.opacity(0.3), in: Capsule())
                        } else if let car {
                            Text(car.finishSeconds != nil ? "FINISHED" : "P\(state.place(of: watched)) · LAP \(min(state.lapsToWin, car.lapsCompleted + 1))/\(state.lapsToWin)")
                                .font(.system(size: 11, weight: .heavy, design: .monospaced))
                                .foregroundStyle(.white.opacity(0.8))
                        }
                    }
                    .padding(.horizontal, 12)
                    .frame(width: 250, height: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("spectate-follow")
                arrow("chevron.right", label: "Next ship") { step(1) }
                    .accessibilityIdentifier("spectate-next")
                arrow(overview ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right", label: overview ? "Close up" : "Whole lap", action: overviewToggle)
                    .accessibilityIdentifier("spectate-overview")
            }
            .padding(6)
            .background(.black.opacity(0.75), in: Capsule())
            .overlay(Capsule().stroke(.white.opacity(0.2)))
            Text("DRAG TO LOOK · PINCH TO ZOOM")
                .font(.system(size: 9, weight: .heavy, design: .monospaced))
                .foregroundStyle(.white.opacity(0.55))
                .shadow(color: .black, radius: 3)
                .allowsHitTesting(false)
        }
        .foregroundStyle(.white)
        .accessibilityIdentifier("spectator-bar")
    }

    private func arrow(_ symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 16, weight: .heavy))
                .frame(width: 44, height: 44)
                .background(.white.opacity(0.1), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

/// The host has gone: say so, and offer the only way on.
private struct LinkLostOverlay: View {
    let message: String
    let leave: () -> Void

    var body: some View {
        VStack(spacing: 14) {
            Text("LINK LOST")
                .font(.system(size: 28, weight: .black, design: .rounded)).tracking(2)
                .foregroundStyle(.orange)
            Text(message.uppercased())
                .font(.system(size: 13, weight: .bold, design: .monospaced))
                .multilineTextAlignment(.center)
            Button(action: leave) {
                Text("LEAVE MATCH").frame(minWidth: 140, minHeight: 34).contentShape(Rectangle())
            }
            .buttonStyle(.borderedProminent)
            .tint(.orange)
            .accessibilityIdentifier("link-lost-leave")
        }
        .padding(24)
        .frame(maxWidth: 460)
        .background(.black.opacity(0.85), in: RoundedRectangle(cornerRadius: 22))
        .overlay(RoundedRectangle(cornerRadius: 22).stroke(.white.opacity(0.25)))
        .foregroundStyle(.white)
        .accessibilityIdentifier("link-lost")
    }
}

/// Personal best toast shown after a race when a new PB lap is set.
/// The leaderboard stays closed until Game Center has accepted the time
/// this card announced. Until then the row is not a button.
private struct PersonalBestBanner: View {
    let time: Double
    let hundredths: Int
    let trackID: String

    private enum Offer: Equatable {
        case sending
        case ready
        case held
    }

    @State private var offer: Offer = .sending

    var body: some View {
        Group {
            if offer == .ready {
                Button {
                    GameCenter.shared.openLeaderboard(forTrack: trackID)
                } label: {
                    row
                }
                .buttonStyle(.plain)
            } else {
                row
            }
        }
        .foregroundStyle(.yellow)
        .accessibilityIdentifier("personal-best-banner")
        .task {
            let accepted = await GameCenter.shared.submitAnnouncedLap(trackID: trackID, hundredths: hundredths)
            offer = PendingLapOutbox.mayOfferBoard(announcedHundredths: hundredths, acceptedHundredths: accepted) ? .ready : .held
        }
    }

    private var subtitle: String {
        switch offer {
        case .sending:
            String(format: "%.2fs · SENDING TO LEADERBOARD", time)
        case .ready:
            String(format: "%.2fs · TAP TO VIEW LEADERBOARD", time)
        case .held:
            String(format: "%.2fs · SAVED ON THIS PHONE", time)
        }
    }

    private var row: some View {
        HStack(spacing: 10) {
            Image(systemName: "star.fill")
                .font(.system(size: 18))
                .foregroundStyle(.yellow)
            VStack(alignment: .leading, spacing: 2) {
                Text("NEW PERSONAL BEST")
                    .font(.system(size: 12, weight: .black, design: .rounded))
                    .tracking(1)
                Text(subtitle)
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.8))
            }
            Spacer(minLength: 8)
            if offer == .ready {
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(.white.opacity(0.6))
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(
            LinearGradient(
                colors: [Color.yellow.opacity(0.3), Color.orange.opacity(0.3)],
                startPoint: .leading,
                endPoint: .trailing
            ),
            in: RoundedRectangle(cornerRadius: 14)
        )
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.yellow.opacity(0.5), lineWidth: 1.5))
    }
}
