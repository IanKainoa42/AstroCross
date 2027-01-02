import WARBLECore
import SwiftUI

/// Between races at an online table: who is here, which ship is whose, and a
/// vote on the next track. The match stays up, so nobody re-invites anybody.
struct LobbyView: View {
    let online: OnlineMatchCoordinator
    /// The host's garage setup: the lobby edits the same store, so the next
    /// go and the garage agree.
    @Bindable var tuning: TrackTuningStore
    let leave: () -> Void
    /// Opens the Pilots sheet, to pull more pilots onto this table.
    let invite: () -> Void

    @State private var courseError = false
    @State private var showLog = false
    @State private var confirmLeave = false

    var body: some View {
        HStack(alignment: .top, spacing: 18) {
            ScrollView(showsIndicators: false) {
                pilotColumn
            }
            .frame(width: 250)

            VStack(spacing: 10) {
                if online.stage == .lobby {
                    setupBar
                }
                if let name = online.lobby.courseName {
                    VStack(spacing: 12) {
                        Label("HOST’S CUSTOM TRACK", systemImage: "flag.checkered")
                            .font(.text(12, .bold)).foregroundStyle(.cyan)
                        Text(name).font(.text(28, .bold))
                        if let course = online.selectedCourse, course.blueprint.name == name {
                            TrackOutlineView(track: TrackCatalog.matchTrack(course), tint: .cyan)
                                .frame(maxHeight: 180)
                        }
                        Text("Shared for this race only").foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    voteGrid
                }
                footer
            }
        }
        .alert("Can’t share this track", isPresented: $courseError) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Choose a closed circuit with a saved layout up to 64 KB. Your previous selection is unchanged.")
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 12)
        .foregroundStyle(.white)
        .accessibilityIdentifier("online-lobby")
        .background {
            GeometryReader { geo in
                Color.clear.task(id: "prewarm-\(Int(geo.size.width))x\(Int(geo.size.height))") {
                    TrackCatalog.prewarmOnlineTracks()
                    SoundBank.shared.warm()
                    // Off the main thread: the first race frames after GO were
                    // the first time the engine, bots and replay ran.
                    Task.detached(priority: .utility) { SimPrewarm.run() }
                    await TrackScenePrewarm.scenery(size: geo.size, scale: TrackScenePrewarm.displayScale)
                    // After the sky and stars, so the lobby's own frames come first.
                    TrackScenePrewarm.pipelines()
                }
            }
        }
        .overlay {
            if isFailed, let message = online.status.failureReason?.userMessage {
                LinkLostOverlay(
                        message: message,
                        leave: leave,
                        rematch: online.canRematch ? {
                            leave()
                            LobbyService.shared.rematch(using: online)
                        } : nil
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.black.opacity(0.35).ignoresSafeArea())
            }
        }
        .confirmationDialog("Leave Match?", isPresented: $confirmLeave, titleVisibility: .visible) {
            Button("Leave Match", role: .destructive, action: leave)
            Button("Stay", role: .cancel) {}
        } message: {
            Text(online.isAuthoritative
                 ? "You're the host: leaving ends the table for everyone."
                 : "Everyone else keeps racing. While they do, REJOIN in the garage pulls you back in.")
        }
    }

    private var voteGrid: some View {
        ScrollView(showsIndicators: false) {
            LazyVGrid(columns: TrackCard.grid, spacing: 10) {
                ForEach(TrackCatalog.onlineTracks, id: \.id) { track in
                    TrackCard(track: track, selected: myVote == track.id, voters: voters(for: track.id)) {
                        online.vote(for: track.id)
                    }
                    .disabled(online.stage != .lobby)
                }
            }
            .padding(2)
        }
    }

