import CloudKit
@preconcurrency import GameKit
import Observation
import WARBLECore
import os

/// The lobby's link to CloudKit: publishes this pilot's presence and reads
/// everyone else's, and keeps the standing invites that outlive a session.
///
/// Everything lives in the public database and every record is written only
/// by the pilot who created it: one `Pilot` per player, one `StandingInvite`
/// written by the host, one `StandingInviteReply` written by the guest.
/// Nothing is ever edited by two players, so there are no shared writes to
/// fight over; the book is rebuilt from the records on every read.
///
/// Game Center answers "who are my friends". Only this answers "who has the
/// app open right now", which is the difference between inviting into the
/// dark and inviting somebody who is standing on the grid.
@MainActor
@Observable
final class LobbyService {
    enum Availability: Equatable {
        case checking
        /// iCloud account present: this pilot shows up in the lobby.
        case live
        /// Lobby readable, but nothing can be published.
        case readOnly(String)
        case offline(String)

        var label: String {
            switch self {
            case .checking: "CHECKING ICLOUD…"
            case .live: "LOBBY LIVE"
            case let .readOnly(reason), let .offline(reason): reason.uppercased()
            }
        }
    }

    /// One per app, like `OnlineMatchCoordinator`: the heartbeat and the
    /// invite book have to outlive any screen that shows them.
    static let shared = LobbyService()

    static let containerIdentifier = "iCloud.com.ianrichardson.ASTRORACER"
    static let heartbeatSeconds = 30
    static let pollSeconds = 6

    private(set) var availability: Availability = .checking
    private(set) var snapshot = LobbySnapshot()
    private(set) var friends: Set<String> = []
    /// The `GKPlayer` objects Game Center has already handed us (friends and
    /// recent opponents), keyed by gamePlayerID. Inviting one of these skips
    /// the identifier lookup, which returns nothing for some accounts.
    private var knownPlayers: [String: GKPlayer] = [:]
    private(set) var isRefreshing = false
    private(set) var lastRefresh: Date?
    /// The last thing that went wrong, shown in the lobby. Nil when all is well.
    private(set) var notice: String?
    /// Rolling log of lobby events, oldest first, for the diagnostics panel.
    private(set) var eventLog: [String] = []

    private(set) var activity: PilotActivity = .idle
    /// Set by the app from the player's car colour; published with the heartbeat.
    var localCar = 0

    /// Every standing invite either end of this pilot can see, rebuilt on
    /// each refresh. Empty when the lobby is unreachable, which reads as
    /// "no invites" rather than a stuck spinner.
    private(set) var inviteBook = StandingInviteBook()
    /// Standing invites this pilot has answered on this device, keyed by
    /// invite id to the `createdAt` of the ask they answered. A reply that
    /// has not round-tripped through CloudKit yet still clears that row. A
    /// newer ask shares the record name, so the stamp is what lets it show
    /// up again instead of looking already answered for the rest of the session.
    private var answeredLocally: [String: Date] = [:]

    private var presenceRecord: CKRecord?

    /// CloudKit is resolved on first use, never at construction.
    ///
    /// `CKContainer(identifier:)` traps the process when the signed app has no
    /// entitlement for that container. The garage calls `refresh()` as soon as
    /// the window opens, so that initializer has to be skipped when the
    /// signature does not carry the container — a store profile without iCloud
    /// used to take the whole app down on open.
    ///
    /// Ignored by observation: nothing renders it, and the accessor below
    /// assigns it from a getter SwiftUI may call mid-update.
    @ObservationIgnored private var resolvedContainer: CKContainer?

    private var container: CKContainer? {
        if let resolvedContainer { return resolvedContainer }
        guard Self.signatureIncludesCloudKit else { return nil }
        let made = CKContainer(identifier: Self.containerIdentifier)
        resolvedContainer = made
        return made
    }

    /// The code signature embeds the entitlements plist in the executable.
    /// When distribution signing drops iCloud, the container identifier is
    /// absent from that blob and `CKContainer(identifier:)` must not run.
    private static let signatureIncludesCloudKit: Bool = {
        guard let url = Bundle.main.executableURL,
              let bytes = try? Data(contentsOf: url, options: .mappedIfSafe) else { return false }
        return ExecutableEntitlements.contains(
            key: "com.apple.developer.icloud-container-identifiers",
            value: containerIdentifier,
            in: bytes
        )
    }()

    private var database: CKDatabase? { container?.publicCloudDatabase }
    private var heartbeatTask: Task<Void, Never>?
    private var isStarted = false

    private static let logger = Logger(subsystem: "com.ianrichardson.ASTRORACER", category: "Lobby")
    private static let clock: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()

