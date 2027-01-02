import WARBLECore
import SwiftUI

/// The pause screen (Ian's pick 3B off the menu look sheet, 2026-12-29):
/// Resume, Restart, Leave, and everything else one tap further in.
struct RacePauseOverlay: View {
    @Bindable var tuning: TrackTuningStore
    let resume: () -> Void
    let restart: () -> Void
    /// Hides this card and lets the pads be dragged over the paused race.
    let arrangePads: () -> Void
    /// Hides this card for the 3D camera's sliders. Nil without the 3D view.
    let camera: (() -> Void)?
    /// Set on a test drive.
    let builder: (() -> Void)?
    let leave: () -> Void

    private enum Panel { case tuning, sound }
    @State private var panel: Panel?

    var body: some View {
        ZStack {
            Color.black.opacity(0.72).ignoresSafeArea()
            if let panel {
                NavigationStack {
                    Group {
                        switch panel {
                        case .tuning: RaceTuningView(tuning: tuning, restart: restart)
                        case .sound: PlayerSettingsView()
                        }
                    }
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Back") { self.panel = nil }
                                .accessibilityIdentifier("pause-panel-back")
                        }
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Resume", action: resume)
                                .accessibilityIdentifier("resume-race-panel")
                        }
                    }
                }
                .frame(maxWidth: 620, maxHeight: 460)
                .background(.black.opacity(0.9), in: RoundedRectangle(cornerRadius: 22))
                .clipShape(RoundedRectangle(cornerRadius: 22))
                .overlay(RoundedRectangle(cornerRadius: 22).stroke(.white.opacity(0.25)))
                .padding(20)
            } else {
                VStack(spacing: 10) {
                    Text("PAUSED")
                        .font(.display(34)).tracking(2)
                    Text(TrackCatalog.track(id: tuning.trackID).name.uppercased())
                        .font(.figure(12)).tracking(1.5)
                        .foregroundStyle(.white.opacity(0.6))
                        .padding(.bottom, 4)
                    HStack(spacing: 12) {
                        big("RESUME", icon: "play.fill", fill: .cyan, ink: Color(red: 0.01, green: 0.07, blue: 0.11), action: resume)
                            .accessibilityIdentifier("resume-race")
                            .keyboardShortcut(.defaultAction)
                        big("RESTART", icon: "arrow.counterclockwise", fill: .white.opacity(0.1), ink: .white, edge: .white.opacity(0.25), action: restart)
                            .accessibilityIdentifier("restart-race-paused")
                        big("LEAVE", icon: "rectangle.portrait.and.arrow.right", fill: .red.opacity(0.14),
                            ink: Color(red: 1, green: 0.55, blue: 0.55), edge: .red.opacity(0.6), action: leave)
                            .accessibilityIdentifier("leave-race-paused")
                    }
                    HStack(spacing: 8) {
                        if let camera {
                            small("Camera", icon: "video.fill", action: camera)
                                .accessibilityIdentifier("camera-3d-paused")
                        }
                        small("Pads", icon: "hand.tap.fill", action: arrangePads)
                            .accessibilityIdentifier("arrange-pads-paused")
                        small("Tuning", icon: "slider.horizontal.3") { panel = .tuning }
                            .accessibilityIdentifier("tuning-paused")
                        small("Settings", icon: "gearshape.fill") { panel = .sound }
                            .accessibilityIdentifier("settings-paused")
                        if let builder {
                            small("Builder", icon: "road.lanes.curved.right", action: builder)
                                .accessibilityIdentifier("back-to-builder-paused")
                        }
                    }
                    .padding(.top, 10)
                }
                .foregroundStyle(.white)
                .padding(20)
            }
        }
        .accessibilityIdentifier("race-pause")
    }

    private func big(_ title: String, icon: String, fill: Color, ink: Color, edge: Color = .clear, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: icon).font(.system(size: 17, weight: .bold))
                Text(title).font(.display(19)).tracking(1.5)
            }
            .foregroundStyle(ink)
            .frame(maxWidth: 220, minHeight: 54)
            .background(fill, in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(edge))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func small(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: icon).font(.system(size: 18, weight: .semibold))
                    .frame(width: 44, height: 44)
                    .background(.white.opacity(0.08), in: Circle())
                    .overlay(Circle().stroke(.white.opacity(0.22)))
                Text(title).font(.text(10)).foregroundStyle(.white.opacity(0.6))
            }
            .frame(width: 72)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// After the flag: this round's results first, then -- in a Grand Prix --
