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
    /// Bytes on the wire this race, both ways, read by `TrackSession`'s
    /// meter. Reset with each race.
    private(set) var meter = LinkMeter()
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
            if let onRails, !pendingRails.isEmpty {
                let rails = pendingRails
                pendingRails = []
                rails.forEach(onRails)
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
    /// Each is the dents since the one before, so none can be dropped.
    private var pendingRails: [RailSnapshot] = []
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
    /// A heartbeat that wakes this long after the last one means this board
    /// was not running (suspended, or its main thread stalled behind a
    /// notification), not that anyone else went quiet.
    private static let localStallSeconds: TimeInterval = 2.5
    /// How long a mid-race `.disconnected` from GameKit is given to take
    /// itself back (a `.connected`, the pilot still listed, or packets still
    /// arriving) before the pilot is called gone. A notification banner, a
    /// radio hiccup or a Game Center blip reports a peer gone for a moment.
    private static let disconnectGraceSeconds: TimeInterval = 4
    /// Packets this recent mean a pilot is still on the link.
    private static let recentlyHeardSeconds: TimeInterval = 2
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
    /// Pilots GameKit called disconnected mid-race, each with the grace
    /// timer that decides whether that was real.
    private var pendingDisconnects: [String: Task<Void, Never>] = [:]
    private var snapshotGate = AuthoritativeSnapshotGate()
    private var eventGate = MonotonicSequenceGate()
    private var lifecycle = OnlineMatchLifecycle()
    private var readyPeers: Set<String> = []
    private var role: OnlineMatchRole = .automatch
    private var hostID: String?
    /// Bumped on every search, invite, join and cancel, so a completion from
    /// an earlier request cannot touch the current one.
    private var matchmakingGeneration = 0
    /// The host of the last table this phone left as a guest, so the garage
    /// can offer the way back in while that race is still running.
    private(set) var lastHost: (id: String, name: String)?
    private var doorTask: Task<Void, Never>?
    /// Runs from an accepted invite until the other phone is on the link.
    private var acceptedConnectTask: Task<Void, Never>?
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
    /// Host only: pilots who came onto the table mid-race, seated at the
    /// next vote.
    private var arrivals: Set<String> = []
    /// Host only: pilots seated after the grid was set, by when, until they
    /// shake hands. Their seating is said again every second meanwhile.
    private var lateSeats: [String: TimeInterval] = [:]
    /// Said once per table: this phone joined a race already running.
    private var toldJoinsNextRace = false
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

    /// Once a frame from the race: closes a window of the meter now and
    /// then and puts its line in the log, so a pilot's sent log says what
    /// the link was doing, not just that it broke.
    func meterFrame(at now: TimeInterval, work: TimeInterval) {
        if let report = meter.frame(at: now, work: work) {
            note(report.line(role: isAuthoritative ? "HOST" : "GUEST"))
        }
    }

    func meterSnapshot(at now: TimeInterval) { meter.snapshot(at: now) }
    /// Back in the foreground after `seconds` away: said in the log, and
    /// kept out of the frame figures.
    func meterResumed(afterInactive seconds: TimeInterval) {
        note("INACTIVE \(String(format: "%.1f", seconds)) S")
        meter.resumed()
    }
    func meterCorrected(by distance: Double, snapped: Bool) { meter.corrected(by: distance, snapped: snapped) }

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
    /// screen instead of in a modal sheet. With a table already open — still
    /// seating, or already racing — the pilot is added to that table rather
    /// than being told to cancel and start over.
    func invite(_ players: [GKPlayer]) {
        guard requireSignIn(.invite(players)) else { return }
        guard !players.isEmpty else { return }
        ask(players)
    }

    /// Asks a pilot again without disturbing anyone already at the table.
    func resendInvite(to player: GKPlayer) {
        guard requireSignIn(.invite([player])) else { return }
        note("RE-INVITING \(player.displayName)")
        inviteNotice = .inviteResent(name: player.displayName)
        ask([player])
    }

    private func ask(_ players: [GKPlayer]) {
        if match != nil, lifecycle.acceptsNetworkMessages {
            addToOpenTable(players)
        } else if let pending = recipientsStillAsked {
            // Nobody has accepted yet, so there is no match to add to: Game
            // Center's `findMatch` only calls back once someone says yes. A
            // second invite used to start a fresh search and silently drop
            // the first pilot. Ask everyone again, together, in one search.
            let fresh = players.filter { player in !pending.contains { $0.gamePlayerID == player.gamePlayerID } }
            let everyone = Array((pending + fresh).prefix(OnlineSeating.maximumPilots - 1))
            note("ADDING \(fresh.map(\.displayName).joined(separator: ", ")) · RE-ASKING \(everyone.count) TOGETHER")
            GKMatchmaker.shared().cancel()
            startMatchmaking(recipients: everyone)
        } else {
            startMatchmaking(recipients: Array(players.prefix(OnlineSeating.maximumPilots - 1)))
        }
    }

    /// The pilots this phone's search is still waiting on, while no table
    /// exists yet. Nil when there is no invite search out.
    private var recipientsStillAsked: [GKPlayer]? {
        guard match == nil, role == .inviter, case .matching = status,
              let asked = openRequest?.recipients else { return nil }
        let waiting = Set(inviteRoster.waiting.map(\.id))
        return asked.filter { waiting.contains($0.gamePlayerID) }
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
        guard let match else {
            startMatchmaking(recipients: players)
            return
        }
        for player in players {
            inviteRoster.invite(id: player.gamePlayerID, name: player.displayName, at: Self.now)
        }
        // A fresh request every time: a guest pulling a pilot in never built
        // one, and the old one's answers belong to its own recipients.
        let request = GKMatchRequest()
        request.minPlayers = 2
        request.maxPlayers = OnlineSeating.maximumPilots
        request.inviteMessage = Self.inviteMessage
        request.recipients = players
        request.recipientResponseHandler = responseHandler(generation: matchmakingGeneration)
        openRequest = request
        note("ADDING TO TABLE: \(players.map(\.displayName).joined(separator: ", "))")
        inviteNotice = .inviteSent(name: players.map(\.displayName).joined(separator: ", "))
        // A table already racing keeps racing: no FINDING PILOT, no door
        // clock. The host seats whoever arrives at the next vote.
        if lifecycle.phase == .configuring {
            status = .matching
            beginDoorWatch()
        }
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

    /// On a table already racing: whether a pilot can still be pulled in —
    /// a seat nobody holds, one whose pilot left, or their own old car.
    func hasRoom(for pilotID: String) -> Bool {
        guard match != nil, lifecycle.phase == .active else { return false }
        return OnlineSeating.lateSeat(for: pilotID, seating: seating, dropped: droppedCars) != nil
    }

    /// Whether this phone sits at a table that is racing.
    var isAtRacingTable: Bool { match != nil && lifecycle.phase == .active }

    /// Whether this pilot already flies a car at this table.
    func isFlyingHere(_ pilotID: String) -> Bool {
        guard isAtRacingTable, let car = seating[pilotID] else { return false }
        return !droppedCars.contains(car)
    }

    /// Seats a racing table can still hand out; a full grid when not racing.
    var seatsFree: Int {
        guard isAtRacingTable else { return OnlineSeating.maximumPilots - 1 }
        let flying = seating.values.filter { !droppedCars.contains($0) }.count
        return max(0, OnlineSeating.maximumPilots - flying)
    }

    /// Whether this phone holds a match at all, racing or still forming.
    var isInMatch: Bool { match != nil }

    /// A JOIN ask is out: said here, where the garage shows it, since the
    /// live invite only arrives once the racing pilot's board pulls them in.
    func askedToJoin(_ name: String) {
        note("ASKED \(name) TO PULL US IN")
        inviteNotice = .askedToJoin(name: name)
    }

    /// A JOIN ask that never became a seat: turned away, or left unanswered.
    func joinAskEnded(_ name: String, refused: Bool) {
        note(refused ? "\(name) TURNED DOWN OUR JOIN" : "\(name) NEVER PULLED US IN")
        inviteNotice = refused ? .joinRefused(name: name) : .joinUnanswered(name: name)
    }

    func forgetLastHost() { lastHost = nil }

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
        request.inviteMessage = Self.inviteMessage
        request.recipients = recipients
        role = recipients != nil ? .inviter : .automatch
        inviteRoster.removeAll()
        for player in recipients ?? [] {
            inviteRoster.invite(id: player.gamePlayerID, name: player.displayName, at: Self.now)
        }
        openRequest = request
        matchmakingGeneration += 1
        let generation = matchmakingGeneration
        request.recipientResponseHandler = responseHandler(generation: generation)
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

    private static let inviteMessage = "Race me in AstroCross"

    private func responseHandler(generation: Int) -> (GKPlayer, GKInviteRecipientResponse) -> Void {
        { [weak self] player, response in
            let name = player.displayName
            let playerID = player.gamePlayerID
            Task { @MainActor in
                guard let self, generation == self.matchmakingGeneration else { return }
                self.note("INVITE → \(name): \(Self.describe(response))")
                self.inviteRoster.answer(id: playerID, with: Self.inviteState(for: response))
                if let notice = Self.inviteNotice(for: response, name: name) { self.inviteNotice = notice }
                guard response != .accepted else {
                    self.watchAcceptedConnect(to: name)
                    return
                }
                // A pilot who has not answered yet is not a pilot who said no:
                // the table keeps their seat until the door closes or Ian
                // withdraws it. Only a real no ends the search.
                self.closeDoorIfSpent()
                if case .matching = self.status { self.tryStartAsHost() }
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
        pendingRails = []
        pendingRuts = []
        liveness.reset()
        stalledPeers = []
        for pending in pendingDisconnects.values { pending.cancel() }
        pendingDisconnects = [:]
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
        arrivals = []
        lateSeats = [:]
        toldJoinsNextRace = false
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

    /// An accepted invite connects in seconds. One that has not after
    /// `acceptedConnectSeconds` never will — a VPN, or Game Center holding a
    /// dead match — and both phones used to sit on JOINING for minutes
    /// with nothing said (10-03). Say who we are waiting on, then fail with
    /// what fixed it.
    private func watchAcceptedConnect(to name: String) {
        acceptedConnectTask?.cancel()
        let generation = matchmakingGeneration
        let since = Self.now
        inviteNotice = .connecting(name: name)
        acceptedConnectTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self, generation == self.matchmakingGeneration,
                      case .matching = self.status else { return }
                if !(self.match?.players.isEmpty ?? true) {
                    if self.inviteNotice == .connecting(name: name) {
                        self.inviteNotice = self.role == .invitee ? .joining(hostName: name) : .pilotJoining(name: name)
                    }
                    return
                }
                let waited = Int(Self.now - since)
                if waited >= OnlineTimeouts.acceptedConnectSeconds {
                    self.note("ACCEPTED BUT \(name) NEVER CONNECTED AFTER \(waited)s")
                    self.leaveMatch()
                    self.status = .failed(reason: .acceptedNeverConnected(name: name))
                    return
                }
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
        if lastHost?.id == hostID { lastHost = nil }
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
            var lastBeat = Self.now
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self, !Task.isCancelled, self.match != nil else { return }
                let beat = Self.now
                let gap = beat - lastBeat
                lastBeat = beat
                self.sendPing()
                if gap > Self.localStallSeconds {
                    // This board was the one not running: its own gap is not
                    // the peers' silence, and their packets from that gap are
                    // still queued behind this wake-up. Re-seed the clock
                    // instead of calling them gone.
                    self.note("LOCAL STALL \(String(format: "%.1f", gap))s · SILENCE CLOCK RESET")
                    self.liveness.begin(peers: self.seating.keys.filter { $0 != GKLocalPlayer.local.gamePlayerID }, at: beat)
                } else {
                    self.checkPeerLiveness()
                }
                self.chaseLateSeats()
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
        arrivals.remove(playerID)
        lateSeats[playerID] = nil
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
        let onLink = Set(match?.players.map(\.gamePlayerID) ?? [])
        for id in arrivals.sorted() where onLink.contains(id) { seatLate(id, name: nameOf(id)) }
        arrivals = []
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

    // MARK: - Late arrivals

    /// Host only: a pilot came onto a table whose grid is already set — a
    /// newcomer someone added, or a pilot who left and was pulled back in.
    /// In the vote they are seated now; mid-race, at the next vote, so no
    /// grid changes under a race being flown.
    private func admit(_ playerID: String, name: String) {
        guard isAuthoritative, lifecycle.phase == .active, !mismatchedPeers.contains(playerID) else { return }
        if let car = seating[playerID], !droppedCars.contains(car) { return }
        guard stage == .lobby else {
            if arrivals.insert(playerID).inserted {
                note("\(name) ARRIVED MID-RACE · SEATED AT THE NEXT VOTE")
                inviteNotice = .pilotSeatedLate(name: name, nextRace: true)
            }
            return
        }
        guard seatLate(playerID, name: name) else { return }
        lobby.series = series
        send(.lobby(lobby), mode: .reliable)
        // A fresh count, so the newcomer has the whole vote to shake hands
        // and pick a track rather than landing with two seconds left.
        beginLobbyClock()
    }

    /// Puts a late pilot in a car and tells the table. Their old car if they
    /// had one; the series table grows when the field does.
    @discardableResult
    private func seatLate(_ playerID: String, name: String) -> Bool {
        guard let plan = OnlineSeating.lateSeat(for: playerID, seating: seating, dropped: droppedCars),
              let car = plan[playerID] else {
            note("TABLE FULL · \(name) NOT SEATED")
            inviteNotice = .tableFull(name: name)
            return false
        }
        let returning = seating[playerID] == car
        seating = plan
        droppedCars.remove(car)
        readyPeers.remove(playerID)
        inputBuffers[car] = nil
        if !returning { hulls[car] = nil }
        liveness.heard(playerID, at: Self.now)
        lateSeats[playerID] = Self.now
        let cars = OnlineSeating.raceTuning(preferredTuning, pilots: seating.count).rivalCount + 1
        if series.cars < cars { series.cars = cars }
        note("\(name) \(returning ? "BACK" : "SEATED LATE") IN CAR \(car) · \(seatedPilotIDs.count) PILOTS")
        inviteNotice = returning ? .pilotBack(name: name) : .pilotSeatedLate(name: name, nextRace: false)
        if status == .failed(reason: .everyoneLeft) { status = .connected }
        send(.seating(plan: seating, tuning: hostTuning), mode: .reliable)
        return true
    }

    /// Once a second on the host: say the seating again to anyone seated
    /// late who has not shaken hands (GameKit drops what lands before their
    /// delegate is up), and hand the car to a bot if they never do. Never
    /// the handshake timeout — that one ends the whole table.
    private func chaseLateSeats() {
        guard isAuthoritative, !lateSeats.isEmpty else { return }
        let now = Self.now
        var chasing = false
        for (id, since) in lateSeats {
            guard !readyPeers.contains(id), let car = seating[id], !droppedCars.contains(car) else {
                lateSeats[id] = nil
                continue
            }
            if now - since >= TimeInterval(Self.handshakeTimeoutSeconds) {
                lateSeats[id] = nil
                droppedCars.insert(car)
                let name = nameOf(id)
                note("\(name) NEVER SHOOK HANDS · CAR \(car) TO A BOT")
                inviteNotice = .lateJoinFailed(name: name)
                continue
            }
            chasing = true
        }
        if chasing { send(.seating(plan: seating, tuning: hostTuning), mode: .reliable) }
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
        pendingRails = []
        pendingRuts = []
        // The last race's session is gone; the next one hooks itself on start.
        onSnapshot = nil
        onEvents = nil
        onRails = nil
        onRuts = nil
        localVote = nil
        meter = LinkMeter()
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
            meter.sent(bytes: data.count, reliable: mode == .reliable)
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
            meter.sent(bytes: data.count, reliable: transport == .reliable)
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
        meter.received(bytes: data.count)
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
        if lifecycle.phase == .configuring, role == .invitee, !toldJoinsNextRace, case .snapshot = envelope.payload {
            // Someone on this table is already flying a race: the host seats
            // this phone at the next vote, and the warm-up fills the wait.
            toldJoinsNextRace = true
            note("RACE ALREADY ON · SEATED AT THE NEXT VOTE")
            inviteNotice = .joinsNextRace(hostName: nameOf(playerID))
        }
        switch envelope.payload {
        case let .input(seat, raceNumber, value):
            guard lifecycle.acceptsGameplayData, isAuthoritative, stage == .racing, raceNumber == race,
                  seat != 0, seating[playerID] == seat else { return }
            guard reclaimIfBack(playerID, car: seat) else { return }
            var buffer = inputBuffers[seat] ?? RemoteInputBuffer()
            if buffer.accept(value, at: Self.now) { inputBuffers[seat] = buffer }
        case let .vote(trackID):
            guard lifecycle.acceptsGameplayData, isAuthoritative, stage == .lobby,
                  let car = seating[playerID], reclaimIfBack(playerID, car: car),
                  TrackCatalog.racesOnline(trackID) else { return }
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
            let localID = GKLocalPlayer.local.gamePlayerID
            let onLink = Set(match?.players.map(\.gamePlayerID) ?? [])
            if lifecycle.phase == .active {
                // The host seated somebody late. Same car for this board, or
                // it is not this table's plan.
                // A pilot coming back keeps their car, so the plan can be
                // unchanged while who is flying it is not.
                guard !isAuthoritative, playerID == hostID, plan[localID] == localCar else { return }
                let flying = droppedCars
                for (id, car) in plan where id != localID && id != playerID {
                    if onLink.contains(id) { droppedCars.remove(car) } else { droppedCars.insert(car) }
                }
                if plan != seating || flying != droppedCars {
                    note("TABLE NOW \(plan.count) SEATS · \(plan.count - droppedCars.count) PILOTS")
                }
                seating = plan
                return
            }
            guard lifecycle.phase == .configuring, plan[localID] != nil,
                  !refuses(tuning, from: playerID) else { return }
            seating = plan
            hostID = playerID
            hostTuning = tuning
            isAuthoritative = false
            // Joining late: a seat whose pilot has already left is a bot, not
            // somebody to wait on, or this board's handshake never finishes.
            for (id, car) in plan where id != localID && id != playerID && !onLink.contains(id) {
                droppedCars.insert(car)
            }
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
            if let onRails { onRails(rails) } else { pendingRails.append(rails) }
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
            // A guest seated before this board could see them is flying after
            // all. The host decides its own bots.
            if !isAuthoritative, let car = seating[playerID], car != 0 { droppedCars.remove(car) }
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

    /// Host only. A pilot whose car went to a bot but who is still flying
    /// it -- inputs for this race, a vote in this lobby, both of which only a
    /// board seated at this table sends -- and whom GameKit lists again gets
    /// the car back with no re-invite. False when the packet should be
    /// dropped: the car is a bot and its pilot is not on the link.
    private func reclaimIfBack(_ playerID: String, car: Int) -> Bool {
        guard droppedCars.contains(car) else { return true }
        guard match?.players.contains(where: { $0.gamePlayerID == playerID }) == true else { return false }
        droppedCars.remove(car)
        let name = nameOf(playerID)
        note("\(name) BACK · CAR \(car)")
        inviteNotice = .pilotBack(name: name)
        if case .failed = status { status = .connected }
        return true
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
                if let pending = self.pendingDisconnects.removeValue(forKey: playerID) {
                    pending.cancel()
                    self.note("\(displayName) BACK WITHIN GRACE · NOTHING DROPPED")
                }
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
                } else if self.lifecycle.phase == .active {
                    if self.isAuthoritative {
                        self.admit(playerID, name: displayName)
                    } else if self.seating[playerID] == nil {
                        self.note("\(displayName) ARRIVED · THE HOST SEATS THEM")
                    }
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
                    self.disconnectedMidRace(playerID, name: displayName)
                }
            default:
                break
            }
        }
    }

    /// GameKit's mid-race `.disconnected` is not proof the pilot left: a
    /// notification on either phone can report a peer gone for a moment.
    /// Acting on it at once tore a guest's race down ("HOST LEFT · RACE
    /// OVER", transport gone, no way back) and handed a guest's car to a
    /// bot. Give it a grace first, and only call the pilot gone if they are
    /// off GameKit's list and silent when it runs out.
    private func disconnectedMidRace(_ playerID: String, name: String) {
        guard lifecycle.acceptsGameplayData, pendingDisconnects[playerID] == nil else { return }
        let watched = playerID == hostID || (seating[playerID].map { !droppedCars.contains($0) } ?? false)
        guard watched else {
            pilotLeft(playerID, name: name)
            return
        }
        note("GAMEKIT: \(name) DISCONNECTED · \(Int(Self.disconnectGraceSeconds))s GRACE")
        let matchIdentifier = match.map(ObjectIdentifier.init)
        pendingDisconnects[playerID] = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(Self.disconnectGraceSeconds))
            guard let self, !Task.isCancelled, self.pendingDisconnects[playerID] != nil,
                  self.match.map(ObjectIdentifier.init) == matchIdentifier else { return }
            self.pendingDisconnects[playerID] = nil
            guard self.lifecycle.acceptsGameplayData else { return }
            let stillListed = self.match?.players.contains { $0.gamePlayerID == playerID } ?? false
            let heard = self.liveness.heard(within: Self.recentlyHeardSeconds, at: Self.now).contains(playerID)
            if stillListed || heard {
                self.note("\(name) STILL ON THE LINK · DISCONNECT IGNORED")
                return
            }
            self.pilotLeft(playerID, name: name)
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
        status = .matching
        watchAcceptedConnect(to: senderDisplayName)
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
        if !isAuthoritative, lifecycle.phase == .active, let hostID {
            lastHost = (hostID, nameOf(hostID))
        }
        voidOutstandingInvites()
        saveLastMatchOpponents()
        disconnectTransport()
        handshakeTask?.cancel()
        handshakeTask = nil
        doorTask?.cancel()
        doorTask = nil
        acceptedConnectTask?.cancel()
        acceptedConnectTask = nil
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