    var localID: String? {
        GKLocalPlayer.local.isAuthenticated ? GKLocalPlayer.local.gamePlayerID : nil
    }

    var localName: String { GKLocalPlayer.local.displayName }
    var canPublish: Bool { availability == .live && localID != nil }

    // MARK: - Lifecycle

    /// Call once Game Center is signed in and again whenever the app comes to
    /// the foreground. Checks iCloud and starts the heartbeat.
    func start() {
        guard localID != nil else { return }
        if !isStarted {
            isStarted = true
            note("LOBBY: START AS \(localName)")
        }
        Task { await checkAccount() }
        loadFriends()
        beginHeartbeat()
    }

    /// The app is leaving the foreground. The presence simply goes stale.
    func stop() {
        heartbeatTask?.cancel()
        heartbeatTask = nil
    }

    func setActivity(_ activity: PilotActivity) {
        guard self.activity != activity else { return }
        self.activity = activity
        Task { await publishPresence() }
    }

    private func checkAccount() async {
        guard let container else {
            if case .offline = availability { return }
            note("ICLOUD: NO ENTITLEMENT")
            availability = .offline("Lobby unavailable in this build")
            return
        }
        do {
            let status = try await container.accountStatus()
            switch status {
            case .available:
                if availability != .live { note("ICLOUD: AVAILABLE") }
                availability = .live
            case .noAccount:
                availability = .readOnly("Sign in to iCloud to appear in the lobby")
            case .restricted:
                availability = .readOnly("iCloud restricted · lobby is read-only")
            case .temporarilyUnavailable:
                availability = .readOnly("iCloud waking up · lobby is read-only")
            case .couldNotDetermine:
                availability = .readOnly("iCloud status unknown · lobby is read-only")
            @unknown default:
                availability = .readOnly("iCloud status unknown · lobby is read-only")
            }
        } catch {
            let detail = describe(error)
            note("ICLOUD: \(detail)")
            availability = .offline(playerFacing(error))
        }
    }