/// the table re-sorted on the points just won, like Mario Kart. On a
/// series' last round the table flips over by itself and is the only way
/// on to a new series, so nobody misses who took the cup.
struct RaceResultsOverlay: View {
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
                    .font(.figure(10, weight: 700))
                    .foregroundStyle(.orange.opacity(0.85))
            } else if session.online != nil {
                Text(seriesOver ? "EVERY PILOT IS IN · FINAL TABLE · THEN THE LOBBY" : "EVERY PILOT IS IN · SAME TABLE · BACK TO THE VOTE")
                    .font(.figure(10, weight: 700))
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
        let state = session.board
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
                    .font(.display(28, weight: 700)).tracking(2)
                    .foregroundStyle(place == 1 ? Color.cyan : .orange)
                if inSeries {
                    VStack(spacing: 2) {
                        Text("GRAND PRIX · \(round)" + (solo ? "" : " · YOU ARE P\(seriesPlace) ON \(series.points(of: 0)) PTS"))
                        Text(series.scoringLine(forRound: series.roundsDone))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                    .font(.figure(11, weight: 700))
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
                .font(.figure(9, weight: 700))
                .foregroundStyle(.white.opacity(0.5))
                fitted(VStack(spacing: 4) {
                    ForEach(Array(state.standings.enumerated()), id: \.element) { position, car in
                        raceRow(place: position + 1, car: car, state: state, series: inSeries ? series : nil)
                    }
                })
            }
            .font(.figure(13))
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
                Text("+\(GrandPrix.points(forPlace: place, round: series.roundsDone, of: series.rounds))")
                    .frame(width: 42, alignment: .trailing)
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
                        .font(.display(30, weight: 700)).tracking(2)
                        .foregroundStyle(seriesPlace == 1 ? Color.yellow : .orange)
                    Text("FINAL STANDINGS · \(series.rounds) ROUNDS")
                        .font(.figure(11, weight: 700))
                        .foregroundStyle(.white.opacity(0.7))
                } else {
                    Text("GRAND PRIX STANDINGS")
                        .font(.display(24, weight: 700)).tracking(2)
                        .foregroundStyle(.cyan)
                    VStack(spacing: 2) {
                        Text("AFTER ROUND \(series.roundsDone) OF \(series.rounds) · NEXT GRID IN THIS ORDER")
                        if series.roundsDone < series.rounds {
                            Text(series.scoringLine(forRound: series.roundsDone + 1))
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                        }
                    }
                    .font(.figure(11, weight: 700))
                    .foregroundStyle(.white.opacity(0.7))
                }
            }
            VStack(spacing: 4) {
                HStack(spacing: 6) {
                    Spacer(minLength: 0)
                    ForEach(0 ..< series.rounds, id: \.self) { round in
                        VStack(spacing: 0) {
                            Text("R\(round + 1)")
                            if series.rounds > 1 {
                                Text(GrandPrix.pointsMultiplierLabel(round: round + 1, of: series.rounds))
                                    .font(.figure(7, weight: 700))
                                    .foregroundStyle(.white.opacity(0.45))
                            }
                        }
                        .frame(width: 26, alignment: .trailing)
                    }
                    Text("PTS").frame(width: 44, alignment: .trailing)
                }
                .font(.figure(9, weight: 700))
                .foregroundStyle(.white.opacity(0.5))
                fitted(VStack(spacing: 4) {
                    ForEach(Array(series.standings.enumerated()), id: \.element) { position, car in
                        standingsRow(place: position + 1, car: car, series: series)
                    }
                })
            }
            .font(.figure(13))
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
                Button { online.openLobby(recording: session.hostFinishingOrder, cars: session.hostCars) } label: {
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
        .font(.display(14))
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

/// Mario Kart's finish: the race runs on behind a narrow board, and each
/// pilot's time drops into it as they cross. The full results card, and the
/// vote after it, wait for the last pilot at the table.
struct LiveFinishBoard: View {
    let session: TrackSession

    var body: some View {
        let state = session.board
        let place = state.place(of: 0)
        let waiting = session.pilotsStillRacing
        VStack(alignment: .leading, spacing: 8) {
            Text(state.cars[0].wrecked ? "WRECKED · P\(place)" : place == 1 ? "CHEQUERED FLAG" : "FINISHED P\(place)")
                .font(.display(20, weight: 700)).tracking(1.5)
                .foregroundStyle(place == 1 ? Color.cyan : .orange)
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(state.standings.enumerated()), id: \.element) { position, index in
                    row(place: position + 1, car: index, state: state)
                }
            }
            .font(.figure(12))
            .animation(.spring(duration: 0.35), value: state.finishOrder)
            Text(waiting == 1 ? "WAITING ON 1 PILOT" : "WAITING ON \(waiting) PILOTS")
                .font(.figure(10, weight: 700))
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
struct SpectatorBar: View {
    let session: TrackSession
    let watched: Int
    let lookingFree: Bool
    let overview: Bool
    let step: (Int) -> Void
    let follow: () -> Void
    let overviewToggle: () -> Void

    var body: some View {
        let state = session.board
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
                                .font(.figure(9, weight: 700))
                                .foregroundStyle(.white.opacity(0.6))
                            Text(watched == 0 ? "NOBODY LEFT FLYING" : session.racerName(ofCar: watched))
                                .font(.display(15, weight: 700))
                                .lineLimit(1)
                        }
                        Spacer(minLength: 4)
                        if lookingFree {
                            Label("FOLLOW", systemImage: "scope")
                                .font(.display(11, weight: 700))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5)
                                .background(.cyan.opacity(0.3), in: Capsule())
                        } else if let car {
                            Text(car.finishSeconds != nil ? "FINISHED" : "P\(state.place(of: watched)) · LAP \(min(state.lapsToWin, car.lapsCompleted + 1))/\(state.lapsToWin)")
                                .font(.figure(11, weight: 700))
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
                .font(.figure(9, weight: 700))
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
struct LinkLostOverlay: View {
    let message: String
    let leave: () -> Void
    /// Leaves and invites the last opponents again. Nil hides REMATCH.
    var rematch: (() -> Void)? = nil

    var body: some View {
        VStack(spacing: 14) {
            Text("LINK LOST")
                .font(.display(28, weight: 700)).tracking(2)
                .foregroundStyle(.orange)
            Text(message.uppercased())
                .font(.figure(13))
                .multilineTextAlignment(.center)
            HStack(spacing: 12) {
                if let rematch {
                    Button(action: rematch) {
                        Text("REMATCH").frame(minWidth: 120, minHeight: 34).contentShape(Rectangle())
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.orange)
                    .accessibilityIdentifier("link-lost-rematch")
                }
                Button(action: leave) {
                    Text("LEAVE MATCH").frame(minWidth: 140, minHeight: 34).contentShape(Rectangle())
                }
                .buttonStyle(.borderedProminent)
                .tint(rematch == nil ? .orange : .gray)
                .accessibilityIdentifier("link-lost-leave")
            }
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
struct PersonalBestBanner: View {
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
                    .font(.display(12, weight: 700))
                    .tracking(1)
                Text(subtitle)
                    .font(.figure(10))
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

/// Online, over the race until the start has been called and this board's
/// track has painted: no ship, thruster or puff of smoke shows over a track
/// that is not there yet (`LoadGate`).
struct LoadingTrackCover: View {
    var body: some View {
        ZStack {
            Color(red: 0.015, green: 0.02, blue: 0.055)
            VStack(spacing: 12) {
                ProgressView()
                    .tint(.white)
                Text("LOADING TRACK · WAITING FOR PILOTS")
                    .font(.custom("AvenirNext-Heavy", size: 14))
                    .tracking(1.5)
                    .foregroundStyle(.white.opacity(0.85))
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityElement(children: .combine)
    }
}
