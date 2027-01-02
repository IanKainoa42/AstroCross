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

    override init() {
        super.init()
        linkLog = LinkLogStore.load(from: LinkLogStore.defaultURL)
        eventLog = linkLog.chronologicalLines()
    }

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

    var status: Status = .idle {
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
    var isPresentingMatchmaker = false
    /// Every pilot in the plan has said `.ready`: time to go to the grid.
    var isMatchReady = false
    var isAuthoritative = false
    /// The car this board flies on the host's grid.
    var localCar = 0
    /// Game Center player ID to car, from the host.
    var seating: [String: Int] = [:]
    /// The local race setup: what every board flies when this end hosts.
    var preferredTuning = TrackTuningSnapshot.defaults {
        didSet {
            if isAuthoritative, stage == .lobby {
                lobby.preview(preferredTuning, course: selectedCourse)
            }
            reformatUnstartedSeries(from: oldValue)
        }
    }
    /// The race every board flies, from the host's seating message.
    var hostTuning = TrackTuningSnapshot.defaults
    var selectedCourse: OnlineCourse?
    /// Each board's fastest display rate, said with its handshake
    /// (`.display`); the host's agreed match rate is the lowest of them.
    @ObservationIgnored var displayCeilings: [String: Int] = [:]
    /// Said once a race: this board drew well under the agreed rate.
    @ObservationIgnored var belowRateNoted = false
    /// Tracks this table has raced, oldest first, for the no-vote shuffle.
    var racedTracks: [String] = []
    /// Recent opponents first, then Game Center friends.
    var invitees: [GKPlayer] = []
    /// Which of `invitees` Game Center calls a friend. The two lists are
    /// merged for display, and without this the difference is lost — a friend
    /// and a stranger from some other game look identical.
    var friendIDs: Set<String> = []
    var isLoadingInvitees = false
    /// The latest word from an invited pilot or about a dropped one.
    var inviteNotice: InviteNotice?
    /// Every pilot asked to this table and what each of them said. Per-pilot,
    /// so one friend declining no longer erases the fact that another is
    /// still thinking about it.
    var inviteRoster = InviteRoster()
    /// Seconds left before the table stops holding a seat. Nil when no invite
    /// is outstanding.
    var doorSecondsRemaining: Int?
    var pingMilliseconds: Int? {
        didSet {
            if let pingMilliseconds { roundTrip.record(Double(pingMilliseconds)) }
        }
    }
    /// Smoothed RTT in simulation ticks; bootstrap before the first ping.
    var roundTripTicks: UInt64 { roundTrip.ticks() }
    /// Agreed Smash-style shared input delay, in physics ticks. The host
    /// decides; guests follow `.go` and `.inputDelay`. 0 is pre-delay feel.
    var inputDelayTicks = 0
    /// The last tick the host engine has already flown, for late counting.
    @ObservationIgnored var hostApplyTick: UInt64 = 0
    /// Guest samples whose apply tick had already passed when they arrived.
    @ObservationIgnored var lateInputCount = 0

    func noteHostApplyTick(_ tick: UInt64) { hostApplyTick = tick }

    /// Host: the round trip and jitter the shared input delay must cover --
    /// the slowest seated guest's own -- falling back to the first pong's
    /// estimate, then the bootstrap, before any guest has answered.
    var sharedDelayLink: (milliseconds: Double, jitterMilliseconds: Double) {
        let local = GKLocalPlayer.local.gamePlayerID
        let guests = Set(seating.keys.filter { $0 != local })
        if let worst = peerLatency.slowest(among: guests) { return worst }
        return (roundTrip.milliseconds ?? RoundTripEstimator.bootstrapMilliseconds, roundTrip.jitterMilliseconds)
    }

    /// Host: real seconds of one-way lag per car, from each guest's own pongs.
    func pilotLeads(cars: Int) -> [Double] {
        peerLatency.leads(seating: seating, excluding: GKLocalPlayer.local.gamePlayerID, cars: cars)
    }

    /// Count samples that missed their apply tick. They still go in the
    /// buffer so the next step can fly them as held. Ticks already stored
    /// from an earlier overlapping window are not counted again.
    func countLateInputs(_ values: [PlayerInput], skipping heldTicks: Set<UInt64> = []) {
        lateInputCount += SharedInputDelay.lateCount(
            in: values,
            skipping: heldTicks,
            hostApplyTick: hostApplyTick,
            delay: inputDelayTicks
        )
    }

    func takeLateInputs() -> Int {
        let count = lateInputCount
        lateInputCount = 0
        return count
    }
    #if DEBUG
    private(set) var guestIngress = GuestIngressStats()
    func recordGuestIngressSnapshot(
        authoritativeTick: UInt64,
        guestTick: UInt64,
        at time: TimeInterval,
        correction: Double
    ) {
        guestIngress.recordSnapshot(
            authoritativeTick: authoritativeTick,
            guestTick: guestTick,
            at: time,
            correction: correction
        )
    }
    #else
    @ObservationIgnored private var guestIngress = GuestIngressStats()
    #endif
    func resetGuestIngress() {
        guestIngress.reset()
        snapshotInbox.reset()
    }
    /// Authoritative snapshots decoded on receive and drawn at the next
    /// frame, so plist work and reconciliation do not run inside
    /// `didReceive`. Every one waiting goes to the interpolation buffer; the
    /// newest is the one the guest reconciles against.
    @ObservationIgnored var pendingAuthoritativeSnapshots = PendingSnapshots()
    @ObservationIgnored var snapshotInbox = SnapshotInbox()
    var onKeyframeAck: ((UInt64) -> Void)?
    @ObservationIgnored var roundTrip = RoundTripEstimator()
    /// Each other board's own round trip (`PeerLatency`), for the host's clock.
    @ObservationIgnored var peerLatency = PeerLatency()
    @ObservationIgnored var lastPingSentAt: UInt64?
    /// Bytes on the wire this race, both ways, read by `TrackSession`'s
    /// meter. Reset with each race. Counted on every frame and every
    /// packet, so it is not observed: the HUD read it, and each count
    /// rebuilt the HUD at the display's rate. The HUD reads `meterReport`,
    /// which moves once a window.
    @ObservationIgnored var meter = LinkMeter() {
        didSet { if meter.latest != meterReport { meterReport = meter.latest } }
    }
    /// The meter's last closed window, published for the HUD.
    private(set) var meterReport: LinkMeter.Report?
    /// Cars whose pilot has gone, flown by a bot for the rest of the race.
    var droppedCars: Set<Int> = []
    /// Every pilot's hull, by host car, as they said it. A pilot who has not
    /// said yet, and every bot, takes the grid order (`Hull.grid`).
    var hulls: [Int: Hull] = [:]
    /// The workbench parts on each pilot's hull, by host car (3D view only).
    var hullParts: [Int: [String]] = [:]
    /// Rolling on-device log of Game Center events, oldest session first,
    /// including session headers. Survives a new match and an app relaunch.
    var eventLog: [String] = []
    /// Last few sessions, persisted to Application Support.
    @ObservationIgnored private var linkLog = LinkLogStore()
    /// Opponents from the last completed or failed match, for rematch.
    /// Cleared when a new match starts; kept across app restarts via UserDefaults.
    var lastMatchOpponents: [GKPlayer] = []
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
    var stage: Stage = .none
    /// The vote for the next race, as the host last said it.
    var lobby = OnlineLobby(race: 1)
    /// The race on the grid, counting from one; zero before the first.
    var race = 0
    /// The points table this table is racing for, in host car indices. The
    /// host keeps it; guests hear it with every lobby and every go.
    var series = GrandPrix(rounds: 1, cars: 1)
    /// This board's own pick, shown at once while the host hears about it.
    var localVote: String?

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

    /// Snapshots, events and rails for a guest's race. Every snapshot waiting
    /// at a frame goes to the interpolation buffer, and the newest is
    /// reconciled (`pendingAuthoritativeSnapshots`).
    var onSnapshot: ((RaceSnapshot) -> Void)?
    /// Events and rails that beat the race onto the screen are delivered the
    /// moment the race hooks in, instead of being thrown away (ASTROSPIKE's
    /// `pendingResync`).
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
    @ObservationIgnored var pendingEvents: [TrackEvent] = []
    /// Each is the dents since the one before, so none can be dropped.
    @ObservationIgnored var pendingRails: [RailSnapshot] = []
    @ObservationIgnored var pendingRuts: [RutSnapshot] = []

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

    /// The pad each remote pilot sampled at `tick`, or the last one they
    /// sent at or before it. Missing seats are off the pads this tick.
    func remoteInputs(forTick tick: UInt64) -> [Int: PlayerInput] {
        let now = Self.now
        return inputBuffers.compactMapValues {
            $0.input(forTick: tick, at: now, expiringAfter: Self.inputExpirySeconds)
        }
    }

    static let logger = Logger(subsystem: "com.ianrichardson.ASTRORACER", category: "Online")
    static let clock: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()
    static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }
    static let inputExpirySeconds: TimeInterval = 0.5
    /// Deep enough to read back a whole matchmaking attempt.
    /// Deep enough that a whole session — sign-in, invite, connect, drop,
    /// reconnect — is still in the transcript when the pilot finally sends
    /// it. The HUD only ever shows the tail.
    static let logLines = 250
    static let peerSilenceSeconds: TimeInterval = 5
    /// A heartbeat that wakes this long after the last one means this board
    /// was not running (suspended, or its main thread stalled behind a
    /// notification), not that anyone else went quiet.
    static let localStallSeconds: TimeInterval = 2.5
    /// How long a mid-race `.disconnected` from GameKit is given to take
    /// itself back (a `.connected`, the pilot still listed, or packets still
    /// arriving) before the pilot is called gone. A notification banner, a
    /// radio hiccup or a Game Center blip reports a peer gone for a moment.
    static let disconnectGraceSeconds: TimeInterval = 4
    /// Packets this recent mean a pilot is still on the link.
    static let recentlyHeardSeconds: TimeInterval = 2
    static let handshakeTimeoutSeconds = OnlineTimeouts.handshakeSeconds
    static let connectTimeoutSeconds = OnlineTimeouts.connectSeconds

    var match: GKMatch?
    @ObservationIgnored var sequence: UInt64 = 0
    @ObservationIgnored let wireIngress = WireIngress()
    @ObservationIgnored let wireEgress = WireEgress()
    @ObservationIgnored var inputBuffers: [Int: RemoteInputBuffer] = [:]
    @ObservationIgnored var liveness = PeerLivenessMonitor(silenceSeconds: OnlineMatchCoordinator.peerSilenceSeconds)
    /// Peers GameKit still lists but who have gone quiet, so the log says so
    /// once instead of every second.
    @ObservationIgnored var stalledPeers: Set<String> = []
    /// Who GameKit still lists on the match, nil with no match.
    var playersOnLink: Set<String>? {
        match.map { Set($0.players.map(\.gamePlayerID)) }
    }

    /// The link is gone and the race must not start alone: end the table
    /// with a failure the link-lost card shows, with REMATCH.
    func endMatchForLostLink() {
        terminateLink(.matchEnded(detail: "The connection to the other pilot was lost."))
    }
    /// The rate this board's display link was last asked for online, which
    /// can be above the agreed rate on a display that cannot divide to it.
    @ObservationIgnored var renderRateAsked: Int?
    /// Said once per lobby hold on a stalled link.
    @ObservationIgnored var lobbyHoldNoted = false
    /// Pilots GameKit called disconnected mid-race, each with the grace
    /// timer that decides whether that was real.
    @ObservationIgnored var pendingDisconnects: [String: Task<Void, Never>] = [:]
    @ObservationIgnored var snapshotGate = AuthoritativeSnapshotGate()
    @ObservationIgnored var eventGate = MonotonicSequenceGate()
    var lifecycle = OnlineMatchLifecycle()
    @ObservationIgnored var readyPeers: Set<String> = []
    /// Host: pilots whose boards have this race's whole track painted
    /// (`.loaded`); the lights wait on them (`LoadGate`).
    @ObservationIgnored var loadedPeers: Set<String> = []
    /// When this board went to the grid for the current race.
    @ObservationIgnored var raceBeganAt: TimeInterval = 0
    var role: OnlineMatchRole = .automatch
    var hostID: String?
    /// Bumped on every search, invite, join and cancel, so a completion from
    /// an earlier request cannot touch the current one.
    @ObservationIgnored var matchmakingGeneration = 0
    /// The host of the last table this phone left as a guest, so the garage
    /// can offer the way back in while that race is still running.
    var lastHost: (id: String, name: String)?
    @ObservationIgnored var doorTask: Task<Void, Never>?
    /// Runs from an accepted invite until the other phone is on the link.
    @ObservationIgnored var acceptedConnectTask: Task<Void, Never>?
    /// Uptime the current table started waiting for someone to connect.
    @ObservationIgnored var waitingSince: TimeInterval?
    @ObservationIgnored var mismatchedPeers: Set<String> = []
    /// Who sent the invite this phone joined on: the host-to-be, before any
    /// seating has said so.
    @ObservationIgnored var inviterID: String?
    /// Pilots whose packets could not be read, each said once.
    @ObservationIgnored var unreadablePeers: Set<String> = []
    @ObservationIgnored var sendFailureNoted = false
    @ObservationIgnored var sendFailureCount = 0
    @ObservationIgnored var sendFailureLoggedAt: TimeInterval?
    @ObservationIgnored var heartbeatTask: Task<Void, Never>?
    @ObservationIgnored var handshakeTask: Task<Void, Never>?
    /// The request the table was built from, reused to add a pilot later.
    @ObservationIgnored var openRequest: GKMatchRequest?
    @ObservationIgnored var lobbyTask: Task<Void, Never>?
    @ObservationIgnored var pendingPing: UInt64?
    @ObservationIgnored private var isListenerRegistered = false
    @ObservationIgnored private var pendingMatchmakingIntent: MatchmakingIntent?
    var hasPendingMatchmaking: Bool { pendingMatchmakingIntent != nil }
    /// Host only: pilots who came onto the table mid-race, seated at the
    /// next vote.
    @ObservationIgnored var arrivals: Set<String> = []
    /// Host only: pilots seated after the grid was set, by when, until they
    /// shake hands. Their seating is said again every second meanwhile.
    @ObservationIgnored var lateSeats: [String: TimeInterval] = [:]
    /// Said once per table: this phone joined a race already running.
    @ObservationIgnored var toldJoinsNextRace = false
    @ObservationIgnored private var signInAttempt: UUID?

    /// The host's grid and this guest's disagree, so no snapshot can be drawn.
    /// Said on screen rather than dropped, or the race just looks frozen.
    func reportGridMismatch(hostCars: Int, localCars: Int) {
        guard !isAuthoritative, status != .failed(reason: .gridMismatch) else { return }
        note("GRID MISMATCH: HOST \(hostCars) CARS, GUEST \(localCars)")
        status = .failed(reason: .gridMismatch)
    }

    /// A guest handed a track it doesn't have leaves and says why, rather
    /// than drawing the host's ships on some other track.
    func refuses(_ tuning: TrackTuningSnapshot, from hostID: String) -> Bool {
        guard let reason = OnlineSeating.refusal(of: tuning, hostName: nameOf(hostID)) else { return false }
        note("UNKNOWN TRACK FROM HOST: \(tuning.trackID.uppercased())")
        leaveMatch()
        status = .failed(reason: reason)
        return true
    }

    /// Once a frame from the race: closes a window of the meter now and
    /// then and puts its line in the log, so a pilot's sent log says what
    /// the link was doing, not just that it broke.
    func meterFrame(at now: TimeInterval, work: TimeInterval, phases: FramePhaseSample? = nil) {
        if let report = meter.frame(at: now, work: work, phases: phases) {
            note(report.line(role: isAuthoritative ? "HOST" : "GUEST"))
            noteIfBelowAgreedRate(report)
        }
    }

    func meterSnapshot(at now: TimeInterval) { meter.snapshot(at: now) }
    /// A frame that overlapped time in the background: left out of the
    /// frame figures, and the next interval is not measured.
    func meterSkipInactiveFrame() { meter.resumed() }
    /// Back in the foreground after `seconds` away: said in the log, and
    /// kept out of the frame figures.
    func meterResumed(afterInactive seconds: TimeInterval) {
        note("INACTIVE \(String(format: "%.1f", seconds)) S")
        meter.resumed(afterInactive: seconds)
    }
    func meterCorrected(by distance: Double, snapped: Bool) { meter.corrected(by: distance, snapped: snapped) }
    func meterReplayed(steps: Int, inCarryover: Bool) { meter.replayed(steps: steps, inCarryover: inCarryover) }
    func meterOwnShipSteps(_ steps: Int, capped: Bool, backlogSeconds: Double, droppedSeconds: Double, atStepLimit: Bool) {
        meter.ownShipSteps(steps, capped: capped, backlogSeconds: backlogSeconds, droppedSeconds: droppedSeconds, atStepLimit: atStepLimit)
    }
    func meterRivalDelay(seconds: Double) { meter.rivalDelay(seconds: seconds) }

    /// Every snapshot that arrived since the last frame, oldest first. The
    /// last is the one to reconcile against; the rest feed the interpolation
    /// buffer. (Keyframe acks no longer wait here for a frame: they leave as
    /// the keyframe arrives, which takes up to a frame off the round trip the
    /// host's delta policy waits on.)
    func drainPendingSnapshots() -> [PendingSnapshots.Entry] {
        pendingAuthoritativeSnapshots.drain()
    }

    // MARK: - Log

    /// `GameCenter` writes sign-in events here so one log tells the whole
    /// story: the pilot's problem is usually upstream of matchmaking.
    func log(_ message: String) { note(message) }

    func note(_ message: String) {
        Self.logger.info("\(message, privacy: .public)")
        linkLog.append("\(Self.clock.string(from: .now)) \(message)", maxLines: Self.logLines)
        eventLog = linkLog.chronologicalLines()
        persistLinkLog(immediate: false)
    }

    /// Archives the current match log (if any) and opens a new session so a
    /// re-invite does not erase the previous host transcript.
    func beginLinkSession(opponent: String) {
        let bundle = Bundle.main
        let version = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let build = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        linkLog.beginSession(
            at: .now,
            version: version,
            build: build,
            wire: Int(WireEnvelope.currentVersion),
            role: linkLogRoleLabel,
            opponent: opponent
        )
        eventLog = linkLog.chronologicalLines()
        persistLinkLog(immediate: true)
    }

    func updateLinkSession(opponent: String) {
        linkLog.updateSession(role: linkLogRoleLabel, opponent: opponent)
        eventLog = linkLog.chronologicalLines()
        persistLinkLog(immediate: true)
    }

    private var linkLogRoleLabel: String {
        switch role {
        case .inviter: "HOST"
        case .invitee: "GUEST"
        case .automatch: "AUTOMATCH"
        }
    }

    /// Debounce interval so a burst of SHARED / meter lines is one write.
    static let linkLogPersistInterval: Duration = .milliseconds(250)
    @ObservationIgnored private var linkLogPersistPending = false
    @ObservationIgnored private var linkLogPersistTask: Task<Void, Never>?

    /// `#41` wrote the three-session store on the main thread on every
    /// `note()`. Mid-race that is every SHARED step and every 5 s meter
    /// line. Coalesce and write off the main thread; `immediate` is for
    /// session start/end so a launch still has a file if the process dies.
    private func persistLinkLog(immediate: Bool) {
        linkLogPersistPending = true
        if immediate {
            linkLogPersistTask?.cancel()
            linkLogPersistTask = nil
            flushLinkLogOffMain()
            return
        }
        guard linkLogPersistTask == nil else { return }
        linkLogPersistTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.linkLogPersistInterval)
            guard let self else { return }
            self.linkLogPersistTask = nil
            self.flushLinkLogOffMain()
        }
    }

    private func flushLinkLogOffMain() {
        guard linkLogPersistPending else { return }
        linkLogPersistPending = false
        let snapshot = linkLog
        let url = LinkLogStore.defaultURL
        Task.detached(priority: .utility) {
            do {
                try snapshot.save(to: url)
            } catch {
                // Do not bounce through `note()`: that would re-enter persist.
                Logger(subsystem: "com.ianrichardson.ASTRORACER", category: "LinkLog")
                    .error("LINK LOG SAVE FAILED: \(error.localizedDescription, privacy: .public)")
            }
        }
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
        let promotion = bundle.object(forInfoDictionaryKey: "CADisableMinimumFrameDurationOnPhone") as? Bool ?? false
        let lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        var lines = [
            "ASTROCROSS LINK LOG",
            "\(Date.now.formatted(date: .abbreviated, time: .standard))",
            "APP \(version) (\(build)) · WIRE \(WireEnvelope.formatVersion) · SIM \(WireEnvelope.simulationVersion)",
            "PROMOTION PLIST \(promotion) · LPM \(lowPower)",
            "\(device.model) · iOS \(device.systemVersion)",
            "PILOT \(GKLocalPlayer.local.isAuthenticated ? GKLocalPlayer.local.displayName : "not signed in")",
            "STATE \(status.label ?? "IDLE")",
            "",
            "-- GAME CENTER --",
        ]
        let body = linkLog.exportSessionsNewestFirst()
        lines.append(body.isEmpty ? "(nothing yet)" : body)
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
        // A mid-race authenticateHandler re-fire must not reload the
        // friends list or start matchmaking; that work and any UI sits on
        // the main thread during a race (build 127: SIGNED IN / INVITEES
        // / RESTORED mid-race, then INACTIVE).
        if GameCenter.shared.isRaceActive {
            note("AUTH: REFRESH SKIPPED DURING RACE")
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
        // A pilot already waiting on an answer is not asked again: every
        // ask is another push on their phone, and a second tap (or a lobby
        // row and a grid row for the same friend) used to stack them up.
        let waiting = Set(inviteRoster.waiting.map(\.id))
        let fresh = players.filter { !waiting.contains($0.gamePlayerID) }
        guard !fresh.isEmpty else {
            if let name = players.first?.displayName {
                note("ALREADY ASKED: \(name)")
                inviteNotice = .inviteSent(name: name)
            }
            return
        }
        ask(fresh)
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
    func voidOutstandingInvites() {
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

    /// Whether a pilot can be added to this table: a late seat while it
    /// races, any free seat while it is still in the lobby.
    func canSeat(_ pilotID: String) -> Bool {
        guard match != nil else { return false }
        return isAtRacingTable ? hasRoom(for: pilotID) : seatsFree > 0
    }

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
    func saveLastMatchOpponents() {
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
            beginLinkSession(opponent: recipients.map(\.displayName).joined(separator: ", "))
            note("INVITING \(recipients.map(\.displayName).joined(separator: ", "))")
        } else {
            beginLinkSession(opponent: "")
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
                if !MatchDoor.shouldConfigure(
                    players: match.players.count,
                    expected: Int(match.expectedPlayerCount),
                    holdingForPlayers: MatchDoor.isHoldingForPlayers(
                        role: self.role,
                        outstandingInvites: self.inviteRoster.isAnyoneComing
                    )
                ) {
                    self.note("MATCH FOUND EMPTY · BACK TO THE LOBBY")
                    match.disconnect()
                    GKMatchmaker.shared().cancel()
                    self.status = .failed(reason: .emptyMatchFound)
                    return
                }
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
}