    private func beginHeartbeat() {
        heartbeatTask?.cancel()
        heartbeatTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.publishPresence()
                try? await Task.sleep(for: .seconds(Self.heartbeatSeconds))
            }
        }
    }

    private func loadFriends(completion: (@MainActor () -> Void)? = nil) {
        GKLocalPlayer.local.loadFriends { [weak self] players, error in
            nonisolated(unsafe) let players = players
            let failure = error.map { $0 as NSError }
            Task { @MainActor in
                guard let self else { return }
                if let failure { self.note("FRIENDS: \(self.describe(failure))") }
                let friends = players ?? []
                self.friends = Set(friends.map(\.gamePlayerID))
                for player in friends { self.knownPlayers[player.gamePlayerID] = player }
                self.note("FRIENDS: \(friends.count) KNOWN")
                completion?()
            }
        }
        GKLocalPlayer.local.loadRecentPlayers { [weak self] players, _ in
            nonisolated(unsafe) let players = players
            Task { @MainActor in
                guard let self else { return }
                for player in players ?? [] { self.knownPlayers[player.gamePlayerID] = player }
            }
        }
    }

    // MARK: - Reading the lobby

    /// Keeps the lobby fresh while a screen is showing it.
    func observe() async {
        while !Task.isCancelled {
            await refresh()
            try? await Task.sleep(for: .seconds(Self.pollSeconds))
        }
    }

    func refresh() async {
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        // A pilot who never signed in to Game Center still gets an iCloud
        // verdict instead of a spinner that never lands.
        if availability == .checking { await checkAccount() }
        guard container != nil else { return }
        let now = Date.now
        do {
            // Read a week of pilot records so any pilot who has launched a newer
            // build surfaces an update notice even after their live heartbeat ages out.
            async let pilots = records(ofType: Records.pilot, since: now.addingTimeInterval(-7 * 86_400))
            // A standing invite outlives a heartbeat by a day, so its window
            // is its own lifetime plus a margin — read it any narrower and
            // yesterday's ask, which is the entire point of the feature, is
            // invisible.
            let inviteWindow = now.addingTimeInterval(-(StandingInviteBook.lifetime + 3600))
            async let invites = records(ofType: Records.standingInvite, since: inviteWindow)
            async let inviteReplies = records(ofType: Records.inviteReply, since: inviteWindow)
            let book = StandingInviteBook(
                invites: try await invites.compactMap(Records.standingInvite(from:)),
                replies: try await inviteReplies.compactMap(Records.inviteReply(from:))
            )
            // Only from the second poll on: on the first, every waiting ask
            // is "new", and a pilot opening the lobby would get a burst of
            // INVITE WAITING lines for invites that arrived yesterday.
            if lastRefresh != nil { noteInviteChanges(from: inviteBook, to: book, at: now) }
            inviteBook = book
            settleJoinAsks(at: now)
            let decodedPilots = try await pilots.compactMap(Records.pilot(from:))
            AppUpdateChecker.shared.noteLobbyBuilds(decodedPilots.compactMap(\.build))
            let recentCutoff = now.addingTimeInterval(-LobbySnapshot.staleAfter * 2)
            snapshot = LobbySnapshot(pilots: decodedPilots.filter { $0.updatedAt > recentCutoff })
            lastRefresh = now
            notice = nil
        } catch {
            let detail = describe(error)
            note("REFRESH FAILED: \(detail)")
            notice = playerFacing(error)
            if availability == .checking { availability = .offline(playerFacing(error)) }
        }
    }

    private func records(ofType type: String, since: Date) async throws -> [CKRecord] {
        let query = CKQuery(recordType: type, predicate: NSPredicate(format: "%K > %@", Records.updatedAt, since as NSDate))
        var found: [CKRecord] = []
        var results: [(CKRecord.ID, Result<CKRecord, Error>)]
        var cursor: CKQueryOperation.Cursor?
        guard let database else { return [] }
        do {
            (results, cursor) = try await database.records(matching: query, resultsLimit: 200)
        } catch let error as CKError where error.code == .unknownItem {
            // The record type does not exist in this environment yet. In
            // development the first save creates it; in production the
            // schema has to be imported (CloudKit/AstroCross.ckdb). Either
            // way an empty board beats a red banner on every poll.
            return []
        }
        while true {
            for (_, result) in results {
                if case let .success(record) = result { found.append(record) }
            }
            guard let next = cursor, found.count < 1000 else { break }
            (results, cursor) = try await database.records(continuingMatchFrom: next, resultsLimit: 200)
        }
        return found
    }

    // MARK: - Presence

    private func publishPresence() async {
        guard canPublish, let localID else { return }
        let record = presenceRecord ?? CKRecord(recordType: Records.pilot, recordID: CKRecord.ID(recordName: localID))
        let presence = PilotPresence(
            id: localID, name: localName, car: localCar,
            activity: activity, updatedAt: .now,
            build: AppUpdateChecker.installedBuild
        )
        Records.write(presence, into: record)
        do {
            presenceRecord = try await save(record, policy: .allKeys)
        } catch {
            let detail = describe(error)
            note("PRESENCE FAILED: \(detail)")
            notice = playerFacing(error)
            presenceRecord = nil
        }
    }

    // MARK: - Invites

    /// Resolves a lobby pilot to a `GKPlayer` and hands them to Game Center
    /// matchmaking, so the inviter waits at the line as with any other invite.
    func invite(pilotID: String, name: String, using online: OnlineMatchCoordinator) {
        if let player = knownPlayers[pilotID] {
            note("INVITE: \(name.uppercased()) FROM FRIEND LIST")
            notice = nil
            online.invite([player])
            return
        }
        note("INVITE: RESOLVING \(name.uppercased()) \(pilotID.prefix(6))… (\(knownPlayers.count) KNOWN)")
        GKPlayer.loadPlayers(forIdentifiers: [pilotID]) { [weak self] players, error in
            // GameKit hands these back on its own queue; they are only ever
            // read on the main actor from here on.
            nonisolated(unsafe) let players = players
            let failure = error.map { $0 as NSError }
            Task { @MainActor in
                guard let self else { return }
                if let failure {
                    let detail = self.describe(failure)
                    self.note("INVITE: LOOKUP FAILED \(detail)")
                    self.notice = "Could not reach \(name). Try again."
                    return
                }
                guard let players, !players.isEmpty else {
                    self.note("INVITE: LOOKUP EMPTY FOR \(name.uppercased()), RELOADING FRIENDS")
                    // The identifier lookup comes back empty for some accounts
                    // even when the pilot is a friend. Refresh the friend list
                    // and try once more from there before giving up.
                    self.loadFriends { [weak self] in
                        guard let self else { return }
                        if let player = self.knownPlayers[pilotID] {
                            self.note("INVITE: \(name.uppercased()) FOUND ON RELOAD")
                            self.notice = nil
                            online.invite([player])
                        } else {
                            self.note("INVITE: \(name.uppercased()) NOT IN \(self.friends.count) FRIENDS")
                            self.notice = self.friends.isEmpty
                                ? "Allow Game Center friend access in Settings › AstroCross to invite \(name)"
                                : "\(name) is not on your Game Center friend list. Add them there, or invite from the grid."
                        }
                    }
                    return
                }
                self.notice = nil
                online.invite(players)
            }
        }
    }

    /// Several pilots in one go. Each is resolved first, then the lot goes
    /// to Game Center as a single invite: one call per pilot used to replace
    /// the search before anyone had answered, so only the last one was asked.
    func invite(pilots: [(id: String, name: String)], using online: OnlineMatchCoordinator) {
        guard !pilots.isEmpty else { return }
        Task { [weak self] in
            guard let self else { return }
            var found: [GKPlayer] = []
            var missing: [String] = []
            for pilot in pilots {
                if let player = await self.player(for: pilot.id, name: pilot.name) {
                    found.append(player)
                } else {
                    missing.append(pilot.name)
                }
            }
            if !missing.isEmpty {
                self.note("INVITE: COULDN'T FIND \(missing.joined(separator: ", ").uppercased())")
                self.notice = "Couldn't reach \(missing.joined(separator: ", ")). Are they on your Game Center friend list?"
            }
            guard !found.isEmpty else { return }
            if missing.isEmpty { self.notice = nil }
            online.invite(found)
        }
    }

    /// A lobby pilot as a `GKPlayer`: friend list first, then a lookup,
    /// then one friend-list reload. Nil if Game Center can't place them.
    private func player(for pilotID: String, name: String) async -> GKPlayer? {
        if let player = knownPlayers[pilotID] { return player }
        note("INVITE: RESOLVING \(name.uppercased()) \(pilotID.prefix(6))…")
        let looked: GKPlayer? = await withCheckedContinuation { continuation in
            GKPlayer.loadPlayers(forIdentifiers: [pilotID]) { players, error in
                nonisolated(unsafe) let player = players?.first
                if error != nil { continuation.resume(returning: nil) } else { continuation.resume(returning: player) }
            }
        }
        if let looked { return looked }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            loadFriends { continuation.resume() }
        }
        return knownPlayers[pilotID]
    }

    // MARK: - Joining a race already running

    /// How long a JOIN ask stays live for a racing board to act on. Past
    /// it, it is an ordinary standing invite again, answered by hand.
    static let joinAskSeconds: TimeInterval = 180

    /// JOIN asks this phone has out, by racing pilot, until the table pulls
    /// it in, the ask is declined, or the window runs out unanswered.
    private var joinAsks: [String: (name: String, sent: Date)] = [:]
    private weak var joinCoordinator: OnlineMatchCoordinator?

    /// Asks a pilot who is racing to pull this phone into their table.
    /// Written as a standing invite (no new record type, so nothing to
    /// deploy): the racing board reads it within a poll and sends the live
    /// Game Center invite, which lands here as a banner to tap.
    func askToJoin(pilotID: String, name: String, using online: OnlineMatchCoordinator) {
        Task { [weak self] in
            guard let self else { return }
            await self.openStandingInvite(pilotID: pilotID, name: name)
            guard self.hasStandingInvite(to: pilotID) else { return }
            self.joinAsks[pilotID] = (name, .now)
            self.joinCoordinator = online
            online.askedToJoin(name)
        }
    }

    /// A JOIN ask must end on screen: pulled in, turned away, or ignored.
    /// Without this a declined or unanswered ask left "WATCH FOR THE GAME
    /// CENTER INVITE" up for good while the garage button quietly reset.
    private func settleJoinAsks(at now: Date) {
        guard !joinAsks.isEmpty, let localID, let online = joinCoordinator else { return }
        if online.isInMatch { joinAsks = [:]; return }
        for (pilotID, ask) in joinAsks {
            let latest = inviteBook.invites
                .filter { $0.hostID == localID && $0.guestID == pilotID && $0.createdAt >= ask.sent.addingTimeInterval(-60) }
                .max { $0.createdAt < $1.createdAt }
            if let latest, inviteBook.status(of: latest, at: now) == .declined {
                joinAsks[pilotID] = nil
                online.joinAskEnded(ask.name, refused: true)
            } else if now.timeIntervalSince(ask.sent) > Self.joinAskSeconds {
                joinAsks[pilotID] = nil
                online.joinAskEnded(ask.name, refused: false)
            }
        }
    }

    /// While this board is racing: keep the lobby fresh and pull in anyone
    /// here who just asked, while there is a seat for them.
    func admitJoiners(using online: OnlineMatchCoordinator) async {
        while !Task.isCancelled {
            await refresh()
            admitFreshAsks(using: online)
            try? await Task.sleep(for: .seconds(Self.pollSeconds))
        }
    }

    private func admitFreshAsks(using online: OnlineMatchCoordinator) {
        pullAcceptedRepliers(using: online)
        guard online.isInMatch, let localID else { return }
        let now = Date.now
        let here = Set(snapshot.onlinePilots(at: now, friends: friends, excluding: localID).map(\.id))
        // Only friends, or a pilot who already had a seat at this table: a
        // stranger's ask waits in the Pilots sheet to be answered by hand.
        for ask in standingInviteInbox
        where here.contains(ask.hostID) && now.timeIntervalSince(ask.createdAt) < Self.joinAskSeconds
            && (friends.contains(ask.hostID) || online.seating[ask.hostID] != nil) {
            guard online.canSeat(ask.hostID) else {
                note("JOIN ASK FROM \(ask.hostName.uppercased()) · TABLE FULL")
                answerStandingInvite(ask, accept: false, using: online)
                continue
            }
            note("JOIN ASK FROM \(ask.hostName.uppercased()) · PULLING THEM IN")
            answerStandingInvite(ask, accept: true, using: online)
        }
    }

    /// Replies to this board's own asks, handled once each.
    private var pulledReplies: [String: Date] = [:]
    /// The asks this device wrote, by record name and `createdAt`. The
    /// lobby is a public database any iCloud user can create records in,
    /// so a seated board pulls in only a reply to an ask it made itself:
    /// a planted invite naming this pilot as host, or a newer copy of a
    /// real one, has a `createdAt` this device never wrote.
    private var openedInvites: [String: Date] = [:]

    /// Pilots who said yes to this board's standing invites while it sits
    /// at a table are added to the match from here: one Game Center push,
    /// to the pilot who pressed JOIN, and the table stands. (They no longer
    /// invite the asker back; see `answerStandingInvite`.)
    private func pullAcceptedRepliers(using online: OnlineMatchCoordinator) {
        guard online.isInMatch, let localID else { return }
        let now = Date.now
        for (invite, status) in inviteBook.answers(for: localID, at: now) where status == .accepted {
            guard openedInvites[invite.id] == invite.createdAt,
                  invite.id == StandingInvite.id(hostID: localID, guestID: invite.guestID),
                  let reply = inviteBook.replies[invite.id], reply.guestID == invite.guestID,
                  pulledReplies[invite.id] != reply.repliedAt else { continue }
            pulledReplies[invite.id] = reply.repliedAt
            guard now.timeIntervalSince(reply.repliedAt) < Self.joinAskSeconds,
                  !online.isFlyingHere(invite.guestID) else { continue }
            guard online.canSeat(invite.guestID) else {
                note("\(invite.guestName.uppercased()) SAID YES · TABLE FULL")
                continue
            }
            note("\(invite.guestName.uppercased()) SAID YES · PULLING THEM IN")
            self.invite(pilotID: invite.guestID, name: invite.guestName, using: online)
        }
    }

    // MARK: - Standing invites

    /// Invites a pilot for whenever they are next free, as well as right now.
    ///
    /// A Game Center invitation only exists while the pilot who sent it is
    /// sitting in matchmaking, so an opponent who is asleep, at work, or
    /// simply not holding their phone never sees it. This writes the ask
    /// down first, so it survives both apps closing; the live invite that
    /// follows is the optimistic case, not the only one.
    func inviteAnytime(pilotID: String, name: String, using online: OnlineMatchCoordinator) {
        // Durable first, live second, in that order and not concurrently.
        // Both paths report failure through `notice`, and the ask that
        // keeps must not have its message overwritten by the optimistic
        // invite that may not have been wanted anyway.
        Task { [weak self] in
            await self?.openStandingInvite(pilotID: pilotID, name: name)
            self?.invite(pilotID: pilotID, name: name, using: online)
        }
    }

    /// Several pilots in one go: a standing invite for each, then a single
    /// live Game Center invite. One live call per pilot used to replace the
    /// search before anyone had answered, so only the last one was asked.
    func inviteAnytime(pilots: [(id: String, name: String)], using online: OnlineMatchCoordinator) {
        guard !pilots.isEmpty else { return }
        Task { [weak self] in
            guard let self else { return }
            for pilot in pilots {
                await self.openStandingInvite(pilotID: pilot.id, name: pilot.name)
            }
            self.invite(pilots: pilots, using: online)
        }
    }

    /// REMATCH. Each opponent gets the 24h ask first, then the live Game
    /// Center invite the rematch button has always sent.
    func rematch(using online: OnlineMatchCoordinator) {
        guard online.canRematch else { return }
        let opponents = online.lastMatchOpponents.map { (id: $0.gamePlayerID, name: $0.displayName) }
        Task { [weak self] in
            guard let self else { return }
            for pilot in opponents {
                await self.openStandingInvite(pilotID: pilot.id, name: pilot.name)
            }
            online.rematch()
        }
    }

    /// Writes (or refreshes) the durable ask. The record name is fixed per
    /// pair, so asking twice moves the clock forward instead of stacking a
    /// second row on the other pilot's screen.
    func openStandingInvite(pilotID: String, name: String) async {
        guard canPublish, let localID else {
            note("STANDING INVITE: NOT PUBLISHED · \(availability.label)")
            return
        }
        let now = Date.now
        let invite = StandingInvite(
            id: StandingInvite.id(hostID: localID, guestID: pilotID),
            hostID: localID,
            hostName: localName,
            hostCar: localCar,
            guestID: pilotID,
            guestName: name,
            createdAt: now,
            expiresAt: inviteBook.expiry(from: now)
        )
        let record = CKRecord(recordType: Records.standingInvite, recordID: CKRecord.ID(recordName: invite.id))
        Records.write(invite, into: record)
        do {
            _ = try await save(record, policy: .allKeys)
            openedInvites[invite.id] = now
            note("STANDING INVITE → \(name.uppercased()) · KEEPS 24H")
            // The guest owns the reply record, so this save cannot delete it.
            // A reply older than `createdAt` no longer settles the ask. Drop
            // a local "already answered" mark for this record name too, in
            // case this device had one.
            answeredLocally.removeValue(forKey: invite.id)
            await refresh()
        } catch {
            let detail = describe(error)
            note("STANDING INVITE FAILED: \(detail)")
            notice = playerFacing(error)
        }
    }

    /// Takes an unanswered ask back. Only the host can: it is their record.
    func withdrawStandingInvite(_ invite: StandingInvite) async {
        guard canPublish, invite.hostID == localID else { return }
        let record = CKRecord(recordType: Records.standingInvite, recordID: CKRecord.ID(recordName: invite.id))
        var pulled = invite
        pulled.withdrawn = true
        Records.write(pulled, into: record)
        do {
            _ = try await save(record, policy: .allKeys)
            openedInvites.removeValue(forKey: invite.id)
            note("STANDING INVITE WITHDRAWN · \(invite.guestName.uppercased())")
            await refresh()
        } catch {
            note("WITHDRAW FAILED: \(describe(error))")
            notice = playerFacing(error)
        }
    }

    /// Answers an ask addressed to this pilot.
    ///
    /// Accepting sends the live Game Center invitation **back to the host**,
    /// rather than waiting for the host's device to notice and send one out.
    /// That is deliberate: GameKit delivers an invite as a push, so the
    /// pilot who originally asked can have had the app closed all day and
    /// still get tapped on the shoulder. Nothing had to keep running, and
    /// nothing fires without a pilot on one end pressing a button.
    func answerStandingInvite(
        _ invite: StandingInvite,
        accept: Bool,
        using online: OnlineMatchCoordinator
    ) {
        guard let localID, invite.guestID == localID else { return }
        // Clear the row now. The write below may be slow or may fail on a
        // read-only lobby, and either way the pilot has answered. The stamp
        // is this ask's `createdAt`: a later invite with the same record
        // name has to show up again.
        answeredLocally[invite.id] = invite.createdAt
        note("STANDING INVITE \(accept ? "ACCEPTED" : "DECLINED") · \(invite.hostName.uppercased())")
        if accept {
            // The asker pulls us in when they are at a table (build 109, Ian
            // 2026-11-06: "so many invitations... that annoying notification
            // every time somebody accepts"). Inviting them back cost the
            // asker a Game Center push per accepting pilot, and a board
            // already seated tore its table down to join the newcomer's.
            // Only a pilot still searching, with no table to add us to, is
            // invited back.
            if isAtTable(invite.hostID) {
                note("\(invite.hostName.uppercased()) IS AT A TABLE · THEY PULL US IN")
                online.askedToJoin(invite.hostName)
            } else {
                self.invite(pilotID: invite.hostID, name: invite.hostName, using: online)
            }
        }
        Task { await publishReply(to: invite, accepted: accept) }
    }

    /// Whether a pilot's last heartbeat put them at an online table — the
    /// lobby or the grid — recently enough to still be there.
    private func isAtTable(_ pilotID: String) -> Bool {
        guard let presence = snapshot.pilots.first(where: { $0.id == pilotID }) else { return false }
        return presence.activity == .racing
            && Date.now.timeIntervalSince(presence.updatedAt) <= LobbySnapshot.staleAfter
    }

    private func publishReply(to invite: StandingInvite, accepted: Bool) async {
        guard canPublish, let localID else { return }
        let reply = StandingInviteReply(
            inviteID: invite.id, guestID: localID, accepted: accepted, repliedAt: .now
        )
        let record = CKRecord(recordType: Records.inviteReply, recordID: CKRecord.ID(recordName: reply.id))
        Records.write(reply, into: record)
        do {
            _ = try await save(record, policy: .allKeys)
            await refresh()
        } catch {
            // Deliberately put the row back. `answeredLocally` is in-memory
            // and optimistic: it exists so the row clears the instant the
            // pilot taps, not to remember an answer the host never got. An
            // unsent reply is an unanswered invite, and the ask should be
            // there to answer again rather than silently swallowed.
            answeredLocally.removeValue(forKey: invite.id)
            note("REPLY FAILED: \(describe(error)) · ASK IS BACK")
            notice = playerFacing(error)
        }
    }

    /// Asks pointed at this pilot that still want an answer.
    var standingInviteInbox: [StandingInvite] {
        guard let localID else { return [] }
        return inviteBook.inbox(for: localID, at: .now)
            .filter { invite in
                guard let answeredAt = answeredLocally[invite.id] else { return true }
                return invite.createdAt > answeredAt
            }
    }

    /// Asks this pilot has out that nobody has answered yet.
    var standingInviteOutbox: [StandingInvite] {
        guard let localID else { return [] }
        return inviteBook.outbox(from: localID, at: .now)
    }

    func hasStandingInvite(to pilotID: String) -> Bool {
        guard let localID else { return false }
        return inviteBook.hasOpenInvite(from: localID, to: pilotID, at: .now)
    }

    /// Says out loud what changed between two polls, so the log reads as a
    /// story rather than a snapshot: a new ask arriving, one being answered.
    private func noteInviteChanges(from old: StandingInviteBook, to new: StandingInviteBook, at now: Date) {
        guard let localID else { return }
        let seen = Set(old.inbox(for: localID, at: now).map(\.id))
        for arrival in new.inbox(for: localID, at: now) where !seen.contains(arrival.id) {
            note("INVITE WAITING FROM \(arrival.hostName.uppercased())")
        }
        let settledBefore = Set(old.answers(for: localID, at: now).map(\.invite.id))
        for (invite, status) in new.answers(for: localID, at: now) where !settledBefore.contains(invite.id) {
            note("\(invite.guestName.uppercased()) \(status.label) YOUR INVITE")
        }
    }

    // MARK: - Plumbing

    private func save(_ record: CKRecord, policy: CKModifyRecordsOperation.RecordSavePolicy) async throws -> CKRecord {
        guard let database else { throw CKError(.notAuthenticated) }
        let (saveResults, _) = try await database.modifyRecords(
            saving: [record], deleting: [], savePolicy: policy, atomically: true
        )
        guard let result = saveResults[record.recordID] else {
            throw CKError(.internalError)
        }
        return try result.get()
    }

    private func note(_ message: String) {
        Self.logger.info("\(message, privacy: .public)")
        eventLog.append("\(Self.clock.string(from: .now)) \(message)")
        if eventLog.count > 12 { eventLog.removeFirst(eventLog.count - 12) }
    }

    /// Compact, readable description of a CloudKit failure: `CK<code> <NAME>`.
    private func describe(_ error: Error) -> String {
        let nsError = error as NSError
        if let ckError = error as? CKError {
            let name: String = switch ckError.code {
            case .notAuthenticated: "ICLOUD SIGN-IN NEEDED"
            case .networkUnavailable, .networkFailure: "NO NETWORK"
            case .serviceUnavailable: "ICLOUD UNAVAILABLE"
            case .requestRateLimited: "RATE LIMITED"
            case .quotaExceeded: "QUOTA EXCEEDED"
            case .permissionFailure: "PERMISSION DENIED"
            case .serverRecordChanged: "RECORD CHANGED"
            case .unknownItem: "SCHEMA MISSING (DEPLOY CLOUDKIT SCHEMA)"
            case .invalidArguments: "INVALID QUERY (INDEX MISSING?)"
            case .zoneBusy: "ZONE BUSY"
            case .partialFailure: "PARTIAL FAILURE"
            case .accountTemporarilyUnavailable: "ICLOUD ACCOUNT BUSY"
            default: ckError.localizedDescription.uppercased()
            }
            return "CK\(ckError.code.rawValue) \(name)"
        }
        return "\(nsError.domain)#\(nsError.code) \(nsError.localizedDescription)"
    }

    /// What a pilot sees. Schema and index names stay in `describe`.
    private func playerFacing(_ error: Error) -> String {
        guard let ckError = error as? CKError else {
            return "Couldn't reach iCloud. Pull to refresh."
        }
        return switch ckError.code {
        case .notAuthenticated: "Sign in to iCloud"
        case .networkUnavailable, .networkFailure: "No network. Pull to refresh."
        case .serviceUnavailable, .accountTemporarilyUnavailable: "iCloud is unavailable"
        case .unknownItem: "Lobby isn't available yet"
        case .invalidArguments: "Couldn't load the lobby"
        case .quotaExceeded: "iCloud storage is full"
        case .permissionFailure: "Couldn't access iCloud"
        default: "Couldn't reach iCloud. Pull to refresh."
        }
    }
}

