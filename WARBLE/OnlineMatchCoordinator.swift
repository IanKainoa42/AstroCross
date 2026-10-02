@preconcurrency import GameKit
import Observation
import UIKit
import WARBLECore
import os

/// Game Center online racing: Quick Match, invites, and the link itself.
/// Ported from ASTROSPIKE's coordinator, minus the seat hold, resyncs and
/// late arrivals: a pilot who drops is handed to a bot and the race goes on.
/// Sign-in belongs to `GameCenter`, which owns the one `authenticateHandler`
/// and calls `signedIn()` / `signInEnded()` here.
@MainActor
@Observable
final class OnlineMatchCoordinator: NSObject,
    GKMatchDelegate,
    @MainActor GKMatchmakerViewControllerDelegate,
    GKLocalPlayerListener {
    static let shared = OnlineMatchCoordinator()

    enum Status: Equatable {
        case idle
        case matching
        case connected
        case failed(reason: ConnectionFailureReason)

        var label: String? {
            switch self {
            case .idle: nil
            case .matching: "FINDING PILOT…"
            case .connected: "LINK STABLE"
            case let .failed(reason): reason.statusLabel
            }
        }

        var failureReason: ConnectionFailureReason? {
            if case let .failed(reason) = self { return reason }
            return nil
        }
    }

    private enum MatchmakingIntent: Equatable {
        case quickMatch
        case friendInvite
        case invite([GKPlayer])
    }

    private(set) var status: Status = .idle {
        didSet {
            // A notice describes something still in flight. Once the link
            // has failed or gone quiet the old line is a lie sitting next to
            // the new one — "JOINING STUBBORNBEAR" under "STUBBORNBEAR LEFT
            // · RACE OVER" is what Ian actually saw on the home screen.
            switch status {
            case .failed, .idle: inviteNotice = nil
            case .matching, .connected: break
            }
        }
    }
    /// Apple's invite picker is up. The warm-up waits for it to close:
    /// swapping the garage for a race while the picker was still presenting
    /// left no picker and an invisible layer over the race eating every tap,
    /// pause included (build 31, iOS 27).
    private(set) var isPresentingMatchmaker = false
    /// Every pilot in the plan has said `.ready`: time to go to the grid.
    private(set) var isMatchReady = false
    private(set) var isAuthoritative = false
    /// The car this board flies on the host's grid.
    private(set) var localCar = 0
    /// Game Center player ID to car, from the host.
    private(set) var seating: [String: Int] = [:]
    /// The local race setup: what every board flies when this end hosts.
    var preferredTuning = TrackTuningSnapshot.defaults {
        didSet { reformatUnstartedSeries(from: oldValue) }
    }
    /// The race every board flies, from the host's seating message.
    private(set) var hostTuning = TrackTuningSnapshot.defaults
    /// Recent opponents first, then Game Center friends.
    private(set) var invitees: [GKPlayer] = []
    /// Which of `invitees` Game Center calls a friend. The two lists are
    /// merged for display, and without this the difference is lost — a friend
    /// and a stranger from some other game look identical.
    private(set) var friendIDs: Set<String> = []
    private(set) var isLoadingInvitees = false
    /// The latest word from an invited pilot or about a dropped one.
    private(set) var inviteNotice: InviteNotice?
    /// Every pilot asked to this table and what each of them said. Per-pilot,
    /// so one friend declining no longer erases the fact that another is
    /// still thinking about it.
    private(set) var inviteRoster = InviteRoster()
    /// Seconds left before the table stops holding a seat. Nil when no invite
    /// is outstanding.
    private(set) var doorSecondsRemaining: Int?
    private(set) var pingMilliseconds: Int?
    /// Cars whose pilot has gone, flown by a bot for the rest of the race.
    private(set) var droppedCars: Set<Int> = []
    /// Every pilot's hull, by host car, as they said it. A pilot who has not
    /// said yet, and every bot, takes the grid order (`Hull.grid`).
    private(set) var hulls: [Int: Hull] = [:]
    /// Rolling on-device log of Game Center events, oldest first.
    private(set) var eventLog: [String] = []
    /// Opponents from the last completed or failed match, for rematch.
    /// Cleared when a new match starts; kept across app restarts via UserDefaults.
    private(set) var lastMatchOpponents: [GKPlayer] = []
    private static let lastMatchOpponentIDsKey = "AstroCross.LastMatchOpponentIDs"

    enum Stage: Equatable {
        /// No table yet, or still shaking hands.
        case none
        /// Voting on the next track.
        case lobby
        /// On the grid.
        case racing
    }

    /// Where the whole table is. The host moves it; guests follow.
    private(set) var stage: Stage = .none
    /// The vote for the next race, as the host last said it.
    private(set) var lobby = OnlineLobby(race: 1)
    /// The race on the grid, counting from one; zero before the first.
    private(set) var race = 0
    /// The points table this table is racing for, in host car indices. The
    /// host keeps it; guests hear it with every lobby and every go.
    private(set) var series = GrandPrix(rounds: 1, cars: 1)
    /// This board's own pick, shown at once while the host hears about it.
    private(set) var localVote: String?

    struct Pilot: Identifiable, Equatable {
        let id: String
        /// On the host's grid: also the ship's colour on every board. The
        /// hull is the pilot's own, see `hull(forCar:)`.
        let car: Int
        let name: String
        let isLocal: Bool
        let isHost: Bool
        let hasLeft: Bool
        let vote: String?
    }

    /// Everyone seated, in car order.
    var pilots: [Pilot] {
        let localID = GKLocalPlayer.local.gamePlayerID
        var names: [String: String] = [localID: GKLocalPlayer.local.displayName]
        for player in match?.players ?? [] { names[player.gamePlayerID] = player.displayName }
        return seating.sorted { $0.value < $1.value }.map { id, car in
            Pilot(
                id: id,
                car: car,
                name: names[id] ?? "PILOT",
                isLocal: id == localID,
                isHost: id == hostID,
                hasLeft: droppedCars.contains(car),
                vote: id == localID ? localVote ?? lobby.votes[id] : lobby.votes[id]
            )
        }
    }

    /// Snapshots, events and rails for a guest's race.
    var onSnapshot: ((RaceSnapshot) -> Void)?
    /// Events and rails that beat the race onto the screen are delivered the
    /// moment the race hooks in, instead of being thrown away (ASTROSPIKE's
    /// `pendingResync`). Snapshots need no buffer: the next one is 1/30 s out.
    var onEvents: (([TrackEvent]) -> Void)? {
        didSet {
            if let onEvents, !pendingEvents.isEmpty {
                let events = pendingEvents
                pendingEvents = []
                onEvents(events)
            }
        }
    }
    var onRails: ((RailSnapshot) -> Void)? {
        didSet {
            if let onRails, let pendingRails {
                self.pendingRails = nil
                onRails(pendingRails)
            }
        }
    }
    /// Ruts come as deltas, so every one that beat the race is kept, in order.
    var onRuts: ((RutSnapshot) -> Void)? {
        didSet {
            if let onRuts, !pendingRuts.isEmpty {
                let ruts = pendingRuts
                pendingRuts = []
                ruts.forEach(onRuts)
            }
        }
    }
    private var pendingEvents: [TrackEvent] = []
    private var pendingRails: RailSnapshot?
    private var pendingRuts: [RutSnapshot] = []

    /// Names by car on the host's grid, for pilots still at the table.
    var pilotNames: [Int: String] {
        var names: [String: String] = [GKLocalPlayer.local.gamePlayerID: GKLocalPlayer.local.displayName]
        for player in match?.players ?? [] { names[player.gamePlayerID] = player.displayName }
        var byCar: [Int: String] = [:]
        for (id, car) in seating where !droppedCars.contains(car) {
            byCar[car] = names[id] ?? "PILOT"
        }
        return byCar
    }

    /// Fresh inputs from every remote pilot, by car. A pilot whose packets
    /// stopped half a second ago is not in here, so their car flies itself.
    var remoteInputs: [Int: PlayerInput] {
        let now = Self.now
        return inputBuffers.compactMapValues { $0.current(at: now, expiringAfter: Self.inputExpirySeconds) }
    }

    private static let logger = Logger(subsystem: "com.ianrichardson.ASTRORACER", category: "Online")
    private static let clock: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()
    private static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }
    private static let inputExpirySeconds: TimeInterval = 0.5
    /// Deep enough to read back a whole matchmaking attempt.
    /// Deep enough that a whole session — sign-in, invite, connect, drop,
    /// reconnect — is still in the transcript when the pilot finally sends
    /// it. The HUD only ever shows the tail.
    private static let logLines = 250
    private static let peerSilenceSeconds: TimeInterval = 5
    private static let handshakeTimeoutSeconds = OnlineTimeouts.handshakeSeconds
    private static let connectTimeoutSeconds = OnlineTimeouts.connectSeconds

    private var match: GKMatch?
    private var sequence: UInt64 = 0
    private let codec = WireCodec()
    private var inputBuffers: [Int: RemoteInputBuffer] = [:]
    private var liveness = PeerLivenessMonitor(silenceSeconds: OnlineMatchCoordinator.peerSilenceSeconds)
    /// Peers GameKit still lists but who have gone quiet, so the log says so
    /// once instead of every second.
    private var stalledPeers: Set<String> = []
    private var snapshotGate = AuthoritativeSnapshotGate()
    private var eventGate = MonotonicSequenceGate()
    private var lifecycle = OnlineMatchLifecycle()
    private var readyPeers: Set<String> = []
    private var role: OnlineMatchRole = .automatch
    private var hostID: String?
    /// Bumped on every search, invite, join and cancel, so a completion from
    /// an earlier request cannot touch the current one.
    private var matchmakingGeneration = 0
    private var doorTask: Task<Void, Never>?
    /// Uptime the current table started waiting for someone to connect.
    private var waitingSince: TimeInterval?
    private var mismatchedPeers: Set<String> = []
    /// Who sent the invite this phone joined on: the host-to-be, before any
    /// seating has said so.
    private var inviterID: String?
    /// Pilots whose packets could not be read, each said once.
    private var unreadablePeers: Set<String> = []
    private var sendFailureNoted = false
    private var heartbeatTask: Task<Void, Never>?
    private var handshakeTask: Task<Void, Never>?
    /// The request the table was built from, reused to add a pilot later.
    private var openRequest: GKMatchRequest?
    private var lobbyTask: Task<Void, Never>?
    private var pendingPing: UInt64?
    private var ownPings: [UInt64] = []
    private var isListenerRegistered = false
    private var pendingMatchmakingIntent: MatchmakingIntent?
    private var signInAttempt: UUID?

    /// The host's grid and this guest's disagree, so no snapshot can be drawn.
    /// Said on screen rather than dropped, or the race just looks frozen.
    func reportGridMismatch(hostCars: Int, localCars: Int) {
        guard !isAuthoritative, status != .failed(reason: .gridMismatch) else { return }
        note("GRID MISMATCH: HOST \(hostCars) CARS, GUEST \(localCars)")
        status = .failed(reason: .gridMismatch)
    }

    /// A guest handed a track it doesn't have leaves and says why, rather
    /// than drawing the host's ships on some other track.
    private func refuses(_ tuning: TrackTuningSnapshot, from hostID: String) -> Bool {
        guard let reason = OnlineSeating.refusal(of: tuning, hostName: nameOf(hostID)) else { return false }
        note("UNKNOWN TRACK FROM HOST: \(tuning.trackID.uppercased())")
        leaveMatch()
        status = .failed(reason: reason)
        return true
    }

    /// A host whose garage track is a custom is told it stays solo, rather
    /// than finding the grid on another track with no word why.
    private func sayIfSolo(_ requested: String, racing: String?) {
        guard !TrackCatalog.racesOnline(requested) else { return }
        let name = TrackCatalog.track(id: requested).name
        note("SOLO TRACK: \(requested.uppercased())")
        inviteNotice = .soloTrack(name: name, racing: racing.map { TrackCatalog.track(id: $0).name })
    }

    // MARK: - Log

    /// `GameCenter` writes sign-in events here so one log tells the whole
    /// story: the pilot's problem is usually upstream of matchmaking.
    func log(_ message: String) { note(message) }

    private func note(_ message: String) {
        Self.logger.info("\(message, privacy: .public)")
        eventLog.append("\(Self.clock.string(from: .now)) \(message)")
        if eventLog.count > Self.logLines { eventLog.removeFirst(eventLog.count - Self.logLines) }
    }

    /// The whole log with a header on it, as one sendable block: worth
    /// reading a week later means knowing which build, which device, which
    /// pilot.
    ///
    /// Game Center cannot run in the simulator, so every multiplayer defect
    /// this game has ever had was found on hardware, away from a debugger,
    /// and reported from memory. This is the thing to send instead.
    func linkTranscript() -> String {
        let bundle = Bundle.main
        let version = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let build = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        let device = UIDevice.current
        var lines = [
            "ASTROCROSS LINK LOG",
            "\(Date.now.formatted(date: .abbreviated, time: .standard))",
            "APP \(version) (\(build)) · WIRE \(WireEnvelope.currentVersion)",
            "\(device.model) · iOS \(device.systemVersion)",
            "PILOT \(GKLocalPlayer.local.isAuthenticated ? GKLocalPlayer.local.displayName : "not signed in")",
            "STATE \(status.label ?? "IDLE")",
            "",
            "-- GAME CENTER --",
        ]
        lines += eventLog.isEmpty ? ["(nothing yet)"] : eventLog
        return lines.joined(separator: "\n")
    }

    /// Compact, readable description of a GameKit failure: `GK<code> <NAME>`.
    nonisolated func describe(_ error: Error) -> String {
        let nsError = error as NSError
        var text: String
        if let gkError = error as? GKError {
            let name: String = switch gkError.code {
            case .notAuthenticated: "NOT AUTHENTICATED"
            case .authenticationInProgress: "AUTH IN PROGRESS"
            case .userDenied: "USER DENIED"
            case .communicationsFailure: "COMMS FAILURE"
            case .invitationsDisabled: "INVITATIONS DISABLED"
            case .restrictedToAutomatch: "RESTRICTED TO AUTOMATCH"
            case .matchRequestInvalid: "MATCH REQUEST INVALID"
            case .matchNotConnected: "MATCH NOT CONNECTED"
            case .underage: "UNDERAGE"
            case .gameUnrecognized: "GAME UNRECOGNIZED"
            case .notSupported: "NOT SUPPORTED"
            case .invalidPlayer: "INVALID PLAYER"
            case .cancelled: "CANCELLED"
            case .iCloudUnavailable: "ICLOUD UNAVAILABLE"
            case .notAuthorized: "NOT AUTHORIZED"
            case .connectionTimeout: "CONNECTION TIMEOUT"
            case .apiNotAvailable: "API NOT AVAILABLE"
            default: gkError.localizedDescription.uppercased()
            }
            text = "GK\(gkError.code.rawValue) \(name)"
        } else {
            text = "\(nsError.domain)#\(nsError.code) \(nsError.localizedDescription)"
        }
        if let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? NSError {
            text += " ← \(underlying.domain)#\(underlying.code)"
        }
        return text
    }

    /// Convert a GameKit error to a specific failure reason with user-facing copy.
    nonisolated func failureReason(from error: Error) -> ConnectionFailureReason {
        if let gkError = error as? GKError {
            switch gkError.code {
            case .notAuthenticated:
                return .notSignedIn
            case .userDenied:
                return .authFailed(detail: "Sign-in was declined")
            case .communicationsFailure:
                return .communicationFailure(detail: gkError.localizedDescription)
            case .invitationsDisabled:
                return .invitationsDisabled
            case .matchNotConnected:
                return .connectionTimeout
            case .cancelled:
                return .cancelledByUser
            case .connectionTimeout:
                return .connectionTimeout
            case .apiNotAvailable:
                return .matchmakingUnavailable
            case .restrictedToAutomatch:
                return .invitationsDisabled
            case .notAuthorized:
                return .multiplayerRestricted
            default:
                return .gameCenterError(code: gkError.code.rawValue, detail: gkError.localizedDescription)
            }
        }
        let nsError = error as NSError
        return .gameCenterError(code: nsError.code, detail: nsError.localizedDescription)
    }

    // MARK: - Sign-in (driven by GameCenter)

    /// Invites only reach an authenticated player, so the listener goes on
    /// here, once.
    func signedIn() {
        if !isListenerRegistered {
            isListenerRegistered = true
            GKLocalPlayer.local.register(self)
        }
        let player = GKLocalPlayer.local
        note("SIGNED IN: \(player.displayName)")
        signInAttempt = nil
        if pendingMatchmakingIntent != nil { inviteNotice = nil }
        if player.isMultiplayerGamingRestricted {
            pendingMatchmakingIntent = nil
            status = .failed(reason: .multiplayerRestricted)
            return
        }
        loadInvitees()
        if let intent = pendingMatchmakingIntent {
            pendingMatchmakingIntent = nil
            switch intent {
            case .quickMatch: startQuickMatch()
            case .friendInvite: presentFriendInvite()
            case let .invite(players): invite(players)
            }
        }
    }

    /// Sign-in failed or was declined. `GameCenter` shows why; a search the
    /// pilot asked for is not left waiting on it.
    func signInEnded(reason: ConnectionFailureReason) {
        guard pendingMatchmakingIntent != nil else { return }
        pendingMatchmakingIntent = nil
        signInAttempt = nil
        inviteNotice = nil
        note("SIGN-IN ENDED: \(reason.userMessage)")
        status = .failed(reason: reason)
    }

    private func requireSignIn(_ intent: MatchmakingIntent) -> Bool {
        guard !GKLocalPlayer.local.isAuthenticated else { return true }
        pendingMatchmakingIntent = intent
        note("NOT SIGNED IN: SIGNING IN FIRST")
        inviteNotice = .signingIn
        GameCenter.shared.authenticate()
        // GameKit may never call back after an earlier failure; the tap
        // still has to end somewhere visible.
        let attempt = UUID()
        signInAttempt = attempt
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(12))
            guard let self, self.signInAttempt == attempt, self.pendingMatchmakingIntent != nil,
                  !GKLocalPlayer.local.isAuthenticated else { return }
            self.signInEnded(reason: .authTimeout)
        }
        return false
    }

    // MARK: - Matchmaking

    /// Automatch for one other pilot; bots fill the rest of the grid.
    func startQuickMatch() {
        guard requireSignIn(.quickMatch) else { return }
        startMatchmaking(recipients: nil)
    }

    /// Invitations straight from the app, so the pilot waits on the home
    /// screen instead of in a modal sheet. With a table already open and no
    /// race on it, the pilot is added to that table rather than being told to
    /// cancel and start over.
    func invite(_ players: [GKPlayer]) {
        guard requireSignIn(.invite(players)) else { return }
        let players = Array(players.prefix(OnlineSeating.maximumPilots - 1))
        guard !players.isEmpty else { return }
        if match != nil, lifecycle.phase == .configuring {
            addToOpenTable(players)
        } else {
            startMatchmaking(recipients: players)
        }
    }

    /// Asks a pilot again without disturbing anyone already at the table.
    func resendInvite(to player: GKPlayer) {
        guard requireSignIn(.invite([player])) else { return }
        note("RE-INVITING \(player.displayName)")
        inviteNotice = .inviteResent(name: player.displayName)
        if match != nil, lifecycle.phase == .configuring {
            addToOpenTable([player])
        } else {
            startMatchmaking(recipients: [player])
        }
    }

    /// Withdraws one invite. The rest of the table is untouched, and the door
    /// closes only if nobody else is still coming.
    func cancelInvite(to player: GKPlayer) {
        GKMatchmaker.shared().cancelPendingInvite(to: player)
        inviteRoster.answer(id: player.gamePlayerID, with: .cancelled)
        note("WITHDREW INVITE: \(player.displayName)")
        inviteNotice = .inviteWithdrawn(name: player.displayName)
        closeDoorIfSpent()
    }

    /// Adds pilots to a table that already exists, which is what lets an
    /// invite stand on its own: the seat is held here while Game Center
    /// carries the ask.
    private func addToOpenTable(_ players: [GKPlayer]) {
        guard let match, let request = openRequest else {
            startMatchmaking(recipients: players)
            return
        }
        for player in players {
            inviteRoster.invite(id: player.gamePlayerID, name: player.displayName, at: Self.now)
        }
        request.recipients = players
        request.maxPlayers = OnlineSeating.maximumPilots
        note("ADDING TO TABLE: \(players.map(\.displayName).joined(separator: ", "))")
        inviteNotice = .inviteSent(name: players.map(\.displayName).joined(separator: ", "))
        status = .matching
        beginDoorWatch()
        // Only the Sendable parts cross into the completion handler.
        let askedIDs = players.map(\.gamePlayerID)
        let askedNames = players.map(\.displayName).joined(separator: ", ")
        GKMatchmaker.shared().addPlayers(to: match, matchRequest: request) { [weak self] error in
            guard let error else { return }
            Task { @MainActor in
                guard let self else { return }
                // Never silent: a tapped invite that went nowhere has to say so.
                let detail = self.describe(error)
                self.note("ADD PLAYERS FAILED: \(detail)")
                for id in askedIDs {
                    self.inviteRoster.answer(id: id, with: .failedToDeliver)
                }
                self.inviteNotice = .inviteSendFailed(name: askedNames, detail: detail)
                self.closeDoorIfSpent()
            }
        }
    }

    /// Apple's picker, for anyone not in the in-app list.
    func presentFriendInvite() {
        guard requireSignIn(.friendInvite) else { return }
        guard !lifecycle.acceptsNetworkMessages else {
            note("PICKER REFUSED: ALREADY IN A MATCH")
            inviteNotice = .alreadyInMatch
            return
        }
        let request = GKMatchRequest()
        request.minPlayers = 2
        request.maxPlayers = OnlineSeating.maximumPilots
        request.defaultNumberOfPlayers = 2
        request.inviteMessage = "Race me in AstroCross"
        guard let controller = GKMatchmakerViewController(matchRequest: request) else {
            note("MATCHMAKER: CONTROLLER UNAVAILABLE")
            status = .failed(reason: .pickerUnavailable)
            return
        }
        controller.matchmakerDelegate = self
        controller.canStartWithMinimumPlayers = true
        controller.matchmakingMode = .inviteOnly
        role = .inviter
        inviteRoster.removeAll()
        matchmakingGeneration += 1
        inviteNotice = nil
        note("MATCHMAKER: INVITE PICKER OPEN")
        isPresentingMatchmaker = true
        status = .matching
        if !GameCenter.shared.present(controller) {
            isPresentingMatchmaker = false
            status = .failed(reason: .pickerUnavailable)
            return
        }
        watchPicker(controller)
    }

    /// Every way out of the picker should come back through a delegate
    /// callback. When it closes without one — no friend picked, no cancel —
    /// the garage would sit on FINDING PILOT forever with nothing sent, so
    /// say so and put the menu back.
    private func watchPicker(_ controller: GKMatchmakerViewController) {
        let generation = matchmakingGeneration
        Task { @MainActor [weak self, weak controller] in
            while true {
                try? await Task.sleep(for: .milliseconds(500))
                guard let self, self.isPresentingMatchmaker,
                      self.matchmakingGeneration == generation else { return }
                // A delegate callback clears the delegate on its way out.
                if let controller, controller.matchmakerDelegate == nil { return }
                if let controller, controller.presentingViewController != nil { continue }
                self.note("PICKER CLOSED WITH NO ANSWER FROM GAME CENTER")
                self.isPresentingMatchmaker = false
                if self.lifecycle.phase == .idle {
                    self.status = .idle
                    self.inviteNotice = .pickerClosed
                }
                return
            }
        }
    }

    /// Drops a search, every outstanding invite, and a table still being
    /// seated. Per-pilot withdrawal is `cancelInvite(to:)`.
    func cancelMatchmaking() {
        pendingMatchmakingIntent = nil
        note("MATCHMAKING: CANCELLED BY PILOT")
        leaveMatch()
    }

    /// Ends every ask this device still has out. A table being torn down must
    /// not leave an invite alive: the friend accepts it minutes later, lands
    /// in a match the host has already abandoned, and — being the only pilot
    /// left — seats themselves as host and sits in an empty arena.
    private func voidOutstandingInvites() {
        matchmakingGeneration += 1
        for ticket in inviteRoster.waiting {
            if let player = invitees.first(where: { $0.gamePlayerID == ticket.id }) {
                GKMatchmaker.shared().cancelPendingInvite(to: player)
            }
        }
        GKMatchmaker.shared().cancel()
    }

    /// Nobody is coming any more: say why, and stop holding the table up.
    /// Called from every path that can empty the roster, so a withdrawn or
    /// undeliverable invite always ends somewhere visible.
    private func closeDoorIfSpent() {
        guard inviteRoster.isSpent, match?.players.isEmpty != false,
              lifecycle.phase != .active else { return }
        let names = inviteRoster.tickets.map(\.name).joined(separator: ", ")
        let everyoneSaidNo = inviteRoster.tickets.allSatisfy { $0.state == .declined }
        note("DOOR CLOSED: NOBODY COMING")
        let roster = inviteRoster
        leaveMatch()
        inviteRoster = roster
        status = .failed(reason: everyoneSaidNo ? .everyoneDeclined(names: names) : .inviteWindowClosed(names: names))
    }

    /// The invite list with GameKit left behind, so ordering and hiding live
    /// in `WARBLECore` where they can be tested.
    var pilotCandidates: [PilotCandidate] {
        invitees.map {
            PilotCandidate(id: $0.gamePlayerID, name: $0.displayName, isFriend: friendIDs.contains($0.gamePlayerID))
        }
    }

    func invite(pilotID: String) {
        guard let player = invitees.first(where: { $0.gamePlayerID == pilotID }) else { return }
        invite([player])
    }

    /// Why the friends half of the list is empty, in the one log Ian can read
    /// on the phone: refused, restricted, or never asked.
    private func noteFriendsAuthorization() {
        GKLocalPlayer.local.loadFriendsAuthorizationStatus { [weak self] authorization, error in
            let word: String
            switch authorization {
            case .notDetermined: word = "NOT ASKED YET"
            case .restricted: word = "RESTRICTED (SCREEN TIME)"
            case .denied: word = "DENIED BY PLAYER"
            case .authorized: word = "AUTHORIZED"
            @unknown default: word = "STATUS \(authorization.rawValue)"
            }
            Task { @MainActor in
                guard let self else { return }
                self.note("FRIENDS ACCESS: \(word)")
                if let error { self.note("FRIENDS ACCESS: \(self.describe(error))") }
            }
        }
    }

    func loadInvitees() {
        guard GKLocalPlayer.local.isAuthenticated, !isLoadingInvitees else { return }
        isLoadingInvitees = true
        GKLocalPlayer.local.loadRecentPlayers { [weak self] recent, recentError in
            nonisolated(unsafe) let recent = recent
            GKLocalPlayer.local.loadFriends { friends, friendsError in
                nonisolated(unsafe) let friends = friends
                Task { @MainActor in
                    guard let self else { return }
                    if let recentError { self.note("RECENT PLAYERS: \(self.describe(recentError))") }
                    if let friendsError {
                        // GK100 means the friends list was asked for without
                        // `NSGKFriendListUsageDescription` in Info.plist, which
                        // is a build fault, not a player one. Say which.
                        self.note("FRIENDS: \(self.describe(friendsError))")
                        self.noteFriendsAuthorization()
                    }
                    var seen: Set<String> = []
                    self.friendIDs = Set((friends ?? []).map(\.gamePlayerID))
                    self.invitees = ((recent ?? []) + (friends ?? []))
                        .filter { seen.insert($0.gamePlayerID).inserted }
                    self.note("INVITEES: \(self.invitees.count) · \(self.friendIDs.count) FRIENDS")
                    self.isLoadingInvitees = false
                    self.restoreLastMatchOpponents()
                }
            }
        }
    }

    // MARK: - Rematch

    /// Whether a rematch with last match opponents is possible.
    var canRematch: Bool {
        !lastMatchOpponents.isEmpty && GKLocalPlayer.local.isAuthenticated
    }

    /// Names of opponents from the last match, for display.
    var lastMatchOpponentNames: String {
        lastMatchOpponents.map(\.displayName).joined(separator: ", ")
    }

    /// Invites the opponents from the last completed or failed match.
    func rematch() {
        guard canRematch else { return }
        note("REMATCH: \(lastMatchOpponents.map(\.displayName).joined(separator: ", "))")
        invite(lastMatchOpponents)
    }

    /// Records the current match's opponents for future rematch.
    private func saveLastMatchOpponents() {
        guard let match, !match.players.isEmpty else { return }
        lastMatchOpponents = match.players
        let ids = match.players.map(\.gamePlayerID)
        UserDefaults.standard.set(ids, forKey: Self.lastMatchOpponentIDsKey)
        note("SAVED OPPONENTS FOR REMATCH: \(match.players.map(\.displayName).joined(separator: ", "))")
    }

    /// Restores last match opponents from UserDefaults using invitees list.
    private func restoreLastMatchOpponents() {
        guard let ids = UserDefaults.standard.stringArray(forKey: Self.lastMatchOpponentIDsKey),
              !ids.isEmpty else { return }
        let idSet = Set(ids)
        lastMatchOpponents = invitees.filter { idSet.contains($0.gamePlayerID) }
        if !lastMatchOpponents.isEmpty {
            note("RESTORED REMATCH OPPONENTS: \(lastMatchOpponents.map(\.displayName).joined(separator: ", "))")
        }
    }

    /// Clears last match opponents (called when starting a fresh match).
    private func clearLastMatchOpponentsOnNewMatch() {
        // Don't clear the saved IDs - only clear the in-memory list.
        // The saved IDs are preserved so rematch works across app restarts.
    }

    private func startMatchmaking(recipients: [GKPlayer]?) {
        guard !lifecycle.acceptsNetworkMessages else {
            note("MATCHMAKING REFUSED: ALREADY IN A MATCH")
            inviteNotice = .alreadyInMatch
            return
        }
        let request = GKMatchRequest()
        let partySize = min(OnlineSeating.maximumPilots, 1 + (recipients?.count ?? 1))
        request.minPlayers = 2
        request.maxPlayers = partySize
        request.defaultNumberOfPlayers = partySize
        request.inviteMessage = "Race me in AstroCross"
        request.recipients = recipients
        role = recipients != nil ? .inviter : .automatch
        inviteRoster.removeAll()
        for player in recipients ?? [] {
            inviteRoster.invite(id: player.gamePlayerID, name: player.displayName, at: Self.now)
        }
        openRequest = request
        matchmakingGeneration += 1
        let generation = matchmakingGeneration
        request.recipientResponseHandler = { [weak self] player, response in
            let name = player.displayName
            let playerID = player.gamePlayerID
            Task { @MainActor in
                guard let self, generation == self.matchmakingGeneration else { return }
                self.note("INVITE → \(name): \(Self.describe(response))")
                self.inviteRoster.answer(id: playerID, with: Self.inviteState(for: response))
                if let notice = Self.inviteNotice(for: response, name: name) { self.inviteNotice = notice }
                guard response != .accepted else { return }
                // A pilot who has not answered yet is not a pilot who said no:
                // the table keeps their seat until the door closes or Ian
                // withdraws it. Only a real no ends the search.
                self.closeDoorIfSpent()
                if case .matching = self.status { self.tryStartAsHost() }
            }
        }
        inviteNotice = recipients.map { .inviteSent(name: $0.map(\.displayName).joined(separator: ", ")) }
        if let recipients {
            note("INVITING \(recipients.map(\.displayName).joined(separator: ", "))")
        } else {
            note("QUICK MATCH: SEARCHING")
        }
        status = .matching
        GKMatchmaker.shared().findMatch(for: request) { [weak self] match, error in
            nonisolated(unsafe) let match = match
            let failureReason = error.map { self?.failureReason(from: $0) ?? .matchmakingUnavailable }
            Task { @MainActor in
                // Same rule as an accepted invite: only a newer intent may
                // cancel this one. A status that drifted must not silently
                // throw away a match Game Center actually found.
                guard let self, generation == self.matchmakingGeneration else { return }
                if let failureReason {
                    self.note("MATCHMAKING FAILED: \(failureReason.userMessage)")
                    self.status = .failed(reason: failureReason)
                    return
                }
                guard let match else {
                    self.status = .failed(reason: .matchmakingUnavailable)
                    return
                }
                self.note("MATCH FOUND: [\(match.players.map(\.displayName).joined(separator: ", "))] · EXPECTING \(match.expectedPlayerCount)")
                self.configure(match)
            }
        }
    }

    private static func describe(_ response: GKInviteRecipientResponse) -> String {
        switch response {
        case .accepted: "ACCEPTED"
        case .declined: "DECLINED"
        case .failed: "FAILED TO DELIVER"
        case .incompatible: "INCOMPATIBLE (NO APP / VERSION)"
        case .unableToConnect: "UNABLE TO CONNECT"
        case .noAnswer: "NO ANSWER"
        @unknown default: "RESPONSE \(response.rawValue)"
        }
    }

    /// GameKit's answer as roster state. `.noAnswer` and `.unableToConnect`
    /// stay *waiting*: Game Center has stopped chasing, but the invite is
    /// still sitting on their phone and accepting it later still works.
    private static func inviteState(for response: GKInviteRecipientResponse) -> InviteState {
        switch response {
        case .accepted: .accepted
        case .declined: .declined
        case .failed: .failedToDeliver
        case .incompatible: .incompatible
        case .unableToConnect: .unableToConnect
        case .noAnswer: .noAnswer
        @unknown default: .noAnswer
        }
    }

    private static func inviteNotice(for response: GKInviteRecipientResponse, name: String) -> InviteNotice? {
        switch response {
        case .accepted: .accepted(name: name)
        case .declined: .declined(name: name)
        case .failed: .failedToDeliver(name: name)
        case .incompatible: .incompatible(name: name)
        case .unableToConnect: .unableToConnect(name: name)
        case .noAnswer: .noAnswer(name: name)
        @unknown default: nil
        }
    }

    private static func failureReason(for response: GKInviteRecipientResponse, name: String) -> ConnectionFailureReason? {
        switch response {
        case .accepted: nil
        case .declined: .inviteDeclined(name: name)
        case .failed: .inviteDeliveryFailed(name: name)
        case .incompatible: .inviteIncompatible(name: name)
        case .unableToConnect: .inviteUnableToConnect(name: name)
        case .noAnswer: .inviteNoAnswer(name: name)
        @unknown default: nil
        }
    }

    // MARK: - Seating

    private func configure(_ match: GKMatch) {
        if let stale = self.match, stale !== match { disconnectTransport() }
        self.match = match
        resetTable()
        lifecycle.beginConfiguration()
        match.delegate = self
        status = .matching
        sayHello()
        note("TABLE: [\(match.players.map(\.displayName).joined(separator: ", "))] · EXPECTING \(match.expectedPlayerCount) · \(role)")
        beginDoorWatch()
        tryStartAsHost()
    }

    private func resetTable() {
        hostID = nil
        hostTuning = .defaults
        readyPeers = []
        seating = [:]
        mismatchedPeers = []
        unreadablePeers = []
        inputBuffers = [:]
        droppedCars = []
        hulls = [:]
        pendingEvents = []
        pendingRails = nil
        pendingRuts = []
        liveness.reset()
        stalledPeers = []
        snapshotGate.reset()
        eventGate.reset()
        lobbyTask?.cancel()
        lobbyTask = nil
        stage = .none
        lobby = OnlineLobby(race: 1)
        series = GrandPrix(rounds: 1, cars: 1)
        race = 0
        localVote = nil
        isMatchReady = false
        isAuthoritative = false
        localCar = 0
        sendFailureNoted = false
    }

    /// Holds the table open while somebody might still turn up, and says how
    /// long is left. Three different waits, deliberately not one number:
    ///
    /// - a pilot has connected → seat the grid after `seatWithWhoIsHere`
    ///   rather than waiting on someone who may never answer;
    /// - an invite is out → hold the seat for `inviteWait` (minutes), so a
    ///   friend who picks their phone up later still lands on this grid
    ///   without being asked again;
    /// - plain automatch with nobody coming → give up at `connect`.
    /// Apple's picker never says who it asked, so there are no tickets to
    /// count — but GameKit still reports a seat it expects to fill. That is
    /// enough to hold the table: an invite sent through the picker must not
    /// die on the plain-automatch clock the way it did for Ian, forty-five
    /// seconds after he sent it.
    private var isHoldingSeatsForInvitees: Bool {
        role == .inviter && (match?.expectedPlayerCount ?? 0) > 0
    }

    private func beginDoorWatch() {
        doorTask?.cancel()
        waitingSince = waitingSince ?? Self.now
        let matchIdentifier = match.map(ObjectIdentifier.init)
        doorTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self, self.match.map(ObjectIdentifier.init) == matchIdentifier,
                      self.lifecycle.phase == .configuring else { return }
                let now = Self.now
                let waited = Int(now - (self.waitingSince ?? now))
                let peersHere = !(self.match?.players.isEmpty ?? true)

                if peersHere {
                    // Said again every second: GameKit drops a message that
                    // lands before the peer's delegate is up.
                    self.sayHello()
                    self.doorSecondsRemaining = nil
                    if waited >= OnlineTimeouts.seatWithWhoIsHereSeconds {
                        self.note("SEATING WITH WHO IS HERE AFTER \(waited)s")
                        self.tryStartAsHost(seatingWithWhoIsHere: true)
                        return
                    }
                } else if self.inviteRoster.isAnyoneComing || self.isHoldingSeatsForInvitees {
                    let left = self.inviteRoster.secondsUntilDoorCloses(at: now)
                        ?? max(0, OnlineTimeouts.inviteWaitSeconds - waited)
                    self.doorSecondsRemaining = left
                    if left == 0 {
                        self.note("INVITE WINDOW CLOSED AFTER \(OnlineTimeouts.inviteWaitSeconds)s")
                        for ticket in self.inviteRoster.waiting {
                            self.inviteRoster.answer(id: ticket.id, with: .noAnswer)
                        }
                        let asked = self.inviteRoster.tickets.map(\.name).joined(separator: ", ")
                        let names = asked.isEmpty ? "The pilot you invited" : asked
                        let roster = self.inviteRoster
                        self.leaveMatch()
                        self.inviteRoster = roster
                        self.status = .failed(reason: .inviteWindowClosed(names: names))
                        return
                    }
                } else {
                    self.doorSecondsRemaining = nil
                    if waited >= OnlineTimeouts.connectSeconds {
                        self.note("CONNECT TIMED OUT AFTER \(waited)s")
                        self.leaveMatch()
                        self.status = .failed(reason: .connectTimeout)
                        return
                    }
                }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    /// Once every seat that will fill has filled, the host seats the grid:
    /// itself in car zero, guests behind it by player ID, bots in the rest.
    private func tryStartAsHost(seatingWithWhoIsHere: Bool = false) {
        guard let match, lifecycle.phase == .configuring else { return }
        // `absentCount` is only the pilots who will not be coming. Someone
        // who simply has not answered keeps their seat, so the grid waits —
        // unless a pilot is already here and has waited long enough.
        guard seatingWithWhoIsHere || match.expectedPlayerCount <= inviteRoster.absentCount else {
            if let summary = inviteRoster.waitingSummary(at: Self.now) { note(summary) }
            return
        }
        // A pilot on another build never takes a seat.
        let peerIDs = match.players.map(\.gamePlayerID).filter { !mismatchedPeers.contains($0) }
        guard !peerIDs.isEmpty else {
            note("WAITING FOR A PILOT TO CONNECT")
            return
        }
        let localID = GKLocalPlayer.local.gamePlayerID
        guard OnlineSeating.localHosts(localID: localID, peerIDs: peerIDs, role: role) else {
            note("WAITING FOR HOST TO SEAT THE GRID")
            return
        }
        seating = OnlineSeating.plan(hostID: localID, peerIDs: peerIDs)
        hostID = localID
        hostTuning = OnlineSeating.raceTuning(preferredTuning, pilots: seating.count)
        sayIfSolo(preferredTuning.trackID, racing: nil)
        isAuthoritative = true
        startConfiguredMatch()
    }

    private func startConfiguredMatch() {
        guard lifecycle.phase == .configuring, let car = seating[GKLocalPlayer.local.gamePlayerID] else { return }
        handshakeTask?.cancel()
        doorTask?.cancel()
        doorTask = nil
        doorSecondsRemaining = nil
        waitingSince = nil
        localCar = car
        note("SEATED IN CAR \(car) · \(isAuthoritative ? "HOST" : "GUEST") · \(seating.count) PILOTS · \(hostTuning.trackID.uppercased())")
        lifecycle.beginMatch()
        snapshotGate.reset()
        eventGate.reset()
        isMatchReady = allPeersReady
        status = isMatchReady ? .connected : .matching
        sendHandshake()
        beginHandshake()
        beginHeartbeat()
        if isMatchReady, isAuthoritative { openLobby() }
    }

    /// The table is on once every seat still flying has shaken hands --
    /// checked on each hello back, and again whenever a seat goes to a bot,
    /// since that can leave nobody left to wait for.
    private func startIfEveryoneReady() {
        guard allPeersReady else { return }
        if !isMatchReady {
            isMatchReady = true
            if isAuthoritative { openLobby() }
        }
        if status != .connected, droppedCars.isEmpty { status = .connected }
    }

    private var allPeersReady: Bool {
        guard match != nil, lifecycle.phase == .active else { return false }
        // A seat that has dropped or was turned away is a bot: nobody waits on it.
        let flying = seating.filter { !droppedCars.contains($0.value) }
        return OnlineSeating.allPeersReady(seating: flying, localID: GKLocalPlayer.local.gamePlayerID, readyPeers: readyPeers)
    }

    /// GameKit drops a message sent before the peer's delegate is installed,
    /// so `.ready` goes out every second until everyone has answered.
    private func beginHandshake() {
        handshakeTask?.cancel()
        let matchIdentifier = match.map(ObjectIdentifier.init)
        handshakeTask = Task { @MainActor [weak self] in
            var elapsed = 0
            while !Task.isCancelled {
                guard let self, self.match.map(ObjectIdentifier.init) == matchIdentifier else { return }
                if self.allPeersReady { return }
                if elapsed >= Self.handshakeTimeoutSeconds {
                    self.note("HANDSHAKE TIMED OUT")
                    self.leaveMatch()
                    self.status = .failed(reason: .handshakeTimeout)
                    return
                }
                self.sendHandshake()
                try? await Task.sleep(for: .seconds(1))
                elapsed += 1
            }
        }
    }

    private func sendHandshake() {
        if isAuthoritative, !seating.isEmpty {
            send(.seating(plan: seating, tuning: hostTuning), mode: .reliable)
        }
        send(.ready, mode: .reliable)
        announceHull()
    }

    /// Tell the table which hull this board flies. Sent with the handshake
    /// once seated, and again whenever the hangar changes the pick, so a
    /// hull bought between races shows on every phone for the next one.
    func announceHull() {
        guard match != nil, let car = seating[GKLocalPlayer.local.gamePlayerID] else { return }
        let hull = PilotProfileStore.shared.flownHull(allowedBy: HullEntitlements.shared)
        hulls[car] = hull
        send(.profile(seat: car, hull: hull), mode: .reliable)
    }

    /// The hull a car on the host's grid is drawn as, on every board.
    func hull(forCar car: Int) -> Hull {
        guard car >= 0 else { return .default }
        return Hull.grid(cars: max(seating.count, car + 1), pilots: hulls)[car]
    }

    private func beginHeartbeat() {
        heartbeatTask?.cancel()
        let localID = GKLocalPlayer.local.gamePlayerID
        liveness.begin(peers: seating.keys.filter { $0 != localID }, at: Self.now)
        heartbeatTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self, !Task.isCancelled, self.match != nil else { return }
                self.sendPing()
                self.checkPeerLiveness()
            }
        }
    }

    private func checkPeerLiveness() {
        guard isMatchReady, lifecycle.acceptsGameplayData else { return }
        let localID = GKLocalPlayer.local.gamePlayerID
        // A guest only needs the host; the host needs everyone.
        let watched = isAuthoritative
            ? seating.keys.filter { $0 != localID && !droppedCars.contains(seating[$0] ?? -1) }
            : [hostID].compactMap { $0 }
        for id in liveness.check(peers: watched, at: Self.now) {
            // GameKit's own player list is the truth about who is on the
            // link. A pilot it still lists is sitting right there — quiet,
            // maybe stalled, but not gone. Handing their car to a bot and
            // telling everyone they left is the worse of the two mistakes.
            guard match?.players.contains(where: { $0.gamePlayerID == id }) != true else {
                if stalledPeers.insert(id).inserted {
                    note("LINK STALLED: NOTHING FROM \(nameOf(id)) IN \(Int(Self.peerSilenceSeconds))s · STILL CONNECTED")
                }
                continue
            }
            note("SILENT LINK: \(nameOf(id)) GONE FROM THE MATCH")
            pilotLeft(id, name: nameOf(id))
        }
    }

    private func nameOf(_ playerID: String) -> String {
        match?.players.first { $0.gamePlayerID == playerID }?.displayName ?? "PILOT"
    }

    /// Every board's build, said to everyone the moment it joins a table.
    /// Quiet: a hello that fails to send is said again next second, and must
    /// never end the table.
    private func sayHello() {
        sendQuietly(.hello, mode: .reliable)
    }

    /// A pilot on another build can't race this table. They are never
    /// seated, a seat they already hold goes to a bot, and every board --
    /// each hears the other build for itself -- says who needs the update.
    /// Only a host on another build ends the table for this phone.
    private func turnAway(_ playerID: String, version: UInt16) {
        guard mismatchedPeers.insert(playerID).inserted else { return }
        let name = nameOf(playerID)
        let local = WireEnvelope.currentVersion
        note("WIRE MISMATCH: \(name) ON WIRE \(version), WE ARE \(local) · NOT SEATED")
        inviteNotice = .wireMismatch(name: name, theyNeedUpdate: version < local)
        readyPeers.remove(playerID)
        let failure = ConnectionFailureReason.wireMismatch(peerName: name, peerVersion: version, localVersion: local)
        let anyoneElse = match?.players.contains { !mismatchedPeers.contains($0.gamePlayerID) } ?? false
        switch lifecycle.phase {
        case .configuring:
            // The pilot who asked us is the one who would seat us.
            guard playerID == inviterID || (!anyoneElse && !inviteRoster.isAnyoneComing) else {
                tryStartAsHost()
                return
            }
            leaveMatch()
            status = .failed(reason: failure)
        case .active:
            if playerID == hostID {
                heartbeatTask?.cancel()
                lifecycle.finish()
                disconnectTransport()
                status = .failed(reason: failure)
                return
            }
            guard let car = seating[playerID], car != 0, droppedCars.insert(car).inserted else { return }
            inputBuffers[car] = nil
            if isAuthoritative, droppedCars.count >= seating.count - 1 {
                status = .failed(reason: failure)
            }
            startIfEveryoneReady()
        default:
            break
        }
    }

    /// Host gone: the guest's race is over. Guest gone: their car is a bot.
    private func pilotLeft(_ playerID: String, name: String) {
        guard lifecycle.acceptsGameplayData else { return }
        readyPeers.remove(playerID)
        if !isAuthoritative {
            guard playerID == hostID else {
                // A fellow guest: their car is the host's bot now. Said here
                // too, so the whole table knows, and not waited on.
                guard let car = seating[playerID], droppedCars.insert(car).inserted else { return }
                note("\(name) DROPPED · CAR \(car) TO A BOT")
                inviteNotice = .pilotDropped(name: name)
                startIfEveryoneReady()
                return
            }
            note("HOST \(name) LEFT")
            heartbeatTask?.cancel()
            lifecycle.finish()
            disconnectTransport()
            status = .failed(reason: .hostLeft(name: name))
            return
        }
        guard let car = seating[playerID], car != 0, !droppedCars.contains(car) else { return }
        droppedCars.insert(car)
        inputBuffers[car] = nil
        if lobby.votes.removeValue(forKey: playerID) != nil, stage == .lobby {
            send(.lobby(lobby), mode: .reliable)
        }
        inviteNotice = .pilotDropped(name: name)
        note("\(name) DROPPED · CAR \(car) TO A BOT")
        if droppedCars.count >= seating.count - 1 {
            status = .failed(reason: .everyoneLeft)
        }
        startIfEveryoneReady()
    }

    // MARK: - Lobby

    /// The host opens the vote: once every pilot has shaken hands, and again
    /// after each race.
    /// `finishingOrder` is the race just run, host car indices, for the
    /// points table; nil before the first race.
    func openLobby(recording finishingOrder: [Int]? = nil) {
        guard isAuthoritative, lifecycle.acceptsGameplayData, stage != .lobby else { return }
        if race == 0 { series = freshSeries() }
        if let finishingOrder, stage == .racing { series.record(finishingOrder) }
        lobby = OnlineLobby(race: race + 1, series: series)
        localVote = nil
        stage = .lobby
        note("LOBBY OPEN · VOTING FOR RACE \(lobby.race)" + (series.isComplete ? " · SERIES OVER" : " · ROUND \(series.nextRound)/\(series.rounds)"))
        send(.lobby(lobby), mode: .reliable)
        beginLobbyClock()
    }

    /// Once a second: count down, say the vote to the table (which also
    /// covers a guest that missed the last one), and go at zero.
    private func beginLobbyClock() {
        lobbyTask?.cancel()
        let matchIdentifier = match.map(ObjectIdentifier.init)
        let votingFor = lobby.race
        lobbyTask = Task { @MainActor [weak self] in
            var elapsed = 0
            var allVotedAt: Int?
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self, !Task.isCancelled, self.match.map(ObjectIdentifier.init) == matchIdentifier,
                      self.stage == .lobby, self.lobby.race == votingFor else { return }
                elapsed += 1
                if allVotedAt == nil, OnlineLobby.everyoneVoted(votes: self.lobby.votes, pilots: self.seatedPilotIDs) {
                    allVotedAt = elapsed
                }
                self.lobby.secondsLeft = OnlineLobby.secondsLeft(elapsed: elapsed, allVotedAt: allVotedAt)
                if self.lobby.secondsLeft == 0 {
                    self.startRace()
                    return
                }
                self.send(.lobby(self.lobby), mode: .reliable)
            }
        }
    }

    /// Pilots still at the table.
    private var seatedPilotIDs: [String] {
        seating.filter { !droppedCars.contains($0.value) }.map(\.key)
    }

    func vote(for trackID: String) {
        guard stage == .lobby, lifecycle.acceptsGameplayData, TrackCatalog.racesOnline(trackID) else { return }
        localVote = trackID
        if isAuthoritative {
            lobby.votes[GKLocalPlayer.local.gamePlayerID] = trackID
            send(.lobby(lobby), mode: .reliable)
        } else {
            send(.vote(trackID: trackID), mode: .reliable)
        }
    }

    /// The host changed the field or the race count in the lobby before a
    /// series' first race: the table it shows is rebuilt to match. Mid-series
    /// the lobby locks both, since points are kept per car.
    private func reformatUnstartedSeries(from old: TrackTuningSnapshot) {
        guard isAuthoritative, stage == .lobby, series.roundsDone == 0,
              old.races != preferredTuning.races || old.rivalCount != preferredTuning.rivalCount else { return }
        series = freshSeries()
        lobby.series = series
        send(.lobby(lobby), mode: .reliable)
    }

    /// Whether the lobby may change the field size and race count now.
    var formatIsOpen: Bool { series.roundsDone == 0 || series.isComplete }

    /// The series the host's garage asks for, on the grid the host will fly.
    private func freshSeries() -> GrandPrix {
        let grid = OnlineSeating.raceTuning(preferredTuning, pilots: seating.count)
        return GrandPrix(rounds: preferredTuning.races, cars: grid.rivalCount + 1)
    }

    /// The host ends the vote: the winning track, the host's own laps and
    /// field, to every board.
    func startRace() {
        guard isAuthoritative, stage == .lobby, lifecycle.acceptsGameplayData else { return }
        lobbyTask?.cancel()
        lobbyTask = nil
        // A finished series stays on the lobby to be read; the next go
        // starts a new one.
        if series.isComplete { series = freshSeries() }
        var setup = preferredTuning
        setup.trackID = lobby.winner(fallback: preferredTuning.trackID, roll: Int.random(in: 0 ..< 1_000_000))
        hostTuning = OnlineSeating.raceTuning(setup, pilots: seating.count)
        if hostTuning.trackID != setup.trackID { sayIfSolo(setup.trackID, racing: hostTuning.trackID) }
        note("GO · RACE \(lobby.race) · \(hostTuning.trackID.uppercased()) · \(lobby.votes.count) VOTES")
        send(.go(race: lobby.race, tuning: hostTuning, series: series), mode: .reliable)
        beginRace(lobby.race)
    }

    private func beginRace(_ number: Int) {
        race = number
        inputBuffers = [:]
        snapshotGate.reset()
        eventGate.reset()
        pendingEvents = []
        pendingRails = nil
        pendingRuts = []
        // The last race's session is gone; the next one hooks itself on start.
        onSnapshot = nil
        onEvents = nil
        onRails = nil
        onRuts = nil
        localVote = nil
        stage = .racing
    }

    // MARK: - Sending

    func sendInput(_ input: PlayerInput) {
        guard lifecycle.acceptsGameplayData, stage == .racing, !isAuthoritative else { return }
        sendQuietly(.input(seat: localCar, race: race, value: input), mode: .unreliable)
    }

    func sendSnapshot(_ snapshot: RaceSnapshot) {
        guard lifecycle.acceptsGameplayData, stage == .racing, isAuthoritative else { return }
        var snapshot = snapshot
        snapshot.race = race
        sendQuietly(.snapshot(snapshot), mode: .unreliable)
    }

    func sendEvents(_ events: [TrackEvent]) {
        guard lifecycle.acceptsGameplayData, stage == .racing, isAuthoritative else { return }
        send(.events(events), mode: .reliable)
    }

    func sendRails(_ rails: RailSnapshot) {
        guard lifecycle.acceptsGameplayData, stage == .racing, isAuthoritative else { return }
        send(.rails(rails), mode: .reliable)
    }

    func sendRuts(_ ruts: RutSnapshot) {
        guard lifecycle.acceptsGameplayData, stage == .racing, isAuthoritative else { return }
        send(.ruts(ruts), mode: .reliable)
    }

    private func sendPing() {
        let sentAt = DispatchTime.now().uptimeNanoseconds
        pendingPing = sentAt
        ownPings.append(sentAt)
        if ownPings.count > 4 { ownPings.removeFirst(ownPings.count - 4) }
        sendQuietly(.ping(nanoseconds: sentAt), to: nil, mode: .unreliable)
    }

    /// Reliable sends carry real state, so a throw ends in a visible status.
    private func send(_ payload: WirePayload, mode: GKMatch.SendDataMode) {
        guard let match, !match.players.isEmpty else { return }
        do {
            sequence &+= 1
            let data = try codec.encode(WireEnvelope(sequence: sequence, payload: payload))
            try match.sendData(toAllPlayers: data, with: mode)
        } catch {
            note("SEND FAILED: \(describe(error))")
            status = .failed(reason: .sendFailed(detail: describe(error)))
        }
    }

    /// Unreliable traffic: noted once, never fatal. Silence detection is what
    /// decides a link is gone.
    private func sendQuietly(_ payload: WirePayload, to playerID: String? = nil, mode: GKMatch.SendDataMode) {
        guard let match else { return }
        do {
            sequence &+= 1
            let data = try codec.encode(WireEnvelope(sequence: sequence, payload: payload))
            // Snapshot entropy can vary. Never hand Game Center an
            // oversized unreliable packet: a rare larger one goes reliably.
            let transport: GKMatch.SendDataMode = mode == .unreliable && data.count >= WireCodec.unreliableBudget ? .reliable : mode
            if let playerID {
                guard let player = match.players.first(where: { $0.gamePlayerID == playerID }) else { return }
                try match.send(data, to: [player], dataMode: transport)
            } else {
                guard !match.players.isEmpty else { return }
                try match.sendData(toAllPlayers: data, with: transport)
            }
        } catch {
            if !sendFailureNoted {
                sendFailureNoted = true
                note("UNRELIABLE SEND FAILED: \(describe(error))")
            }
        }
    }

    // MARK: - Receiving

    private func receive(_ data: Data, from playerID: String) {
        liveness.heard(playerID, at: Self.now)
        if stalledPeers.remove(playerID) != nil { note("LINK BACK: \(nameOf(playerID))") }
        let envelope: WireEnvelope
        do {
            envelope = try codec.decode(data)
        } catch WireProtocolError.unsupportedVersion(let version) {
            turnAway(playerID, version: version)
            return
        } catch {
            // Said, not swallowed: an unreadable pad is a ship that flies itself.
            if unreadablePeers.insert(playerID).inserted {
                let name = nameOf(playerID)
                note("UNREADABLE PACKET FROM \(name)")
                inviteNotice = .unreadablePacket(name: name)
            }
            return
        }
        switch envelope.payload {
        case let .input(seat, raceNumber, value):
            guard lifecycle.acceptsGameplayData, isAuthoritative, stage == .racing, raceNumber == race,
                  seat != 0, seating[playerID] == seat else { return }
            if droppedCars.contains(seat) {
                // Went quiet long enough to be handed to a bot, and is back.
                guard match?.players.contains(where: { $0.gamePlayerID == playerID }) == true else { return }
                droppedCars.remove(seat)
                let name = nameOf(playerID)
                note("\(name) BACK · CAR \(seat)")
                inviteNotice = .pilotBack(name: name)
                if case .failed = status { status = .connected }
            }
            var buffer = inputBuffers[seat] ?? RemoteInputBuffer()
            if buffer.accept(value, at: Self.now) { inputBuffers[seat] = buffer }
        case let .vote(trackID):
            guard lifecycle.acceptsGameplayData, isAuthoritative, stage == .lobby,
                  let car = seating[playerID], !droppedCars.contains(car), TrackCatalog.racesOnline(trackID) else { return }
            lobby.votes[playerID] = trackID
            send(.lobby(lobby), mode: .reliable)
        case let .lobby(update):
            guard lifecycle.acceptsGameplayData, !isAuthoritative, playerID == hostID, update.race > race else { return }
            if stage != .lobby || lobby.race != update.race {
                localVote = nil
                note("LOBBY · VOTING FOR RACE \(update.race)")
            }
            lobby = update
            series = update.series
            stage = .lobby
        case let .go(number, tuning, table):
            guard lifecycle.acceptsGameplayData, !isAuthoritative, playerID == hostID, number > race,
                  !refuses(tuning, from: playerID) else { return }
            hostTuning = tuning
            series = table
            note("GO · RACE \(number) · \(tuning.trackID.uppercased())")
            beginRace(number)
        case let .seating(plan, tuning):
            guard lifecycle.phase == .configuring, plan[GKLocalPlayer.local.gamePlayerID] != nil,
                  !refuses(tuning, from: playerID) else { return }
            seating = plan
            hostID = playerID
            hostTuning = tuning
            isAuthoritative = false
            startConfiguredMatch()
        case let .snapshot(snapshot):
            guard lifecycle.acceptsGameplayData, !isAuthoritative, playerID == hostID, stage == .racing,
                  snapshot.race == race, snapshotGate.accept(tick: snapshot.tick) else { return }
            onSnapshot?(snapshot)
        case let .events(events):
            guard lifecycle.acceptsGameplayData, !isAuthoritative, playerID == hostID, stage == .racing,
                  eventGate.accept(sequence: envelope.sequence) else { return }
            if let onEvents { onEvents(events) } else { pendingEvents += events }
        case let .rails(rails):
            guard lifecycle.acceptsGameplayData, !isAuthoritative, playerID == hostID, stage == .racing else { return }
            if let onRails { onRails(rails) } else { pendingRails = rails }
        case let .ruts(ruts):
            guard lifecycle.acceptsGameplayData, !isAuthoritative, playerID == hostID, stage == .racing else { return }
            if let onRuts { onRuts(ruts) } else { pendingRuts.append(ruts) }
        case .hello:
            // The envelope decoding is the whole message: same build.
            break
        case .ready:
            guard lifecycle.acceptsNetworkMessages else { return }
            let firstHearing = readyPeers.insert(playerID).inserted
            guard lifecycle.phase == .active else { return }
            if firstHearing {
                note("HANDSHAKE: \(nameOf(playerID)) READY (\(readyPeers.count)/\(max(1, seating.count - 1)))")
                sendHandshake()
            }
            startIfEveryoneReady()
        case let .profile(seat, hull):
            // Only a seated pilot can name a car, and only their own; a
            // profile that lands before the seating plan is dropped and
            // comes round again with the next handshake.
            guard lifecycle.acceptsNetworkMessages, seating[playerID] == seat else { return }
            if hulls[seat] != hull {
                hulls[seat] = hull
                note("\((pilotNames[seat] ?? "A PILOT").uppercased()) FLIES THE \(hull.spec.name.uppercased())")
            }
        case let .ping(sentAt):
            guard lifecycle.acceptsNetworkMessages else { return }
            guard !ownPings.contains(sentAt) else {
                guard pendingPing == sentAt else { return }
                pingMilliseconds = Int((DispatchTime.now().uptimeNanoseconds - sentAt) / 1_000_000)
                pendingPing = nil
                return
            }
            sendQuietly(.ping(nanoseconds: sentAt), to: playerID, mode: .unreliable)
        }
    }

    // MARK: - GameKit delegates

    func matchmakerViewControllerWasCancelled(_ viewController: GKMatchmakerViewController) {
        note("MATCHMAKER: CANCELLED")
        closePicker(viewController)
        if lifecycle.phase == .idle { status = .idle }
    }

    func matchmakerViewController(_ viewController: GKMatchmakerViewController, didFailWithError error: Error) {
        let reason = failureReason(from: error)
        note("MATCHMAKER FAILED: \(reason.userMessage)")
        closePicker(viewController)
        status = .failed(reason: reason)
    }

    func matchmakerViewController(_ viewController: GKMatchmakerViewController, didFind match: GKMatch) {
        note("PICKER MATCH: [\(match.players.map(\.displayName).joined(separator: ", "))]")
        closePicker(viewController)
        configure(match)
    }

    /// The warm-up may only start once the picker is fully off the screen.
    private func closePicker(_ viewController: GKMatchmakerViewController) {
        viewController.matchmakerDelegate = nil
        guard viewController.presentingViewController != nil else {
            isPresentingMatchmaker = false
            return
        }
        viewController.dismiss(animated: true) { [weak self] in
            self?.isPresentingMatchmaker = false
        }
    }

    nonisolated func match(_ match: GKMatch, didReceive data: Data, fromRemotePlayer player: GKPlayer) {
        let playerID = player.gamePlayerID
        nonisolated(unsafe) let match = match
        Task { @MainActor [weak self] in
            guard let self, self.match === match else { return }
            self.receive(data, from: playerID)
        }
    }

    nonisolated func match(_ match: GKMatch, player: GKPlayer, didChange state: GKPlayerConnectionState) {
        let displayName = player.displayName
        let playerID = player.gamePlayerID
        nonisolated(unsafe) let match = match
        Task { @MainActor [weak self] in
            guard let self, self.match === match else { return }
            let word = state == .connected ? "CONNECTED" : state == .disconnected ? "DISCONNECTED" : "UNKNOWN"
            self.note("PEER \(displayName): \(word) · \(match.players.count) IN · EXPECTING \(match.expectedPlayerCount)")
            switch state {
            case .connected:
                // On the link, not merely invited: a table that collapses
                // before anyone arrives has raced nobody.
                PilotDirectory.shared.recordRaced(id: playerID)
                self.sayHello()
                if self.inviteRoster.ticket(id: playerID)?.state.isWaiting == true {
                    self.inviteRoster.answer(id: playerID, with: .accepted)
                    self.inviteNotice = .pilotJoining(name: displayName)
                }
                if self.lifecycle.phase == .configuring {
                    self.tryStartAsHost()
                } else if self.lifecycle.phase == .active, self.seating[playerID] == nil {
                    self.note("\(displayName) ARRIVED AFTER THE GRID WAS SET · NOT SEATED")
                }
            case .disconnected:
                if self.lifecycle.phase == .configuring {
                    self.readyPeers.remove(playerID)
                    if match.players.isEmpty {
                        if self.inviteRoster.isAnyoneComing {
                            // Someone else was asked and may still turn up.
                            self.note("\(displayName) LEFT · STILL HOLDING A SEAT")
                            self.waitingSince = Self.now
                            self.beginDoorWatch()
                        } else {
                            self.leaveMatch()
                            self.status = .failed(reason: .peerLeftBeforeStart(name: displayName))
                        }
                    }
                } else {
                    self.pilotLeft(playerID, name: displayName)
                }
            default:
                break
            }
        }
    }

    nonisolated func match(_ match: GKMatch, shouldReinviteDisconnectedPlayer player: GKPlayer) -> Bool {
        false
    }

    nonisolated func match(_ match: GKMatch, didFailWithError error: Error?) {
        let reason: ConnectionFailureReason = error.map { failureReason(from: $0) } ?? .matchEnded(detail: nil)
        nonisolated(unsafe) let match = match
        Task { @MainActor [weak self] in
            guard let self, self.match === match else { return }
            self.note("MATCH FAILED: \(reason.userMessage)")
            guard self.lifecycle.acceptsNetworkMessages else { return }
            self.status = .failed(reason: reason)
        }
    }

    nonisolated func player(_ player: GKPlayer, didAccept invite: GKInvite) {
        let displayName = invite.sender.displayName
        nonisolated(unsafe) let safeInvite = invite
        Task { @MainActor [weak self] in
            self?.handleInviteAccepted(senderDisplayName: displayName, invite: safeInvite)
        }
    }

    private func handleInviteAccepted(senderDisplayName: String, invite: GKInvite) {
        guard !lifecycle.acceptsGameplayData else {
            note("INVITE FROM \(senderDisplayName) IGNORED: RACE IN PROGRESS")
            inviteNotice = .inviteWhileRacing(name: senderDisplayName)
            return
        }
        note("INVITE ACCEPTED FROM \(senderDisplayName)")
        // Tear the old table down completely before arming the new join.
        // Accepting an invite while waiting on one of your own used to cancel
        // the search and drop the transport but leave the old match's
        // delegate live: its disconnect landed a moment later, flipped the
        // status to a failure, and the join below — guarded on `.matching` —
        // returned without a word. Ian was dropped on the main menu with
        // nothing said and nothing happening.
        leaveMatch()
        matchmakingGeneration += 1
        let generation = matchmakingGeneration
        role = .invitee
        inviterID = invite.sender.gamePlayerID
        inviteNotice = .joining(hostName: senderDisplayName)
        status = .matching
        GKMatchmaker.shared().match(for: invite) { [weak self] match, error in
            nonisolated(unsafe) let match = match
            let failureReason = error.map { self?.failureReason(from: $0) ?? .inviteOpenFailed }
            Task { @MainActor in
                // Only a newer intent may cancel this one. Status is not a
                // gate here: a stale failure from the table we just left must
                // not swallow a join the player asked for.
                guard let self, generation == self.matchmakingGeneration else { return }
                if let failureReason {
                    self.note("INVITE JOIN FAILED: \(failureReason.userMessage)")
                    self.status = .failed(reason: failureReason)
                    return
                }
                guard let match else {
                    self.status = .failed(reason: .inviteOpenFailed)
                    return
                }
                self.configure(match)
            }
        }
    }

    /// The Game Center app / Messages "Play together" route.
    nonisolated func player(_ player: GKPlayer, didRequestMatchWithRecipients recipientPlayers: [GKPlayer]) {
        nonisolated(unsafe) let players = recipientPlayers
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.note("SYSTEM MATCH REQUEST WITH \(players.map(\.displayName).joined(separator: ", "))")
            self.invite(players)
        }
    }

    // MARK: - Leaving

    /// Leaves whatever is going on. A failure already on screen stays there.
    func leaveMatch() {
        voidOutstandingInvites()
        saveLastMatchOpponents()
        disconnectTransport()
        handshakeTask?.cancel()
        handshakeTask = nil
        doorTask?.cancel()
        doorTask = nil
        doorSecondsRemaining = nil
        waitingSince = nil
        openRequest = nil
        inviteRoster.removeAll()
        inviterID = nil
        heartbeatTask?.cancel()
        heartbeatTask = nil
        lifecycle.reset()
        resetTable()
        role = .automatch
        pingMilliseconds = nil
        pendingPing = nil
        ownPings = []
        onSnapshot = nil
        onEvents = nil
        onRails = nil
        onRuts = nil
        if case .failed = status { return }
        status = .idle
    }

    func clearFailure() {
        if case .failed = status { status = .idle }
        inviteNotice = nil
    }

    private func disconnectTransport() {
        match?.delegate = nil
        match?.disconnect()
        match = nil
    }
}
