import StoreKit
import SwiftUI
import WARBLECore

/// The garage: pick a track, set the field, go.
struct RootView: View {
    @Bindable var tuning: TrackTuningStore
    @AppStorage("warble.view3D") private var view3D = true

    /// `-startRace` on launch goes straight to the grid, for screenshot runs.
    @State private var racing = ProcessInfo.processInfo.arguments.contains("-startRace")
    /// A Game Center race is on the grid.
    @State private var onlineRacing = false
    /// An invite or search is out: fly a solo race instead of staring at a
    /// status label, like ASTROSPIKE's warm-up bay.
    @State private var warmingUp = false
    private enum HomeModal: String, Identifiable {
        case settings
        case tuning
        case hangar
        var id: String { rawValue }
    }
    @State private var activeModal: HomeModal?
    @State private var showLog = false
    @State private var isShowingLinkLog = false
    @State private var showTrackBuilder = ProcessInfo.processInfo.arguments.contains("-trackBuilder")
    /// `-styleSampler` on launch opens the Style Sampler, for screenshot runs.
    @State private var showStyleSampler = ProcessInfo.processInfo.arguments.contains("-styleSampler")
    /// `-hullWorkbench` on launch opens the Hull Workbench.
    @State private var showHullWorkbench = ProcessInfo.processInfo.arguments.contains("-hullWorkbench")
    /// `-hullShapeLab` on launch opens the silhouette design tool.
    @State private var showHullShapeLab = ProcessInfo.processInfo.arguments.contains("-hullShapeLab")
    @State private var showsWorkbench = AppUpdateChecker.isTestFlightOrSandbox
    /// The solo race on screen came from the builder's Test Drive.
    @State private var testDriving = false
    /// The custom track whose delete is waiting on a confirm.
    @State private var trackToDelete: TrackGeometry?
    @AppStorage("largeControls") private var largeControls = false
    @AppStorage("leftHanded") private var leftHanded = false
    @AppStorage("haptics") private var haptics = true
    private let gameCenter = GameCenter.shared
    private let online = OnlineMatchCoordinator.shared
    private let directory = PilotDirectory.shared
    private let lobby = LobbyService.shared
    private let profile = PilotProfileStore.shared
    private let entitlements = HullEntitlements.shared
    private let hullStore = HullStore.shared
    private let updateChecker = AppUpdateChecker.shared
    @State private var isShowingLobby = false
    @AppStorage("playerShipColor") private var playerShipColor = 0
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        ZStack {
            Color(red: 0.015, green: 0.02, blue: 0.055).ignoresSafeArea()
            if onlineRacing {
                // The match outlives every race: grid, results, back to the
                // vote, grid again, until someone leaves.
                if online.stage == .racing {
                    TrackView(tuning: tuning, online: online) { onlineRacing = false }
                        .id("online-\(online.race)")
                } else {
                    LobbyView(online: online, tuning: tuning) {
                        online.leaveMatch()
                        onlineRacing = false
                    } invite: {
                        isShowingLobby = true
                    }
                }
            } else if warmingUp {
                TrackView(tuning: tuning, warmup: online) { warmingUp = false }
                    .id("warmup")
            } else if racing {
                TrackView(tuning: tuning, backToBuilder: testDriving ? {
                    racing = false
                    showTrackBuilder = true
                } : nil) { racing = false }
                    .id("solo-\(tuning.trackID)-\(tuning.laps)-\(tuning.races)-\(TrackCatalog.track(id: tuning.trackID).totalLength)")
            } else {
                home
            }
        }
        // Any way out of the race ends the test drive, so the next race from
        // the garage has no way "back" to a builder it never came from. Up
        // here, not on `home`: home isn't on screen while the race is.
        .onChange(of: racing) { _, racing in
            if !racing { testDriving = false }
        }
        .onChange(of: online.isMatchReady) { _, ready in
            // An accepted invite takes over whatever was on screen, a solo
            // race or the warm-up included.
            if ready {
                activeModal = nil
                racing = false
                warmingUp = false
                onlineRacing = true
            }
        }
        .onChange(of: online.stage) { _, stage in
            // The lights are going: the Pilots sheet must not sit over the race.
            if stage == .racing { isShowingLobby = false }
            if stage != .none, !onlineRacing {
                activeModal = nil
                racing = false
                warmingUp = false
                onlineRacing = true
            }
        }
        .onChange(of: online.status) { _, _ in warmUpIfWaiting() }
        // Not under Apple's picker: the race swap has to wait until it has
        // closed, or it never shows and the race under it takes no taps.
        .onChange(of: online.isPresentingMatchmaker) { _, _ in warmUpIfWaiting() }
        .onChange(of: view3D, initial: true) { _, on in tuning.use(view3D: on) }
        .onChange(of: tuning.snapshot, initial: true) { _, _ in
            online.preferredTuning = tuning.onlineSnapshot
        }
        .onChange(of: tuning.onlineRaceSpeed) { _, _ in
            online.preferredTuning = tuning.onlineSnapshot
        }
        .onChange(of: haptics, initial: true) { _, enabled in
            FeedbackCenter.shared.hapticsEnabled = enabled
        }
        .task {
            // Screenshot runs (`-startRace`) skip the sign-in sheet.
            if !ProcessInfo.processInfo.arguments.contains("-startRace") {
                gameCenter.authenticate()
            }
        }
        .task {
            // A Mac's TestFlight receipt is not named as a phone's is, so ask
            // the App Store which kind of install this is as well.
            guard !showsWorkbench, case let .verified(app)? = try? await AppTransaction.shared else { return }
            showsWorkbench = app.environment != .production
        }
        .task(id: gameCenter.isSignedIn) {
            guard gameCenter.isSignedIn else { return }
            lobby.localCar = playerShipColor
            lobby.start()
        }
        .onChange(of: playerShipColor) { _, colour in lobby.localCar = colour }
        .onChange(of: scenePhase) { _, phase in
            SpatialAudioCenter.shared.setAppActive(phase == .active)
            // A backgrounded app cannot publish a heartbeat, and a presence
            // that simply goes stale is how a pilot fades out of the lobby.
            if phase == .active {
                lobby.start()
                Task { await updateChecker.refresh() }
            } else {
                lobby.stop()
            }
        }
        .task { await updateChecker.refresh() }
        // A racing table watches the lobby for pilots asking to be let in,
        // and pulls them in while there is a seat.
        .task(id: onlineRacing) {
            guard onlineRacing else { return }
            await lobby.admitJoiners(using: online)
        }
        // The garage reads who is racing, for JOIN / REJOIN.
        .task(id: isHome) {
            guard isHome else { return }
            while !Task.isCancelled {
                await lobby.refresh()
                try? await Task.sleep(for: .seconds(LobbyService.pollSeconds * 2))
            }
        }
        .onChange(of: lobbyActivity, initial: true) { _, activity in
            lobby.setActivity(activity)
        }
        // Up here rather than in the hangar: an Ask to Buy approval or a
        // refund lands whether or not the hangar is open.
        .task { await hullStore.start() }
        .onChange(of: profile.selectedHull) { _, _ in online.announceHull() }
        .onChange(of: entitlements.unlockedProductIDs) { _, _ in online.announceHull() }
        .onChange(of: HullBuildStore.shared.equipped?.parts) { _, _ in online.announceHull() }
        .sheet(isPresented: $isShowingLobby) {
            PilotLobbyView(lobby: lobby, online: online)
                .preferredColorScheme(.dark)
        }
    }

    private func warmUpIfWaiting() {
        guard case .matching = online.status, !online.isPresentingMatchmaker,
              !onlineRacing, !racing else { return }
        activeModal = nil
        warmingUp = true
    }

    /// What this pilot is doing, as the lobby publishes it. Derived rather
    /// than set at each transition, so a screen that forgets to say it has
    /// closed cannot leave the pilot reading as ON THE GRID forever.
    private var lobbyActivity: PilotActivity {
        if onlineRacing { return .racing }
        if racing { return .solo }
        if warmingUp || online.status == .matching { return .matching }
        return .idle
    }

    /// Pilots here who are on a grid, when this phone is not.
    private var racingPilots: [PilotPresence] {
        guard !online.isAtRacingTable, let localID = lobby.localID else { return [] }
        let back = online.lastHost?.id
        return lobby.snapshot.onlinePilots(at: .now, friends: lobby.friends, excluding: localID)
            .filter { $0.activity == .racing }
            .sorted { ($0.id == back ? 0 : 1) < ($1.id == back ? 0 : 1) }
    }

    /// The garage is on screen, so who is racing has to stay fresh.
    /// The picked track named over the picker, like a circuit's title card.
    private var selectedTrackTitle: some View {
        let track = TrackCatalog.track(id: tuning.trackID)
        return HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(track.name.uppercased())
                .font(.display(22, weight: 700))
                .tracking(3)
            Text(track.blurb)
                .font(.text(12))
                .foregroundStyle(.white.opacity(0.65))
                .lineLimit(1)
            Spacer(minLength: 8)
            Text("\(tuning.snapshot.racedLaps) LAPS")
                .font(.figure(12, weight: 700))
                .foregroundStyle(.cyan)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
        .animation(.easeOut(duration: 0.2), value: tuning.trackID)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("selected-track-title")
    }

    private var isHome: Bool { !onlineRacing && !warmingUp && !racing && gameCenter.isSignedIn }

    private var lobbyLabel: String {
        let waiting = lobby.standingInviteInbox.count
        if waiting > 0 { return "PILOTS · \(waiting) INVITE\(waiting == 1 ? "" : "S")" }
        let here = lobby.snapshot.onlinePilots(
            at: .now, friends: lobby.friends, excluding: lobby.localID ?? ""
        ).count
        return here > 0 ? "PILOTS · \(here) HERE" : "PILOTS"
    }

    private var gameCenterStatusColor: Color {
        switch online.status {
        case .failed: return .orange
        case .matching: return .yellow
        case .connected: return .green
        case .idle: break
        }
        switch gameCenter.status {
        case .signedIn: return .green
        case .failed: return .orange
        case .authenticating: return .yellow
        case .signedOut: return .white.opacity(0.5)
        }
    }

    /// Friend-first multiplayer: invite, rematch, pilots who are here now,
    /// then Quick Match for anyone.
    private var onlineSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(online.status.label ?? gameCenter.status.label, systemImage: "gamecontroller.fill")
                .font(.figure(11))
                .foregroundStyle(gameCenterStatusColor)
                .lineLimit(2)
                .accessibilityIdentifier("game-center-status")
            if let notice = online.inviteNotice {
                Text(notice.message)
                    .font(.figure(11))
                    .foregroundStyle(.orange)
                    .lineLimit(2)
            }
            if let update = updateChecker.availableUpdate {
                Button {
                    updateChecker.openUpdate()
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Label(update.buttonTitle, systemImage: "arrow.down.circle.fill")
                            .font(.display(12, weight: 700))
                        Text(update.subtitle)
                            .font(.figure(9))
                            .opacity(0.85)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.borderedProminent)
                .tint(.orange)
                .accessibilityIdentifier("update-app")
            }
            if !online.inviteRoster.isEmpty {
                InviteRosterView(online: online)
                if online.inviteRoster.isAnyoneComing {
                    Button {
                        online.cancelMatchmaking()
                    } label: {
                        Label("WITHDRAW ALL INVITES", systemImage: "xmark.circle")
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.bordered)
                    .tint(.orange)
                    .accessibilityIdentifier("withdraw-invites")
                }
            }
            // A race somebody here is flying right now — the one this pilot
            // just left first. JOIN asks them to pull this phone in.
            ForEach(racingPilots) { pilot in
                let rejoin = online.lastHost?.id == pilot.id
                let asked = lobby.hasStandingInvite(to: pilot.id)
                Button {
                    lobby.askToJoin(pilotID: pilot.id, name: pilot.name, using: online)
                } label: {
                    Label(
                        asked ? "ASKED \(pilot.name.uppercased()) · ASK AGAIN"
                            : "\(rejoin ? "REJOIN" : "JOIN") · \(pilot.name.uppercased())'S RACE",
                        systemImage: rejoin ? "arrow.uturn.backward.circle.fill" : "arrow.right.circle.fill"
                    )
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .lineLimit(1)
                }
                .buttonStyle(.borderedProminent)
                .tint(.green)
                .accessibilityIdentifier("join-race-\(pilot.id)")
            }
            // Friend-first: rematch is the primary action.
            if online.canRematch {
                Button {
                    lobby.rematch(using: online)
                } label: {
                    Label("REMATCH · \(online.lastMatchOpponentNames)", systemImage: "arrow.counterclockwise")
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                        .lineLimit(1)
                }
                .buttonStyle(.borderedProminent)
                .tint(.orange)
                .accessibilityIdentifier("rematch")
            }
            // Who is actually here, and every ask either end is holding.
            // Game Center's own sheets can only offer friends; this is the
            // only screen that knows who has the app open right now, and the
            // only one that can ask somebody who does not.
            Button {
                isShowingLobby = true
            } label: {
                Label(lobbyLabel, systemImage: "person.3.sequence.fill")
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.bordered)
            .tint(lobby.standingInviteInbox.isEmpty ? .cyan : .orange)
            .accessibilityIdentifier("open-lobby")
            Button {
                online.startQuickMatch()
            } label: {
                Label("QUICK MATCH", systemImage: "bolt.horizontal.circle.fill")
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.bordered)
            .tint(.white)
            .accessibilityIdentifier("quick-match")
            if gameCenter.isSignedIn {
                if online.invitees.isEmpty {
                    Text(online.isLoadingInvitees ? "Loading…" : "Nobody yet · use Invite Friends")
                        .font(.text(12))
                        .foregroundStyle(.white.opacity(0.5))
                        .padding(.top, 2)
                }
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 6) {
                        ForEach(PilotGroup.allCases, id: \.self) { group in
                            let pilots = invitable.filter { $0.group == group }
                            if !pilots.isEmpty {
                                Text(group.heading)
                                    .font(.text(9, .heavy)).tracking(1)
                                    .foregroundStyle(.white.opacity(0.5))
                                    .padding(.top, 4)
                                ForEach(pilots) { pilot in
                                    PilotRow(
                                        pilot: pilot,
                                        invite: {
                                            lobby.inviteAnytime(pilotID: pilot.id, name: pilot.name, using: online)
                                        },
                                        hide: { directory.hide(pilot.id) }
                                    )
                                }
                            }
                        }
                    }
                }
                .frame(maxHeight: 150)
            }
            // Outside the signed-in gate on purpose: a sign-in that is
            // failing is exactly when the log is worth reading, and the
            // status line above truncates at two lines.
            Button {
                showLog.toggle()
            } label: {
                Label(showLog ? "HIDE CONNECTION LOG" : "CONNECTION LOG", systemImage: "list.bullet.rectangle")
                    .font(.text(10, .heavy))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.white.opacity(0.6))
            .padding(.top, 2)
            .accessibilityIdentifier("home-log")
            if showLog {
                if case let .failed(message) = gameCenter.status {
                    Text(message)
                        .font(.figure(10))
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
                ConnectionLogView(lines: online.eventLog, limit: 14)
                    .frame(maxHeight: 120)
                // Fourteen lines is a peek. A defect found on a real phone
                // is reported hours later, so the whole transcript has to be
                // readable and sendable, not just the tail.
                Button {
                    isShowingLinkLog = true
                } label: {
                    Label("FULL LINK LOG · \(online.eventLog.count)", systemImage: "square.and.arrow.up")
                        .font(.text(10, .heavy))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.white.opacity(0.6))
                .accessibilityIdentifier("home-link-log")
            }
        }
        .padding(.bottom, 6)
        .task(id: gameCenter.isSignedIn) { online.loadInvitees() }
        .sheet(isPresented: $isShowingLinkLog) {
            LinkLogView(transcript: online.linkTranscript(), events: online.eventLog)
        }
    }

    /// Friends not already on the invite roster: those have their own rows,
    /// with withdraw and ask-again on them.
    /// Everyone still worth offering: nobody already on the roster, nobody
    /// Ian has hidden, and pilots who have actually raced here at the top.
    private var invitable: [PilotCandidate] {
        directory.listing(for: online.pilotCandidates)
            .filter { online.inviteRoster.ticket(id: $0.id) == nil }
    }

    private var home: some View {
        HStack(alignment: .top, spacing: 22) {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 10) {
                    VStack(alignment: .leading, spacing: -26) {
                        Text("ASTRO")
                        Text("CROSS")
                    }
                    .font(.display(46))
                    .tracking(5)
                    .padding(.vertical, -8)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("AstroCross")
                    .foregroundStyle(LinearGradient(
                        colors: [.cyan, Color(red: 1, green: 0.78, blue: 0.25)],
                        startPoint: .leading,
                        endPoint: .trailing
                    ))
                    Text("No gravity. No grip. Rails that bend.")
                        .font(.text(15, .semibold))
                        .foregroundStyle(.white.opacity(0.65))
                        .padding(.bottom, 6)
                    onlineSection
                    Stepper(
                        tuning.races == 1 ? "Single race" : "Grand Prix: \(tuning.races) races",
                        value: $tuning.races,
                        in: 1 ... GrandPrix.maximumRounds
                    )
                    .accessibilityIdentifier("home-races")
                    Stepper(tuning.laps == TrackTuningSnapshot.autoLaps ? "Laps: Auto (\(tuning.snapshot.racedLaps))" : "Laps: \(tuning.laps)", value: $tuning.laps, in: TrackTuningSnapshot.autoLaps ... 10)
                        .accessibilityIdentifier("home-laps")
                    Stepper(
                        tuning.rivalCount == 0 ? "Time trial" : "Rivals: \(tuning.rivalCount)",
                        value: $tuning.rivalCount,
                        in: 0 ... TrackEngine.maximumRivals
                    )
                    .accessibilityIdentifier("home-rivals")
                    Toggle("Edge bumpers", isOn: $tuning.edgeBumpers)
                        .accessibilityIdentifier("home-edge-bumpers")
                    Toggle("Haptics", isOn: $haptics)
                    Toggle("Large controls", isOn: $largeControls)
                    Toggle("Left-handed", isOn: $leftHanded)
                    Button {
                        activeModal = .hangar
                    } label: {
                        HStack(spacing: 10) {
                            HullBadge(hull: profile.flownHull(allowedBy: entitlements), tint: ShipPalette.color(0), glow: false)
                                .frame(width: 26, height: 26)
                            Text("Hangar · \(profile.flownHull(allowedBy: entitlements).spec.name)")
                            Spacer(minLength: 0)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.bordered)
                    .tint(.cyan)
                    .accessibilityIdentifier("open-hangar")
                    Button {
                        activeModal = .settings
                    } label: {
                        Label("Player & Sound Settings", systemImage: "gearshape.fill")
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.bordered)
                    .tint(.cyan)
                    .accessibilityIdentifier("open-settings")
                    Button {
                        activeModal = .tuning
                    } label: {
                        Label("Race Tuning", systemImage: "slider.horizontal.3")
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.bordered)
                    .tint(.white)
                    .accessibilityIdentifier("open-tuning")
                    Button {
                        showTrackBuilder = true
                    } label: {
                        Label("Track Builder", systemImage: "road.lanes.curved.right")
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.bordered)
                    .tint(.purple)
                    .accessibilityIdentifier("open-track-builder")
                    Button {
                        showStyleSampler = true
                    } label: {
                        Label("Style Sampler", systemImage: "paintpalette")
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.bordered)
                    .tint(.pink)
                    .accessibilityIdentifier("open-style-sampler")
                    // Ian's design tool: never in the App Store build.
                    if showsWorkbench {
                        Button {
                            showHullShapeLab = true
                        } label: {
                            Label("Hull Shape Lab", systemImage: "scribble.variable")
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.bordered)
                        .tint(.cyan)
                        .accessibilityIdentifier("open-hull-shape-lab")
                        Button {
                            showHullWorkbench = true
                        } label: {
                            Label("Hull Workbench", systemImage: "wrench.and.screwdriver.fill")
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.bordered)
                        .tint(.orange)
                        .accessibilityIdentifier("open-hull-workbench")
                    }
                    Button {
                        gameCenter.openLeaderboards()
                    } label: {
                        Label(gameCenter.isSignedIn ? "Leaderboards" : "Sign in to Game Center", systemImage: "trophy.fill")
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.bordered)
                    .tint(.white)
                    .accessibilityIdentifier("open-leaderboards")
                }
                .font(.display(14))
            }
            .frame(width: 240)

            VStack(spacing: 14) {
                selectedTrackTitle
                ScrollViewReader { scroller in
                    ScrollView(showsIndicators: false) {
                        LazyVGrid(columns: TrackCard.grid, spacing: 10) {
                            ForEach(TrackCatalog.all, id: \.id) { track in
                                TrackCard(
                                    track: track,
                                    selected: track.id == tuning.trackID,
                                    delete: TrackCatalog.isBuiltIn(id: track.id) ? nil : { trackToDelete = track }
                                ) {
                                    tuning.trackID = track.id
                                }
                                .id(track.id)
                            }
                        }
                        .padding(2)
                    }
                    .onAppear { scroller.scrollTo(tuning.trackID, anchor: .center) }
                }
                VStack(spacing: 4) {
                    Button {
                        racing = true
                    } label: {
                        Text(tuning.races == 1
                            ? "RACE \(TrackCatalog.track(id: tuning.trackID).name.uppercased())"
                            : "GRAND PRIX · \(tuning.races) ROUNDS FROM \(TrackCatalog.track(id: tuning.trackID).name.uppercased())")
                            .font(.display(20, weight: 700))
                            .tracking(2)
                            .frame(maxWidth: .infinity, minHeight: 50)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.cyan)
                    .accessibilityIdentifier("start-race")
                    .keyboardShortcut(.defaultAction)
                    if tuning.races > 1 {
                        Text(GrandPrix.seriesEscalationBlurb(rounds: tuning.races))
                            .font(.figure(10, weight: 700))
                            .foregroundStyle(.white.opacity(0.6))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                }
            }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 16)
        .foregroundStyle(.white)
        .accessibilityIdentifier("home-screen")
        .sheet(item: $activeModal) { modal in
            NavigationStack {
                switch modal {
                case .settings:
                    PlayerSettingsView()
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) {
                                Button("Done") { activeModal = nil }
                            }
                        }
                case .hangar:
                    HangarView(profile: profile, entitlements: entitlements, store: hullStore)
                        .navigationTitle("Hangar")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) {
                                Button("Done") { activeModal = nil }
                            }
                        }
                case .tuning:
                    RaceTuningView(tuning: tuning)
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) {
                                Button("Done") { activeModal = nil }
                            }
                        }
                }
            }
        }
        .alert(
            "Delete \"\(trackToDelete?.name ?? "")\"?",
            isPresented: Binding(get: { trackToDelete != nil }, set: { if !$0 { trackToDelete = nil } }),
            presenting: trackToDelete
        ) { track in
            Button("Delete", role: .destructive) { deleteCustomTrack(track) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("This custom track is removed from this device. It can't be undone.")
        }
        .fullScreenCover(isPresented: $showTrackBuilder) {
            TrackBuilderView(tuning: tuning) {
                testDriving = true
                racing = true
            }
        }
        .fullScreenCover(isPresented: $showStyleSampler) {
            StyleSamplerView(tuning: tuning) { showStyleSampler = false }
        }
        .fullScreenCover(isPresented: $showHullWorkbench) {
            HullWorkbenchView { showHullWorkbench = false }
        }
        .fullScreenCover(isPresented: $showHullShapeLab) {
            HullShapeLabView { showHullShapeLab = false }
        }
    }
}