/// Field names and the CKRecord ↔ Core mapping. Every record type carries
/// `updatedAt` so one date-window query shape serves all of them.
private enum Records {
    static let pilot = "Pilot"
    static let standingInvite = "StandingInvite"
    static let inviteReply = "StandingInviteReply"

    static let updatedAt = "updatedAt"
    static let startedAt = "startedAt"

    // MARK: Pilot

    static func write(_ presence: PilotPresence, into record: CKRecord) {
        record["name"] = presence.name as NSString
        record["car"] = PilotPresence.encodeCarField(car: presence.car, build: presence.build) as NSNumber
        record["activity"] = presence.activity.rawValue as NSString
        record[updatedAt] = presence.updatedAt as NSDate
    }

    static func pilot(from record: CKRecord) -> PilotPresence? {
        guard let name = record["name"] as? String,
              let activity = (record["activity"] as? String).flatMap(PilotActivity.init(rawValue:)),
              let updated = record[updatedAt] as? Date else { return nil }
        let decodedCar = PilotPresence.decodeCarField(record["car"] as? Int ?? 0)
        return PilotPresence(
            id: record.recordID.recordName, name: name,
            car: decodedCar.car,
            activity: activity, updatedAt: updated,
            build: decodedCar.build
        )
    }

    // MARK: Standing invites