    private var setupBar: some View {
        let setup = online.lobby
        return HStack {
            if online.isAuthoritative {
                Menu {
                    Button("Vote on built-in tracks") { online.chooseCourse(nil) }
                    Section("My saved tracks") {
                        ForEach(CustomTrackStore.shared.customTracks, id: \.id) { track in
                            Button(track.name) {
                                guard let course = OnlineCourse(track) else {
                                    courseError = true
                                    return
                                }
                                online.chooseCourse(course)
                            }
                        }
                    }
                } label: {
                    Label(setup.courseName == nil ? "Choose custom track" : "Change track", systemImage: "map")
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("lobby-course")
            }
            Spacer()
            if let mode = setup.glideMode {
                Text("\(mode.rawValue.uppercased()) · Start \((setup.glideStart ?? 1).formatted(.percent)) · Buildup \((setup.glideBuildup ?? 1).formatted(.percent))")
            } else {
                Text("CLASSIC")
            }
        }
        .font(.text(12, .bold))
        .foregroundStyle(.cyan)
    }

    // MARK: Pilots

    private var pilotColumn: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(online.stage == .lobby ? "RACE \(online.lobby.race) · " + (online.lobby.courseName == nil ? "TRACK VOTE" : "CUSTOM") : "JOINING THE TABLE")
                .font(.display(20, weight: 700))
                .tracking(1.5)
                .foregroundStyle(.cyan)
            if let line = seriesLine {
                Text(line)
                    .font(.figure(11, weight: 700))
                    .foregroundStyle(online.series.isComplete ? .yellow : .white.opacity(0.8))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(statusLine)
                .font(.figure(11))
                .foregroundStyle(isFailed ? .orange : .white.opacity(0.7))
                .lineLimit(2)
            if let notice = online.inviteNotice {
                Text(notice.message)
                    .font(.figure(11))
                    .foregroundStyle(.orange)
                    .lineLimit(2)
            }
            if let update = AppUpdateChecker.shared.availableUpdate {
                Button {
                    AppUpdateChecker.shared.openUpdate()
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
                .accessibilityIdentifier("lobby-update-app")
            }

            Text("PILOTS")
                .font(.text(9, .heavy)).tracking(1)
                .foregroundStyle(.white.opacity(0.5))
                .padding(.top, 4)
            ForEach(online.pilots) { pilot in
                pilotRow(pilot)
            }
            if online.pilots.isEmpty {
                Text("Waiting for the seating plan…")
                    .font(.text(12))
                    .foregroundStyle(.white.opacity(0.5))
            }
            if online.isAuthoritative, online.stage == .lobby {
                raceSetup
            }
            Text("Your ship wears your colour on every phone, with your name under it on track.")
                .font(.text(11))
                .foregroundStyle(.white.opacity(0.5))
                .fixedSize(horizontal: false, vertical: true)

            Button(action: invite) {
                Label("INVITE PILOTS", systemImage: "person.badge.plus")
                    .frame(maxWidth: .infinity, minHeight: 30).contentShape(Rectangle())
            }
            .buttonStyle(.borderedProminent)
            .tint(.cyan)
            .font(.display(12))
            .padding(.top, 4)
            .accessibilityIdentifier("lobby-invite-pilots")

            HStack(spacing: 8) {
                Button { confirmLeave = true } label: {
                    Text("LEAVE MATCH").frame(maxWidth: .infinity, minHeight: 30).contentShape(Rectangle())
                }
                .buttonStyle(.bordered)
                .tint(.white)
                .accessibilityIdentifier("lobby-leave")
                Button { showLog.toggle() } label: {
                    Text(showLog ? "HIDE LOG" : "LOG").frame(minWidth: 56, minHeight: 30).contentShape(Rectangle())
                }
                .buttonStyle(.bordered)
                .tint(.white.opacity(0.6))
                .accessibilityIdentifier("lobby-log")
            }
            .font(.display(12))
            .padding(.top, 4)

            if showLog {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(online.eventLog.suffix(12).enumerated()), id: \.offset) { _, line in
                        Text(line)
                    }
                }
                .font(.figure(9, weight: 500))
                .foregroundStyle(.white.opacity(0.6))
                .textSelection(.enabled)
            }
        }
    }

    private func pilotRow(_ pilot: OnlineMatchCoordinator.Pilot) -> some View {
        let tint = ShipPalette.color(pilot.car)
        return HStack(spacing: 8) {
            HullBadge(hull: online.hull(forCar: pilot.car), tint: tint, glow: false)
                .frame(width: 30, height: 30)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    Text(pilot.name.uppercased())
                        .font(.display(13, weight: 700))
                        .foregroundStyle(tint)
                        .lineLimit(1)
                    if pilot.isLocal { badge("YOU", .cyan) }
                    if pilot.isHost { badge("HOST", .yellow) }
                    if !online.series.isSingleRace, online.series.isComplete, online.series.leader == pilot.car {
                        badge("CHAMPION", .yellow)
                    }
                }
                Text(voteLine(pilot))
                    .font(.figure(10))
                    .foregroundStyle(pilot.hasLeft ? .orange : .white.opacity(0.65))
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            if !online.series.isSingleRace, online.stage == .lobby {
                VStack(alignment: .trailing, spacing: 0) {
                    Text("\(online.series.points(of: pilot.car))")
                        .font(.display(15, weight: 700)).monospacedDigit()
                    Text("P\((online.series.standings.firstIndex(of: pilot.car) ?? 0) + 1)")
                        .font(.text(8, .heavy)).foregroundStyle(.white.opacity(0.5))
                }
            }
        }
        .padding(.vertical, 5)
        .padding(.horizontal, 8)
        .background(.white.opacity(pilot.isLocal ? 0.10 : 0.05), in: RoundedRectangle(cornerRadius: 10))
        .opacity(pilot.hasLeft ? 0.5 : 1)
        .accessibilityElement(children: .combine)
    }

    // MARK: Race setup

    /// Host only: the format of the next go. The field is always eight
    /// ships; race count holds still through a Grand Prix, since its points
    /// are kept per car.
    private var raceSetup: some View {
        let formatOpen = online.formatIsOpen
        return VStack(alignment: .leading, spacing: 6) {
            Text("RACE SETUP")
                .font(.text(9, .heavy)).tracking(1)
                .foregroundStyle(.white.opacity(0.5))
            Picker("Flight", selection: $tuning.glideMode) {
                Text("Classic").tag(GlideMode?.none)
                ForEach(GlideMode.allCases, id: \.self) { mode in
                    Text(mode.rawValue.capitalized).tag(Optional(mode))
                }
            }
            .pickerStyle(.menu)
            .accessibilityIdentifier("lobby-flight")
            if tuning.glideMode != nil {
                TuningSlider(title: "Starting thrust", value: $tuning.glideStart,
                             range: GlideMode.startRange, step: 0.05, readout: { $0.formatted(.percent) })
                TuningSlider(title: "Thrust buildup", value: $tuning.glideBuildup,
                             range: GlideMode.buildupRange, step: 0.05, readout: { $0.formatted(.percent) })
            }
            Text("SHIPS: \(OnlineSeating.onlineField)")
                .accessibilityIdentifier("lobby-ships")
            Stepper(
                tuning.laps == TrackTuningSnapshot.autoLaps ? "LAPS: AUTO" : "LAPS: \(tuning.laps)",
                value: $tuning.laps,
                in: TrackTuningSnapshot.autoLaps ... 10
            )
                .accessibilityIdentifier("lobby-laps")
            Stepper(
                tuning.races == 1 ? "SINGLE RACE" : "GRAND PRIX: \(tuning.races)",
                value: $tuning.races,
                in: 1 ... GrandPrix.maximumRounds
            )
            .disabled(!formatOpen)
            .accessibilityIdentifier("lobby-races")
            Toggle("CRASH OUT", isOn: $tuning.crashOutMode)
                .tint(.orange)
                .accessibilityIdentifier("lobby-crash-out")
            Toggle("EDGE BUMPERS", isOn: $tuning.edgeBumpers)
                .tint(.orange)
                .accessibilityIdentifier("lobby-edge-bumpers")
            Stepper(
                "SPEED: \(Int((tuning.onlineRaceSpeed * 100).rounded()))%",
                value: $tuning.onlineRaceSpeed,
                in: TrackTuningSnapshot.raceSpeedRange,
                step: 0.1
            )
                .accessibilityIdentifier("lobby-race-speed")
            Text(tuning.crashOutMode
                 ? "Slam a wall or a ship too hard and you blow up. Furthest along wins."
                 : formatOpen ? "Bots fill the empty seats." : "Races lock until the Grand Prix ends.")
                .font(.text(11))
                .foregroundStyle(tuning.crashOutMode ? .orange : .white.opacity(0.5))
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.figure(12, weight: 700))
        .padding(8)
        .background(.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))
        .padding(.top, 4)
    }

    private func badge(_ text: String, _ tint: Color) -> some View {
        Text(text)
            .font(.display(8, weight: 700))
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(tint.opacity(0.25), in: Capsule())
            .foregroundStyle(tint)
    }

    private func voteLine(_ pilot: OnlineMatchCoordinator.Pilot) -> String {
        if pilot.hasLeft { return "LEFT · A BOT FLIES THEIR SHIP" }
        guard online.stage == .lobby else { return "CAR \(pilot.car + 1)" }
        if online.lobby.courseName != nil { return "CAR \(pilot.car + 1)" }
        guard let vote = pilot.vote else { return "VOTING…" }
        return "VOTED \(TrackCatalog.track(id: vote).name.uppercased())"
    }

    // MARK: Vote

    private var footer: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text(online.stage == .lobby ? "STARTS IN \(online.lobby.secondsLeft)s" : "WAITING FOR THE HOST")
                    .font(.display(18, weight: 700))
                    .monospacedDigit()
                Text(leaderLine)
                    .font(.figure(11, weight: 700))
                    .foregroundStyle(.cyan)
                    .lineLimit(1)
                Text(online.lobby.courseName == nil ? "TAP A TRACK TO VOTE · MOST VOTES WINS · A TIE IS A COIN TOSS" : "THE HOST PICKED THIS CIRCUIT")
                    .font(.figure(9))
                    .foregroundStyle(.white.opacity(0.55))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            Spacer(minLength: 8)
            if online.isAuthoritative {
                Button { online.startRace() } label: {
                    Text("START NOW")
                        .font(.display(17, weight: 700))
                        .frame(minWidth: 150, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderedProminent)
                .tint(.cyan)
                .disabled(online.stage != .lobby)
                .accessibilityIdentifier("lobby-start")
            } else {
                Text("THE HOST CAN START EARLY")
                    .font(.figure(10, weight: 700))
                    .foregroundStyle(.white.opacity(0.55))
            }
        }
    }

    private var myVote: String? {
        online.pilots.first(where: \.isLocal)?.vote
    }

    private func voters(for trackID: String) -> [Color] {
        online.pilots.filter { !$0.hasLeft && $0.vote == trackID }.map { ShipPalette.color($0.car) }
    }

    private var leaderLine: String {
        guard online.stage == .lobby else { return " " }
        if let name = online.lobby.courseName { return name.uppercased() }
        // Tally and leaders only count the host's copy; show this pilot's
        // own pick straight away.
        var lobby = online.lobby
        if let local = online.pilots.first(where: \.isLocal), let vote = local.vote {
            lobby.votes[local.id] = vote
        }
        let leaders = lobby.leaders
        switch leaders.count {
        case 0: return "NO VOTES YET · RANDOM TRACK IF NOBODY PICKS"
        case 1: return "LEADING · \(TrackCatalog.track(id: leaders[0]).name.uppercased())"
        default: return "TIED · " + leaders.map { TrackCatalog.track(id: $0).name.uppercased() }.joined(separator: " / ")
        }
    }

    /// Where the series stands, for the top of the pilot column.
    private var seriesLine: String? {
        let series = online.series
        guard online.stage == .lobby, !series.isSingleRace else { return nil }
        if series.isComplete {
            return "GRAND PRIX OVER · NEXT RACE STARTS A NEW ONE"
        }
        return "GRAND PRIX · ROUND \(series.nextRound) OF \(series.rounds) · \(series.nextRoundScoringLine)"
    }

    private var isFailed: Bool {
        if case .failed = online.status { return true }
        return false
    }

    private var statusLine: String {
        var parts = [online.isAuthoritative ? "YOU HOST" : "GUEST"]
        if let ping = online.pingMilliseconds { parts.append("\(ping) MS") }
        if let label = online.status.label { parts.append(label) }
        return parts.joined(separator: " · ")
    }
}