extension RootView {
    /// Removes a custom track; a garage left pointing at it falls back to the default.
    fileprivate func deleteCustomTrack(_ track: TrackGeometry) {
        guard !TrackCatalog.isBuiltIn(id: track.id) else { return }
        CustomTrackStore.shared.delete(id: track.id)
        if tuning.trackID == track.id { tuning.trackID = TrackCatalog.defaultID }
        trackToDelete = nil
    }
}

struct TrackCard: View {
    /// The track pickers' columns: as many as fit, three across a phone.
    static let grid = [GridItem(.adaptive(minimum: 160), spacing: 10)]

    let track: TrackGeometry
    let selected: Bool
    /// In an online lobby: one dot per pilot voting for it, in their ship's colour.
    var voters: [Color] = []
    /// Set for a custom track: shows a delete button on the card.
    var delete: (() -> Void)? = nil
    let select: () -> Void

    var body: some View {
        Button(action: select) {
            VStack(alignment: .leading, spacing: 6) {
                TrackOutlineView(track: track, tint: selected ? .cyan : .white.opacity(0.7))
                    .frame(height: 70)
                Text(track.name)
                    .font(.display(15, weight: 700))
                    .lineLimit(1)
                Text(track.blurb)
                    .font(.text(11))
                    .foregroundStyle(.white.opacity(0.6))
                    .lineLimit(2, reservesSpace: true)
                HStack(spacing: 10) {
                    stat(String(format: "%.1f", track.totalLength), "LAP")
                    stat(share { $0 < 0.096 }, "SINGLE FILE")
                    stat(share { $0 >= 0.24 }, "FIVE WIDE")
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            // The track's own sky behind its card, so the picker shows
            // which tracks race in which corner of space.
            .background(
                LinearGradient(
                    colors: [Color(uiColor: SceneryArt.accent(track.scenery.theme)).opacity(selected ? 0.4 : 0.25), .white.opacity(selected ? 0.10 : 0.04)],
                    startPoint: .topTrailing, endPoint: .bottomLeading
                ),
                in: RoundedRectangle(cornerRadius: 16)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 16)
                    .stroke(selected ? Color.cyan : .white.opacity(0.15), lineWidth: selected ? 2 : 1)
            )
            .overlay(alignment: .topTrailing) {
                if !voters.isEmpty {
                    HStack(spacing: 3) {
                        ForEach(voters.indices, id: \.self) { index in
                            Circle().fill(voters[index]).frame(width: 13, height: 13)
                                .overlay(Circle().stroke(.black.opacity(0.6), lineWidth: 1))
                        }
                    }
                    .padding(10)
                    .accessibilityLabel("\(voters.count) votes")
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .overlay(alignment: .bottomTrailing) {
            if let delete {
                Button(action: delete) {
                    Image(systemName: "trash")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.red.opacity(0.9))
                        .frame(width: 36, height: 36)
                        .background(Circle().fill(Color.black.opacity(0.45)))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(4)
                .accessibilityLabel("Delete \(track.name)")
                .accessibilityIdentifier("delete-track-\(track.id)")
            }
        }
        .accessibilityIdentifier("track-\(track.id)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    /// Share of the lap whose narrower side passes the test, as a percentage.
    private func share(_ test: (Double) -> Bool) -> String {
        let count = track.samples.count
        let hits = (0 ..< count).filter { test(track.minimumHalfWidth(at: $0)) }.count
        return "\(Int((Double(hits) / Double(max(count, 1)) * 100).rounded()))%"
    }

    private func stat(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(value).font(.display(13, weight: 700)).monospacedDigit()
            Text(label).font(.text(8, .heavy)).tracking(0.8).foregroundStyle(.white.opacity(0.5))
        }
    }
}


/// One invitable pilot. The row invites; the cross takes them off the list
/// for good, because Game Center's recent players is everyone from every game
/// on the account and half of them are strangers.
private struct PilotRow: View {
    let pilot: PilotCandidate
    let invite: () -> Void
    let hide: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Button(action: invite) {
                HStack(spacing: 8) {
                    Image(systemName: pilot.group == .raced ? "flag.checkered" : "person.crop.circle.fill")
                        .foregroundStyle(.cyan)
                    Text(pilot.name).lineLimit(1)
                    Spacer(minLength: 4)
                    Text("INVITE")
                        .font(.display(10, weight: 700))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(.cyan.opacity(0.25), in: Capsule())
                }
                .padding(.vertical, 6)
                .padding(.horizontal, 8)
                .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Invite \(pilot.name)")

            Button(action: hide) {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .heavy))
                    .foregroundStyle(.white.opacity(0.45))
                    .frame(width: 32, height: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Remove \(pilot.name) from the list")
        }
    }
}