    static func write(_ invite: StandingInvite, into record: CKRecord) {
        record["hostID"] = invite.hostID as NSString
        record["hostName"] = invite.hostName as NSString
        record["hostCar"] = invite.hostCar as NSNumber
        record["guestID"] = invite.guestID as NSString
        record["guestName"] = invite.guestName as NSString
        record[startedAt] = invite.createdAt as NSDate
        record["expiresAt"] = invite.expiresAt as NSDate
        record["withdrawn"] = (invite.withdrawn ? 1 : 0) as NSNumber
        // Every record type in the lobby carries `updatedAt` so one window
        // query shape serves all of them, and `refresh()` filters on it.
        // These two dates must stay separate: `startedAt` is when the ask
        // was made and decides its 24-hour life, while `updatedAt` is when
        // the record last moved. Collapse them and a withdrawal made on a
        // day-old invite would land outside the query window, so the guest
        // would go on seeing an ask the host had already taken back.
        record[updatedAt] = Date.now as NSDate
    }

    static func standingInvite(from record: CKRecord) -> StandingInvite? {
        guard let hostID = record["hostID"] as? String,
              let hostName = record["hostName"] as? String,
              let guestID = record["guestID"] as? String,
              let guestName = record["guestName"] as? String,
              let createdAt = record[startedAt] as? Date,
              let expiresAt = record["expiresAt"] as? Date else { return nil }
        return StandingInvite(
            id: record.recordID.recordName,
            hostID: hostID,
            hostName: hostName,
            hostCar: record["hostCar"] as? Int ?? 0,
            guestID: guestID,
            guestName: guestName,
            createdAt: createdAt,
            expiresAt: expiresAt,
            withdrawn: (record["withdrawn"] as? Int ?? 0) != 0
        )
    }

    static func write(_ reply: StandingInviteReply, into record: CKRecord) {
        record["inviteID"] = reply.inviteID as NSString
        record["guestID"] = reply.guestID as NSString
        record["accepted"] = (reply.accepted ? 1 : 0) as NSNumber
        record[updatedAt] = reply.repliedAt as NSDate
    }

    static func inviteReply(from record: CKRecord) -> StandingInviteReply? {
        guard let inviteID = record["inviteID"] as? String,
              let guestID = record["guestID"] as? String,
              let accepted = record["accepted"] as? Int,
              let repliedAt = record[updatedAt] as? Date else { return nil }
        return StandingInviteReply(
            inviteID: inviteID, guestID: guestID, accepted: accepted != 0, repliedAt: repliedAt
        )
    }
}
