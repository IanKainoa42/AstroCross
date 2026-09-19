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

    private(set) var status: Status = .idle
    /// Every pilot in the plan has said `.ready`: time to go to the grid.
    private(set) var isMatchReady = false
    private(set) var isAuthoritative = false
    /// The car this board flies on the host's grid.
    private(set) var localCar = 0
    /// Game Center player ID to car, from the host.
    private(set) var seating: [String: Int] = [:]
    /// The local race setup: what every board flies when this end hosts.
    var preferredTuning = TrackTuningSnapshot.defaults
    /// The race every board flies, from the host's seating message.
    private(set) var hostTuning = TrackTuningSnapshot.defaults
    /// Recent opponents first, then Game Center friends.
    private(set) var invitees: [GKPlayer] = []
    private(set) var isLoadingInvitees = false
    /// The latest word from an invited pilot or about a dropped one.
    private(set) var inviteNotice: InviteNotice?
    private(set) var pingMilliseconds: Int?
    /// Cars whose pilot has gone, flown by a bot for the rest of the race.
    private(set) var droppedCars: Set<Int> = []
    /// Rolling on-device log of Game Center events, oldest first.
    private(set) var eventLog: [String] = []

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
    /// This board's own pick, shown at once while the host hears about it.
    private(set) var localVote: String?

    struct Pilot: Identifiable, Equatable {
        let id: String
        /// On the host's grid: also the ship's colour and hull on every board.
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
    private static let peerSilenceSeconds: TimeInterval = 5
    private static let handshakeTimeoutSeconds = 20
    private static let connectTimeoutSeconds = 30

    private var match: GKMatch?
    private var sequence: UInt64 = 0
    private let codec = WireCodec()
    private var inputBuffers: [Int: RemoteInputBuffer] = [:]
    private var liveness = PeerLivenessMonitor(silenceSeconds: OnlineMatchCoordinator.peerSilenceSeconds)
    private var snapshotGate = AuthoritativeSnapshotGate()
    private var eventGate = MonotonicSequenceGate()
    private var lifecycle = OnlineMatchLifecycle()
    private var readyPeers: Set<String> = []
    private var role: OnlineMatchRole = .automatch
    private var hostID: String?
    /// Bumped on every search, invite, join and cancel, so a completion from
    /// an earlier request cannot touch the current one.
    private var matchmakingGeneration = 0
    private var declinedInvites = 0
    private var mismatchedPeers: Set<String> = []
    /// Pilots whose packets could not be read, each said once.
    private var unreadablePeers: Set<String> = []
    private var sendFailureNoted = false
    private var heartbeatTask: Task<Void, Never>?
    private var handshakeTask: Task<Void, Never>?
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

    // MARK: - Log

    private func note(_ message: String) {
        Self.logger.info("\(message, privacy: .public)")
        eventLog.append("\(Self.clock.string(from: .now)) \(message)")
        if eventLog.count > 20 { eventLog.removeFirst(eventLog.count - 20) }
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
    /// screen instead of in a modal sheet.
    func invite(_ players: [GKPlayer]) {
        guard requireSignIn(.invite(players)) else { return }
        startMatchmaking(recipients: Array(players.prefix(OnlineSeating.maximumPilots - 1)))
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
        declinedInvites = 0
        matchmakingGeneration += 1
        inviteNotice = nil
        note("MATCHMAKER: INVITE PICKER OPEN")
        status = .matching
        if !GameCenter.shared.present(controller) {
            status = .failed(reason: .pickerUnavailable)
        }
    }

    /// Drops a search, an outstanding invite, or a table still being seated.
    func cancelMatchmaking() {
        matchmakingGeneration += 1
        GKMatchmaker.shared().cancel()
        pendingMatchmakingIntent = nil
        note("MATCHMAKING: CANCELLED BY PILOT")
        leaveMatch()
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
                    if let friendsError { self.note("FRIENDS: \(self.describe(friendsError))") }
                    var seen: Set<String> = []
                    self.invitees = ((recent ?? []) + (friends ?? []))
                        .filter { seen.insert($0.gamePlayerID).inserted }
                    self.note("INVITEES: \(self.invitees.count)")
                    self.isLoadingInvitees = false
                }
            }
        }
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
        let recipientCount = recipients?.count ?? 0
        role = recipients != nil ? .inviter : .automatch
        declinedInvites = 0
        matchmakingGeneration += 1
        let generation = matchmakingGeneration
        request.recipientResponseHandler = { [weak self] player, response in
            let name = player.displayName
            Task { @MainActor in
                guard let self, generation == self.matchmakingGeneration else { return }
                let notice = Self.inviteNotice(for: response, name: name)
                let failureReason = Self.failureReason(for: response, name: name)
                self.note("INVITE → \(name): \(Self.describe(response))")
                if let notice { self.inviteNotice = notice }
                guard response != .accepted else { return }
                self.declinedInvites += 1
                if self.declinedInvites >= recipientCount, case .matching = self.status,
                   self.match == nil || self.match?.players.isEmpty == true {
                    // Everyone asked said no: nothing to wait for.
                    GKMatchmaker.shared().cancel()
                    self.leaveMatch()
                    self.status = .failed(reason: failureReason ?? .allInvitesDeclined(lastName: name))
                } else {
                    self.tryStartAsHost()
                }
            }
        }
        inviteNotice = nil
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
                guard let self, generation == self.matchmakingGeneration, case .matching = self.status else { return }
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
        note("TABLE: [\(match.players.map(\.displayName).joined(separator: ", "))] · EXPECTING \(match.expectedPlayerCount) · \(role)")
        beginConnectWait()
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
        pendingEvents = []
        pendingRails = nil
        pendingRuts = []
        liveness.reset()
        snapshotGate.reset()
        eventGate.reset()
        lobbyTask?.cancel()
        lobbyTask = nil
        stage = .none
        lobby = OnlineLobby(race: 1)
        race = 0
        localVote = nil
        isMatchReady = false
        isAuthoritative = false
        localCar = 0
        sendFailureNoted = false
    }

    private func beginConnectWait() {
        handshakeTask?.cancel()
        let matchIdentifier = match.map(ObjectIdentifier.init)
        handshakeTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(Self.connectTimeoutSeconds))
            guard let self, !Task.isCancelled,
                  self.match.map(ObjectIdentifier.init) == matchIdentifier,
                  self.lifecycle.phase == .configuring else { return }
            self.note("CONNECT TIMED OUT")
            self.leaveMatch()
            self.status = .failed(reason: .connectTimeout)
        }
    }

    /// Once every seat that will fill has filled, the host seats the grid:
    /// itself in car zero, guests behind it by player ID, bots in the rest.
    private func tryStartAsHost() {
        guard let match, lifecycle.phase == .configuring else { return }
        guard match.expectedPlayerCount <= declinedInvites else { return }
        guard !match.players.isEmpty else {
            note("WAITING FOR A PILOT TO CONNECT")
            return
        }
        let localID = GKLocalPlayer.local.gamePlayerID
        let peerIDs = match.players.map(\.gamePlayerID)
        guard OnlineSeating.localHosts(localID: localID, peerIDs: peerIDs, role: role) else {
            note("WAITING FOR HOST TO SEAT THE GRID")
            return
        }
        seating = OnlineSeating.plan(hostID: localID, peerIDs: peerIDs)
        hostID = localID
        hostTuning = OnlineSeating.raceTuning(preferredTuning, pilots: seating.count)
        isAuthoritative = true
        startConfiguredMatch()
    }

    private func startConfiguredMatch() {
        guard lifecycle.phase == .configuring, let car = seating[GKLocalPlayer.local.gamePlayerID] else { return }
        handshakeTask?.cancel()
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

    private var allPeersReady: Bool {
        guard match != nil, lifecycle.phase == .active else { return false }
        return OnlineSeating.allPeersReady(seating: seating, localID: GKLocalPlayer.local.gamePlayerID, readyPeers: readyPeers)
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
            note("SILENT LINK: NOTHING FROM \(id) IN \(Int(Self.peerSilenceSeconds))s")
            pilotLeft(id, name: nameOf(id))
        }
    }

    private func nameOf(_ playerID: String) -> String {
        match?.players.first { $0.gamePlayerID == playerID }?.displayName ?? "PILOT"
    }

    /// Host gone: the guest's race is over. Guest gone: their car is a bot.
    private func pilotLeft(_ playerID: String, name: String) {
        guard lifecycle.acceptsGameplayData else { return }
        readyPeers.remove(playerID)
        if !isAuthoritative {
            guard playerID == hostID else { return }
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
    }

    // MARK: - Lobby

    /// The host opens the vote: once every pilot has shaken hands, and again
    /// after each race.
    func openLobby() {
        guard isAuthoritative, lifecycle.acceptsGameplayData, stage != .lobby else { return }
        lobby = OnlineLobby(race: race + 1)
        localVote = nil
        stage = .lobby
        note("LOBBY OPEN · VOTING FOR RACE \(lobby.race)")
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
        guard stage == .lobby, lifecycle.acceptsGameplayData, TrackCatalog.contains(trackID) else { return }
        localVote = trackID
        if isAuthoritative {
            lobby.votes[GKLocalPlayer.local.gamePlayerID] = trackID
            send(.lobby(lobby), mode: .reliable)
        } else {
            send(.vote(trackID: trackID), mode: .reliable)
        }
    }

    /// The host ends the vote: the winning track, the host's own laps and
    /// field, to every board.
    func startRace() {
        guard isAuthoritative, stage == .lobby, lifecycle.acceptsGameplayData else { return }
        lobbyTask?.cancel()
        lobbyTask = nil
        var setup = preferredTuning
        setup.trackID = lobby.winner(fallback: preferredTuning.trackID, roll: Int.random(in: 0 ..< 1_000_000))
        hostTuning = OnlineSeating.raceTuning(setup, pilots: seating.count)
        note("GO · RACE \(lobby.race) · \(hostTuning.trackID.uppercased()) · \(lobby.votes.count) VOTES")
        send(.go(race: lobby.race, tuning: hostTuning), mode: .reliable)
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
            if let playerID {
                guard let player = match.players.first(where: { $0.gamePlayerID == playerID }) else { return }
                try match.send(data, to: [player], dataMode: mode)
            } else {
                guard !match.players.isEmpty else { return }
                try match.sendData(toAllPlayers: data, with: mode)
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
        let envelope: WireEnvelope
        do {
            envelope = try codec.decode(data)
        } catch WireProtocolError.unsupportedVersion(let version) {
            if mismatchedPeers.insert(playerID).inserted {
                let name = nameOf(playerID)
                note("WIRE MISMATCH: \(name) ON WIRE \(version), WE ARE \(WireEnvelope.currentVersion)")
                inviteNotice = .wireMismatch(name: name)
                if lifecycle.phase == .configuring || !isMatchReady {
                    leaveMatch()
                    status = .failed(reason: .wireMismatch(peerName: name, peerVersion: version, localVersion: WireEnvelope.currentVersion))
                }
            }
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
                  let car = seating[playerID], !droppedCars.contains(car), TrackCatalog.contains(trackID) else { return }
            lobby.votes[playerID] = trackID
            send(.lobby(lobby), mode: .reliable)
        case let .lobby(update):
            guard lifecycle.acceptsGameplayData, !isAuthoritative, playerID == hostID, update.race > race else { return }
            if stage != .lobby || lobby.race != update.race {
                localVote = nil
                note("LOBBY · VOTING FOR RACE \(update.race)")
            }
            lobby = update
            stage = .lobby
        case let .go(number, tuning):
            guard lifecycle.acceptsGameplayData, !isAuthoritative, playerID == hostID, number > race else { return }
            hostTuning = tuning
            note("GO · RACE \(number) · \(tuning.trackID.uppercased())")
            beginRace(number)
        case let .seating(plan, tuning):
            guard lifecycle.phase == .configuring, plan[GKLocalPlayer.local.gamePlayerID] != nil else { return }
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
        case .ready:
            guard lifecycle.acceptsNetworkMessages else { return }
            let firstHearing = readyPeers.insert(playerID).inserted
            guard lifecycle.phase == .active else { return }
            if firstHearing {
                note("HANDSHAKE: \(nameOf(playerID)) READY (\(readyPeers.count)/\(max(1, seating.count - 1)))")
                sendHandshake()
            }
            guard allPeersReady else { return }
            if !isMatchReady {
                isMatchReady = true
                if isAuthoritative { openLobby() }
            }
            if status != .connected, droppedCars.isEmpty { status = .connected }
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
        viewController.dismiss(animated: true)
        if lifecycle.phase == .idle { status = .idle }
    }

    func matchmakerViewController(_ viewController: GKMatchmakerViewController, didFailWithError error: Error) {
        let reason = failureReason(from: error)
        note("MATCHMAKER FAILED: \(reason.userMessage)")
        viewController.dismiss(animated: true)
        status = .failed(reason: reason)
    }

    func matchmakerViewController(_ viewController: GKMatchmakerViewController, didFind match: GKMatch) {
        note("PICKER MATCH: [\(match.players.map(\.displayName).joined(separator: ", "))]")
        viewController.dismiss(animated: true)
        configure(match)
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
                if self.lifecycle.phase == .configuring {
                    self.tryStartAsHost()
                } else if self.lifecycle.phase == .active, self.seating[playerID] == nil {
                    self.note("\(displayName) ARRIVED AFTER THE GRID WAS SET · NOT SEATED")
                }
            case .disconnected:
                if self.lifecycle.phase == .configuring {
                    self.readyPeers.remove(playerID)
                    if match.players.isEmpty {
                        self.leaveMatch()
                        self.status = .failed(reason: .peerLeftBeforeStart(name: displayName))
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
        matchmakingGeneration += 1
        let generation = matchmakingGeneration
        GKMatchmaker.shared().cancel()
        if match != nil { disconnectTransport() }
        lifecycle.reset()
        role = .invitee
        declinedInvites = 0
        inviteNotice = .joining(hostName: senderDisplayName)
        status = .matching
        GKMatchmaker.shared().match(for: invite) { [weak self] match, error in
            nonisolated(unsafe) let match = match
            let failureReason = error.map { self?.failureReason(from: $0) ?? .inviteOpenFailed }
            Task { @MainActor in
                guard let self, generation == self.matchmakingGeneration, case .matching = self.status else { return }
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
        disconnectTransport()
        handshakeTask?.cancel()
        handshakeTask = nil
        heartbeatTask?.cancel()
        heartbeatTask = nil
        lifecycle.reset()
        resetTable()
        role = .automatch
        declinedInvites = 0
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
