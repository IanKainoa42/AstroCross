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
    @Environment(\.scenePhase) private var scenePhase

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
                VStack(spacing: 0) {
                    TrackHUD(
                        session: session,
                        pause: { if !session.isPaused { session.togglePause() } },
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
                        loadout: .racer
                    )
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
                    ThinEdgeHullMeter(damage: session.state.player.damage)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                        .padding(.leading, max(geometry.safeAreaInsets.leading, 10))
                        .padding(.top, hudBottom + 10)
                        .allowsHitTesting(false)
                }

                if session.state.phase == .countdown {
                    CountdownView(value: max(1, Int(session.countdownSecondsRemaining.rounded(.up))))
                        .allowsHitTesting(false)
                } else if session.showingGo {
                    CountdownView(value: 0)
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
                if session.state.phase == .finished, warmup == nil, !session.everyPilotFinished {
                    LiveFinishBoard(session: session)
                        .padding(.top, hudBottom + 10)
                        .padding(.trailing, max(geometry.safeAreaInsets.trailing, 16))
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                        .allowsHitTesting(false)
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
                if session.isPaused, session.state.phase != .finished {
                    RacePauseOverlay(
                        tuning: tuning,
                        resume: applyAndResume,
                        restart: { session.apply(tuning.snapshot) },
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
                    while !Task.isCancelled, !session.everyPilotFinished {
                        try? await Task.sleep(for: .seconds(1))
                    }
                    try? await Task.sleep(for: .seconds(6))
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
            .onAppear { session.start() }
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
        }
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
    /// to stay out from under them. iPad pads float in the lower corners.
    private func playInsets(in geometry: GeometryProxy) -> UIEdgeInsets {
        let window = TouchControls.windowFrame(in: geometry)
        let arena = ArenaLayout.arenaFrame(in: geometry)
        let phone = UIDevice.current.userInterfaceIdiom != .pad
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

private struct RaceResultsOverlay: View {
    let session: TrackSession
    /// Nil online: the grid belongs to the whole table.
    let again: (() -> Void)?
    /// Set on a test drive.
    let builder: (() -> Void)?
    let exit: () -> Void

    var body: some View {
        let state = session.state
        let place = state.place(of: 0)
        let solo = session.fieldSize == 1
        let series = session.seriesAfterThisRace
        let seriesOver = !series.isSingleRace && series.isComplete
        let seriesPlace = (series.standings.firstIndex(of: 0) ?? 0) + 1
        VStack(spacing: 14) {
            if session.isNewPersonalBest, let pbTime = session.newPersonalBestSeconds {
                PersonalBestBanner(time: pbTime, trackID: session.tuning.trackID)
            }
            VStack(spacing: 2) {
                if seriesOver {
                    Text(solo ? "GRAND PRIX OVER" : seriesPlace == 1 ? "CHAMPION" : "GRAND PRIX P\(seriesPlace)")
                        .font(.system(size: 30, weight: .black, design: .rounded)).tracking(2)
                        .foregroundStyle(seriesPlace == 1 ? Color.yellow : .orange)
                    Text(solo ? "TIME TRIAL" : place == 1 ? "FINAL ROUND · WON" : "FINAL ROUND · P\(place)")
                        .font(.system(size: 11, weight: .heavy, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.7))
                } else {
                    Text(state.cars[0].wrecked ? "WRECKED · P\(place)" : solo ? "TIME TRIAL" : place == 1 ? "CHEQUERED FLAG" : "FINISHED P\(place)")
                        .font(.system(size: 30, weight: .black, design: .rounded)).tracking(2)
                        .foregroundStyle(place == 1 ? Color.cyan : .orange)
                    if !series.isSingleRace {
                        Text("GRAND PRIX · ROUND \(series.roundsDone) OF \(series.rounds)"
                             + (solo ? "" : " · YOU ARE P\(seriesPlace) ON \(series.points(of: 0)) PTS"))
                            .font(.system(size: 11, weight: .heavy, design: .monospaced))
                            .foregroundStyle(.white.opacity(0.7))
                    }
                }
            }
            VStack(spacing: 6) {
                if !series.isSingleRace {
                    HStack(spacing: 10) {
                        Spacer(minLength: 0)
                        Text("RACE").frame(width: 70, alignment: .trailing)
                        Text("BEST LAP").frame(width: 96, alignment: .trailing)
                        Text("+PTS").frame(width: 46, alignment: .trailing)
                        Text("TOTAL").frame(width: 52, alignment: .trailing)
                    }
                    .font(.system(size: 9, weight: .heavy, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.5))
                }
                let order = seriesOver ? series.standings : state.standings
                ForEach(Array(order.enumerated()), id: \.element) { position, car in
                    row(place: position + 1, car: car, state: state, series: series.isSingleRace ? nil : series)
                }
            }
            .font(.system(size: 13, weight: .semibold, design: .monospaced))
            if session.online != nil {
                Text("EVERY PILOT IS IN · SAME TABLE · BACK TO THE VOTE")
                    .font(.system(size: 10, weight: .heavy, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.65))
            }
            HStack(spacing: 12) {
                if let online = session.online, online.isAuthoritative {
                    Button { online.openLobby(recording: session.hostFinishingOrder) } label: {
                        Text("VOTE NEXT TRACK").frame(minWidth: 150, minHeight: 34).contentShape(Rectangle())
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.cyan)
                    .accessibilityIdentifier("results-next-vote")
                }
                if let again {
                    Button(action: again) {
                        Text(series.isSingleRace ? "RACE AGAIN" : seriesOver ? "NEW GRAND PRIX" : "NEXT RACE")
                            .frame(minWidth: 120, minHeight: 34).contentShape(Rectangle())
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.cyan)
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
        .padding(24)
        .frame(maxWidth: 520)
        .background(.black.opacity(0.85), in: RoundedRectangle(cornerRadius: 22))
        .overlay(RoundedRectangle(cornerRadius: 22).stroke(.white.opacity(0.25)))
        .foregroundStyle(.white)
        .accessibilityIdentifier("race-results")
    }

    private func row(place: Int, car index: Int, state: TrackState, series: GrandPrix?) -> some View {
        let car = state.cars[index]
        let result = car.finishSeconds.map(TrackHUD.raceClock)
            ?? (car.wrecked ? "WRECKED" : "LAP \(min(state.lapsToWin, car.lapsCompleted + 1))")
        let racePlace = state.place(of: index)
        return HStack(spacing: 10) {
            Text("P\(place)").frame(width: 34, alignment: .leading)
            Circle().fill(session.color(ofCar: index)).frame(width: 10, height: 10)
            Text(index == 0 ? "YOU" : session.pilotName(ofCar: index)?.uppercased() ?? (session.isOnline ? "BOT \(index)" : "RIVAL \(index)"))
                .lineLimit(1)
                .fontWeight(index == 0 ? .black : .semibold)
            Spacer(minLength: 8)
            Text(result).frame(width: 70, alignment: .trailing)
            Text(TrackHUD.clock(car.bestLapSeconds)).frame(width: 96, alignment: .trailing)
                .foregroundStyle(.white.opacity(0.7))
            if let series {
                Text("+\(GrandPrix.points(forPlace: racePlace))").frame(width: 46, alignment: .trailing)
                    .foregroundStyle(.white.opacity(0.7))
                Text("\(series.points(of: index))").frame(width: 52, alignment: .trailing)
                    .fontWeight(.black)
                    .foregroundStyle(series.isComplete && series.leader == index ? Color.yellow : .white)
            }
            if session.tuning.hullDamage {
                Text("\(Int((max(0, 1 - car.damage) * 100).rounded()))%").frame(width: 42, alignment: .trailing)
                    .foregroundStyle(.white.opacity(0.7))
            }
        }
        .accessibilityElement(children: .combine)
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
            Text(index == 0 ? "YOU" : session.pilotName(ofCar: index)?.uppercased() ?? "BOT \(index)")
                .lineLimit(1)
                .fontWeight(index == 0 ? .black : .semibold)
            Spacer(minLength: 6)
            Text(status)
                .foregroundStyle(finished ? .white : car.wrecked ? .orange : .white.opacity(0.5))
        }
        .transition(.move(edge: .trailing).combined(with: .opacity))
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
/// Tapping opens the track's leaderboard with friends scope if possible.
private struct PersonalBestBanner: View {
    let time: Double
    let trackID: String

    var body: some View {
        Button {
            GameCenter.shared.openLeaderboard(forTrack: trackID)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "star.fill")
                    .font(.system(size: 18))
                    .foregroundStyle(.yellow)
                VStack(alignment: .leading, spacing: 2) {
                    Text("NEW PERSONAL BEST")
                        .font(.system(size: 12, weight: .black, design: .rounded))
                        .tracking(1)
                    Text(String(format: "%.2fs · TAP TO VIEW LEADERBOARD", time))
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.8))
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(.white.opacity(0.6))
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
        .buttonStyle(.plain)
        .foregroundStyle(.yellow)
        .accessibilityIdentifier("personal-best-banner")
    }
}
