import Foundation

// MARK: - The guest's point of view

public extension OnlineSeating {
    /// Car indices on a guest's board are the host's with the guest's own car
    /// swapped into zero, so the HUD, the scene and the scores -- which all
    /// read car zero as "you" -- work unchanged. The swap is its own inverse.
    static func localCar(_ car: Int, seat: Int) -> Int {
        car == seat ? 0 : car == 0 ? seat : car
    }
}

public extension TrackState {
    /// The host's race as the pilot in `seat` should see it. The race is over
    /// for a guest when their own car takes the flag, not the host's.
    func localized(for seat: Int) -> TrackState {
        guard seat != 0, cars.indices.contains(seat) else { return self }
        var local = self
        local.cars.swapAt(0, seat)
        local.finishOrder = finishOrder.map { OnlineSeating.localCar($0, seat: seat) }
        local.touchingPairs = 0
        for at in local.bolts.indices where bolts[at].owner >= 0 {
            local.bolts[at].owner = OnlineSeating.localCar(bolts[at].owner, seat: seat)
        }
        for at in local.ropes.indices {
            local.ropes[at].owner = OnlineSeating.localCar(local.ropes[at].owner, seat: seat)
            local.ropes[at].target = local.ropes[at].target.mapped { OnlineSeating.localCar($0, seat: seat) }
        }
        if phase != .countdown {
            local.phase = cars[seat].finishSeconds == nil && !cars[seat].wrecked ? .racing : .finished
        }
        return local
    }
}

public extension Array where Element == TrackEvent {
    /// The host's events renumbered for `seat`. The host's own flag is not
    /// this pilot's; theirs is made from their car finishing.
    func localized(for seat: Int) -> [TrackEvent] {
        guard seat != 0 else { return self }
        let map = { (car: Int) in OnlineSeating.localCar(car, seat: seat) }
        var local: [TrackEvent] = []
        for event in self {
            switch event {
            case let .railStrike(car, position, severity, angle, impactSpeed):
                local.append(.railStrike(car: map(car), position: position, severity: severity, angle: angle, impactSpeed: impactSpeed))
            case let .shipContact(first, second, position, severity):
                local.append(.shipContact(first: map(first), second: map(second), position: position, severity: severity))
            case let .lapCompleted(car, lap, seconds):
                local.append(.lapCompleted(car: map(car), lap: lap, seconds: seconds))
            case let .carFinished(car, place):
                local.append(.carFinished(car: map(car), place: place))
                if car == seat { local.append(.raceFinished(place: place)) }
            case let .boltFired(car, position):
                local.append(.boltFired(car: map(car), position: position))
            case let .boltHit(car, target, position):
                local.append(.boltHit(car: map(car), target: map(target), position: position))
            case let .ropeCast(car, target, from, to):
                local.append(.ropeCast(car: map(car), target: target?.mapped(map), from: from, to: to))
            case let .ropeSnapped(car, target):
                local.append(.ropeSnapped(car: map(car), target: target.mapped(map)))
            case let .carWrecked(car, position, velocity, place):
                local.append(.carWrecked(car: map(car), position: position, velocity: velocity, place: place))
                if car == seat { local.append(.raceFinished(place: place)) }
            case let .impact(car, share):
                local.append(.impact(car: map(car), share: share))
            case let .launch(car, grade, reaction):
                local.append(.launch(car: map(car), grade: grade, reaction: reaction))
            case let .relit(car):
                local.append(.relit(car: map(car)))
            case let .countered(car, holder, zap, from, to):
                local.append(.countered(car: map(car), holder: map(holder), zap: zap, from: from, to: to))
            case .raceFinished:
                break
            }
        }
        return local
    }
}

// MARK: - Seating

public enum OnlineMatchRole: Equatable, Sendable {
    /// Sent the invitations, so this end hosts.
    case inviter
    /// Accepted an invitation: the inviter hosts, whatever the player IDs say.
    case invitee
    /// Automatch: every end sees the same player list, so the lowest
    /// Game Center player ID hosts on every board at once.
    case automatch
}

public enum OnlineSeating {
    public static let maximumPilots = 4
    /// Online races always fill to this many ships: pilots plus bots.
    /// Offline still uses `TrackTuningSnapshot` / `TrackEngine.maximumRivals`.
    public static let onlineField = 8

    public static func localHosts(localID: String, peerIDs: some Sequence<String>, role: OnlineMatchRole) -> Bool {
        switch role {
        case .inviter: true
        case .invitee: false
        case .automatch: peerIDs.allSatisfy { localID < $0 }
        }
    }

    /// Host in car zero, guests in cars one to three by player ID. Pilots past
    /// the fourth are not seated.
    public static func plan(hostID: String, peerIDs: some Sequence<String>) -> [String: Int] {
        var plan = [hostID: 0]
        for (offset, id) in Set(peerIDs).subtracting([hostID]).sorted().prefix(maximumPilots - 1).enumerated() {
            plan[id] = offset + 1
        }
        return plan
    }

    /// A pilot arriving at a table already racing. Someone who held a seat
    /// gets that car back; a newcomer takes the lowest car nobody holds, and
    /// only once every car is held, one whose pilot has left. Nil when all
    /// four seats are flown.
    public static func lateSeat(for id: String, seating: [String: Int], dropped: Set<Int>) -> [String: Int]? {
        if seating[id] != nil { return seating }
        let held = Set(seating.values)
        if let free = (1 ..< maximumPilots).first(where: { !held.contains($0) }) {
            return seating.merging([id: free]) { $1 }
        }
        guard let car = dropped.filter({ $0 != 0 }).min() else { return nil }
        var plan = seating.filter { $0.value != car }
        plan[id] = car
        return plan
    }

    /// Everyone starts from stock, with only the agreed controls below.
    /// Match rate is the lowest display ceiling and bots fill vacant seats.
    public static func raceTuning(
        _ tuning: TrackTuningSnapshot,
        pilots: Int,
        matchRate: Int = OnlineFrameRate.defaultPick
    ) -> TrackTuningSnapshot {
        var race = locked(tuning)
        race.onlineFrameRate = OnlineFrameRate.clamped(matchRate)
        let seats = max(pilots, onlineField)
        race.rivalCount = seats - 1
        return race
    }

    /// Apply the same allowlist on both ends of the connection.
    public static func locked(_ tuning: TrackTuningSnapshot) -> TrackTuningSnapshot {
        var race = TrackTuningSnapshot.defaults
        if let course = tuning.sharedCourse, course.blueprint.id == tuning.trackID {
            race.sharedCourse = course
            race.trackID = course.blueprint.id
        } else {
            race.trackID = TrackCatalog.racesOnline(tuning.trackID) ? tuning.trackID : TrackCatalog.builtInBlueprints[0].id
        }
        if let mode = tuning.glideMode {
            race.glideMode = mode
            race.glideStart = TrackTuningSnapshot.clamped(tuning.glideStart ?? 1, to: GlideMode.startRange, fallback: 1)
            race.glideBuildup = TrackTuningSnapshot.clamped(tuning.glideBuildup ?? 1, to: GlideMode.buildupRange, fallback: 1)
        }
        race.onlineFrameRate = OnlineFrameRate.clamped(tuning.onlineFrameRate)
        race.rivalCount = tuning.rivalCount
        // The match's format, not its feel: the host's lap and series count
        // are the same on every board.
        race.laps = tuning.laps
        race.races = tuning.races
        // Edge bumpers are the host's call (format 100): every board must
        // agree where the road stops holding a ship.
        race.openEdges = tuning.openEdges
        race.edgeRim = tuning.edgeRim
        // So is the place handicap.
        race.trailSpeed = tuning.trailSpeed
        race.trailBoost = tuning.trailBoost
        // The host's speed pick is part of the table format, not solo sliders.
        race.raceSpeed = TrackTuningSnapshot.clampedRaceSpeed(tuning.raceSpeed)
        // The experimental fuel rules stay solo: online is the one locked
        // ruleset (the stock tuning, fuel unlimited), so every board agrees.
        return race
    }


    /// Why a guest can't race the setup the host sent, if it can't: a track
    /// this build doesn't have is refused, never swapped for another one
    /// while the host's ships fly the real one.
    public static func refusal(of tuning: TrackTuningSnapshot, hostName: String) -> ConnectionFailureReason? {
        let known = tuning.sharedCourse.map { $0.blueprint.id == tuning.trackID } ?? TrackCatalog.racesOnline(tuning.trackID)
        return known ? nil : .unknownTrack(hostName: hostName, trackID: tuning.trackID)
    }

    /// True once every pilot in the plan other than the local one has sent
    /// `.ready`.
    public static func allPeersReady(seating: [String: Int], localID: String, readyPeers: Set<String>) -> Bool {
        let peers = seating.keys.filter { $0 != localID }
        return !peers.isEmpty && peers.allSatisfy(readyPeers.contains)
    }
}

/// A complete, match-only track. Both boards solve the saved representation,
/// including the editor's normalization of aimed jumps and landing blends.
public struct OnlineCourse: Codable, Equatable, Sendable {
    public let blueprint: TrackBlueprint
    private let bytes: Data
    // Leave room for the setup and the Grand Prix table in one reliable GO.
    static let byteLimit = 64 * 1024

    public init?(_ source: TrackBlueprint) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(source) else { return nil }
        self.init(bytes: data)
    }

    private init?(bytes: Data) {
        guard bytes.count <= Self.byteLimit,
              let json = try? JSONSerialization.jsonObject(with: bytes),
              Self.bounded(json),
              let bp = try? JSONDecoder().decode(TrackBlueprint.self, from: bytes),
              bp.forkRange == nil && bp.second == nil || Self.forkFits(json),
              !bp.id.isEmpty, bp.id.utf8.count <= 256, !TrackCatalog.isBuiltIn(id: bp.id),
              !bp.name.isEmpty, bp.name.utf8.count <= 256,
              bp.pieces.count <= 128, bp.rhythms.count <= 64,
              bp.rhythms.allSatisfy({ (2...16).contains($0.pockets.count) }),
              bp.supercrossRhythms.count <= 24,
              bp.supercrossRhythms.allSatisfy({ !$0.mounds.isEmpty && $0.mounds.count <= TrackBlueprint.SupercrossRhythm.maximumMounds }),
              bp.guardRails.count <= TrackBlueprint.guardRailLimit,
              bp.forks.count <= TrackGeometry.maximumSupportedForks,
              bp.forks.allSatisfy({ $0.alternate.count <= 128 && TrackGeometry.reasonablePieceRun($0.alternate)
                  && ($0.path?.count ?? 0) <= TrackBlueprint.TrackFork.pathLimit
                  && ($0.path ?? []).allSatisfy { $0.x.isFinite && $0.y.isFinite && abs($0.x) < 1000 && abs($0.y) < 1000 } }),
              bp.second.map({ $0.pieces.count <= 128 && $0.rhythms.count <= 64 && $0.second == nil && $0.forks.isEmpty
                  && $0.rhythms.allSatisfy { (2...16).contains($0.pockets.count) }
                  && $0.supercrossRhythms.count <= 24
                  && $0.guardRails.count <= TrackBlueprint.guardRailLimit
                  && $0.supercrossRhythms.allSatisfy { !$0.mounds.isEmpty && $0.mounds.count <= TrackBlueprint.SupercrossRhythm.maximumMounds }
                  && TrackGeometry.reasonablePieceRun($0.pieces) }) ?? true,
              TrackGeometry.reasonablePieceRun(bp.pieces), TrackGeometry.canSolve(blueprint: bp) else { return nil }
        self.bytes = bytes
        blueprint = bp
    }

    // Bound numbers before the legacy rhythm decoder can expand a count
    // and before converting dimensions into sample counts.
    private static func bounded(_ value: Any) -> Bool {
        if let number = value as? NSNumber { return abs(number.doubleValue) <= 4096 }
        if let array = value as? [Any] { return array.allSatisfy(bounded) }
        if let object = value as? [String: Any] { return object.values.allSatisfy(bounded) }
        return true
    }

    // A track with a Y is cut and joined by piece, so each of its marks must
    // stand on a piece it has, on both roads.
    private static func forkFits(_ json: Any) -> Bool {
        guard let track = json as? [String: Any] else { return false }
        func fits(_ value: Any, pieces: Int) -> Bool {
            if let array = value as? [Any] { return array.allSatisfy { fits($0, pieces: pieces) } }
            guard let object = value as? [String: Any] else { return true }
            if let piece = object["piece"] as? NSNumber, !(0 ..< pieces).contains(piece.intValue) { return false }
            if object["piece"] != nil, let along = object["along"] as? NSNumber, !(-0.01 ... 1.01).contains(along.doubleValue) { return false }
            return object.allSatisfy { $0.key == "second" || fits($0.value, pieces: pieces) }
        }
        return fits(track, pieces: (track["pieces"] as? [Any])?.count ?? 0)
            && (track["second"] as? [String: Any]).map { fits($0, pieces: ($0["pieces"] as? [Any])?.count ?? 0) } ?? true
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(bytes)
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        guard let course = Self(bytes: try container.decode(Data.self)) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid shared track")
        }
        self = course
    }
}

// MARK: - Lobby

/// Between races the table votes on the track. The host keeps the count and
/// says it to every board once a second; the lights go when the clock runs
/// out, a few seconds after the last pilot votes, or when the host says go.
public struct OnlineLobby: Codable, Equatable, Sendable {
    /// How long the table may take to vote.
    public static let waitSeconds = 30
    /// The count left once every pilot has voted.
    public static let allVotedSeconds = 3

    /// Only the preview travels with the clock. GO carries the full course.
    public var courseName: String?
    public var glideMode: GlideMode?
    public var glideStart: Double?
    public var glideBuildup: Double?

    public mutating func preview(_ tuning: TrackTuningSnapshot, course: OnlineCourse?) {
        courseName = course?.blueprint.name
        glideMode = tuning.glideMode
        glideStart = tuning.glideMode == nil ? nil : tuning.glideStart
        glideBuildup = tuning.glideMode == nil ? nil : tuning.glideBuildup
    }

    /// The race this vote is for, counting from one.
    public var race: Int
    /// Game Center player ID to the track they picked.
    public var votes: [String: String]
    /// Until the lights, on the host's clock.
    public var secondsLeft: Int
    /// The points table so far, in host car indices. A complete series is
    /// shown with its champion; the next go starts a fresh one.
    public var series: GrandPrix

    public init(
        race: Int,
        votes: [String: String] = [:],
        secondsLeft: Int = OnlineLobby.waitSeconds,
        series: GrandPrix = GrandPrix(rounds: 1, cars: 1)
    ) {
        self.race = race
        self.votes = votes
        self.secondsLeft = secondsLeft
        self.series = series
    }

    /// Votes per track, for tracks that race online.
    public var tally: [String: Int] {
        votes.values.filter(TrackCatalog.racesOnline).reduce(into: [:]) { $0[$1, default: 0] += 1 }
    }

    /// The tracks with the most votes, in catalog order. Empty with no votes.
    public var leaders: [String] {
        let tally = tally
        guard let top = tally.values.max() else { return [] }
        return TrackCatalog.builtInBlueprints.map(\.id).filter { tally[$0] == top }
    }

    /// Most votes wins; a tie is settled by `roll` (the host rolls it at
    /// random). With no votes the host shuffles: any online track but the
    /// ones raced lately (`raced`, oldest first), so the same track never
    /// comes round twice running and none repeats until all have had a go.
    public func winner(raced: [String], roll: Int) -> String {
        let leaders = leaders
        let pool = leaders.isEmpty ? Self.shuffle(raced: raced) : leaders
        return pool[((roll % pool.count) + pool.count) % pool.count]
    }

    /// The tracks a no-vote race may go to, in catalog order.
    public static func shuffle(raced: [String]) -> [String] {
        let tracks = TrackCatalog.onlineTracks.map(\.id)
        let recent = Set(raced.suffix(max(0, tracks.count - 1)))
        let fresh = tracks.filter { !recent.contains($0) }
        return fresh.isEmpty ? tracks : fresh
    }

    public static func everyoneVoted(votes: [String: String], pilots: some Collection<String>) -> Bool {
        !pilots.isEmpty && pilots.allSatisfy { votes[$0] != nil }
    }

    /// The count, `elapsed` whole seconds after the lobby opened. Once every
    /// pilot has voted it is cut to a short count from then, never lengthened.
    public static func secondsLeft(elapsed: Int, allVotedAt: Int?) -> Int {
        var left = waitSeconds - elapsed
        if let allVotedAt { left = min(left, allVotedSeconds - (elapsed - allVotedAt)) }
        return max(0, left)
    }
}

// MARK: - Gates and buffers

public struct RemoteInputBuffer: Sendable {
    /// Pads by the tick they were sampled on, so the host can fly the exact
    /// pad the guest flew at that tick. Redundant windows fill holes left
    /// by a dropped packet.
    private var byTick: [UInt64: PlayerInput] = [:]
    public private(set) var newestTick: UInt64 = 0
    /// When the last packet arrived, on the receiver's own clock.
    public private(set) var receivedAt: TimeInterval = 0

    public init() {}

    public var latest: PlayerInput? { byTick[newestTick] }

    /// Ticks already stored, so LATE can skip overlapping window samples.
    public var storedTicks: Set<UInt64> { Set(byTick.keys) }

    public func contains(_ tick: UInt64) -> Bool { byTick[tick] != nil }

    @discardableResult
    public mutating func accept(_ input: PlayerInput, at time: TimeInterval) -> Bool {
        accept([input], at: time)
    }

    /// Merge a window of samples. Older ticks than `newestTick` are kept
    /// when they fill a hole (a delayed packet repairing a drop). Already
    /// stored ticks are left as they are.
    @discardableResult
    public mutating func accept(_ inputs: [PlayerInput], at time: TimeInterval) -> Bool {
        guard !inputs.isEmpty else { return false }
        var added = false
        for input in inputs {
            if byTick[input.tick] == nil {
                byTick[input.tick] = input
                added = true
            }
            if input.tick >= newestTick {
                newestTick = input.tick
            }
        }
        receivedAt = time
        // Two windows plus slack, then the rest can go.
        let keep = UInt64(LinkBudget.inputWindowTicks * 2 + 8)
        if newestTick > keep {
            let floor = newestTick - keep
            byTick = byTick.filter { $0.key >= floor }
        }
        return added
    }

    /// The pilot's last input, or nil once it is too old to fly by -- and a
    /// car with no input flies on autopilot, so a dead link hands the ship to
    /// a bot instead of holding a burn into the rail.
    public func current(at time: TimeInterval, expiringAfter timeout: TimeInterval) -> PlayerInput? {
        input(forTick: newestTick, at: time, expiringAfter: timeout)
    }

    /// The pad sampled at `tick`, or the last one at or before it (held).
    public func input(forTick tick: UInt64, at time: TimeInterval, expiringAfter timeout: TimeInterval) -> PlayerInput? {
        guard !byTick.isEmpty, time - receivedAt < timeout else { return nil }
        if let exact = byTick[tick] { return exact }
        guard let prior = byTick.keys.filter({ $0 <= tick }).max(),
              var held = byTick[prior] else { return nil }
        held.tick = tick
        return held
    }

    public mutating func reset() {
        byTick = [:]
        newestTick = 0
        receivedAt = 0
    }
}

/// Drops snapshots older than one already drawn: unreliable packets arrive
/// out of order.
public struct AuthoritativeSnapshotGate: Sendable {
    private var latestTick: UInt64?

    public init() {}

    @discardableResult
    public mutating func accept(tick: UInt64) -> Bool {
        if let latestTick, tick <= latestTick { return false }
        latestTick = tick
        return true
    }

    public mutating func reset() { latestTick = nil }
}

public struct MonotonicSequenceGate: Sendable {
    private var latestSequence: UInt64?

    public init() {}

    @discardableResult
    public mutating func accept(sequence: UInt64) -> Bool {
        if let latestSequence, sequence <= latestSequence { return false }
        latestSequence = sequence
        return true
    }

    public mutating func reset() { latestSequence = nil }
}

public enum OnlineMatchLifecyclePhase: Equatable, Sendable {
    case idle
    case configuring
    case active
    case terminal
}

public struct OnlineMatchLifecycle: Equatable, Sendable {
    public private(set) var phase: OnlineMatchLifecyclePhase = .idle

    public init() {}

    public var acceptsGameplayData: Bool { phase == .active }
    public var acceptsNetworkMessages: Bool { phase == .configuring || phase == .active }

    public mutating func beginConfiguration() { phase = .configuring }
    public mutating func beginMatch() { phase = .active }
    public mutating func finish() { phase = .terminal }
    public mutating func reset() { phase = .idle }
}

/// Whether a guest's race view should keep simulating and drawing each frame.
public enum GuestRaceLink: Equatable, Sendable {
    public static func shouldAdvanceRaceFrames(lifecycle: OnlineMatchLifecycle) -> Bool {
        lifecycle.acceptsGameplayData
    }

    public static func linkEnded(statusFailed: Bool, lifecycle: OnlineMatchLifecycle) -> Bool {
        statusFailed || lifecycle.phase == .terminal
    }
}

/// GameKit does not always say a pilot has gone: a backgrounded app or a
/// Wi-Fi handoff just stops the packets. Silence is the signal.
public struct PeerLivenessMonitor: Equatable, Sendable {
    public let silenceSeconds: TimeInterval
    private var lastHeard: [String: TimeInterval] = [:]
    /// When each peer's last packet actually arrived. Unlike `lastHeard`,
    /// `begin` does not seed it: a re-seeded silence clock is not a packet.
    private var lastPacket: [String: TimeInterval] = [:]
    private var silent: Set<String> = []

    public init(silenceSeconds: TimeInterval = 5) {
        self.silenceSeconds = silenceSeconds
    }

    public var silentPeers: Set<String> { silent }

    public mutating func begin(peers: some Sequence<String>, at now: TimeInterval) {
        lastHeard = Dictionary(uniqueKeysWithValues: Set(peers).map { ($0, now) })
        silent = []
    }

    public mutating func heard(_ peerID: String, at now: TimeInterval) {
        lastHeard[peerID] = now
        lastPacket[peerID] = now
    }

    public mutating func reset() {
        lastHeard = [:]
        lastPacket = [:]
        silent = []
    }

    /// Peers a packet actually arrived from in the last `seconds`.
    public func heard(within seconds: TimeInterval, at now: TimeInterval) -> Set<String> {
        Set(lastPacket.filter { now - $0.value < seconds }.keys)
    }

    /// Pilots who have just crossed the silence threshold, sorted. Each is
    /// reported once.
    public mutating func check(peers: some Sequence<String>, at now: TimeInterval) -> [String] {
        let quiet = Set(peers.filter { now - (lastHeard[$0] ?? now) >= silenceSeconds })
        let gone = quiet.subtracting(silent)
        silent = quiet
        return gone.sorted()
    }
}

// MARK: - Guest smoothing

/// A guest draws the host's race 30 times a second at 60 or 120 frames.
/// Snapshots go into a short buffer keyed by host time, and the field is
/// drawn at a playhead a little behind the host's present, between the two
/// snapshots either side of it, so a packet that lands early or late moves
/// nothing.
///
/// The playhead is its own clock. It advances with the frame clock and is
/// steered towards where the arrival times say it should be (the least
/// arrival lag seen over the last few seconds, less the delay) by at most
/// `maximumSlew` of real time, so a change in that estimate bends the
/// speed of the rivals by a few percent for a moment instead of moving
/// them. The delay itself grows to cover recurring lateness of the last
/// couple of seconds, quickly, and shrinks slowly, so a clump after a
/// stall is already in the buffer when the playhead gets there.
///
/// Past the newest snapshot the ships run on along their velocity, a short
/// way, so a lost packet does not fling them.
///
/// Builds before 135 took the clock straight from the arrival times every
/// frame: each wobble of the estimate moved every rival on screen, and a
/// stall longer than the 50 ms delay plus the run-on froze the field and
/// then hopped it.
public struct RaceSmoothing: Sendable {
    public var stepDuration: Double
    public var maximumLead: TimeInterval
    /// How far behind the host's present the field is drawn when the link
    /// is steady; measured lateness adds to it, up to `maximumDelay`.
    public var renderDelay: TimeInterval
    public var maximumDelay: TimeInterval
    /// Most the playhead's speed may differ from real time while it
    /// follows its target (0.12 is 12%).
    public var maximumSlew: Double
    /// An error this big is not worth easing: the playhead jumps.
    public var resyncDistance: TimeInterval

    private struct Keyframe: Sendable {
        var arrived: TimeInterval
        var state: TrackState
    }

    /// How long a lag sample or a lateness stays in the estimates.
    static let lagWindow: TimeInterval = 4
    static let latenessWindow: TimeInterval = 2.5
    /// Seconds of delay added a second while lateness asks for more, and
    /// given back a second while it does not.
    static let delayRiseRate = 0.2
    /// Time constant of the playhead's pull towards its target.
    static let catchUpTime: TimeInterval = 0.5
    static let delayFallRate = 0.05

    private var keyframes: [Keyframe] = []
    private var lagSamples: [(arrived: TimeInterval, sample: Double)] = []
    private var lateness: [(arrived: TimeInterval, late: Double)] = []
    /// Arrival time minus host time, at best over `lagWindow`.
    private var lag: Double?
    private var currentDelay: Double
    private var delayUpdatedAt: TimeInterval?
    /// Host time being drawn, and the local time it was last advanced.
    private var playhead: Double?
    private var playheadAt: TimeInterval?

    public init(
        stepDuration: Double = 1.0 / 120.0,
        maximumLead: TimeInterval = 0.2,
        renderDelay: TimeInterval = 0.05,
        maximumDelay: TimeInterval = 0.25,
        maximumSlew: Double = 0.12,
        resyncDistance: TimeInterval = 0.6
    ) {
        self.stepDuration = stepDuration
        self.maximumLead = maximumLead
        self.renderDelay = renderDelay
        self.maximumDelay = maximumDelay
        self.maximumSlew = maximumSlew
        self.resyncDistance = resyncDistance
        currentDelay = renderDelay
    }

    static let steadyDelay: TimeInterval = 0.05

    /// The steady-link delay for a link that jitters this much: the 50 ms
    /// floor plus the spread of the last few pings, so a jittery link starts
    /// with a buffer sized for it instead of finding out a stall at a time
    /// (the lateness rise is `delayRiseRate`, a fifth of a second a second).
    public static func baseDelay(jitterMilliseconds: Double) -> TimeInterval {
        let jitter = jitterMilliseconds.isFinite ? max(0, jitterMilliseconds) : 0
        return min(0.15, steadyDelay + jitter / 1000)
    }

    public var newest: TrackState? { keyframes.last?.state }

    /// The delay the field is drawn at, for the HUD.
    public var delay: TimeInterval { currentDelay }

    /// Real seconds on the host's clock: a slow-motion race books more of
    /// them per tick (`TrackState.slowSeconds`).
    private func hostTime(_ state: TrackState) -> Double { state.realSeconds(stepDuration: stepDuration) }

    public mutating func insert(_ state: TrackState, arrivedAt: TimeInterval) {
        let sample = arrivedAt - hostTime(state)
        if let lag, abs(sample - lag) >= 1 {
            // A new match, or a clock that moved: start the estimates over.
            lagSamples = []
            lateness = []
            keyframes = []
            playhead = nil
            self.lag = nil
        }
        if lag == nil {
            currentDelay = renderDelay
            delayUpdatedAt = arrivedAt
        }
        lagSamples.append((arrivedAt, sample))
        lagSamples.removeAll { arrivedAt - $0.arrived > Self.lagWindow }
        let best = lagSamples.reduce(Double.infinity) { min($0, $1.sample) }
        lag = best
        lateness.append((arrivedAt, max(0, sample - best)))
        lateness.removeAll { arrivedAt - $0.arrived > Self.latenessWindow }
        // Ping jitter and late snapshots often measure the same hiccup.
        // Cover the larger estimate once. At 30 Hz a single delayed burst
        // should use the short velocity run-on, not slow every rival for
        // the entire window. Repeated stalls still raise the 90th percentile.
        let sorted = lateness.map(\.late).sorted()
        let recurring = sorted[sorted.count - 1 - sorted.count / 10]
        let cushion = min(renderDelay, Self.steadyDelay)
        let wanted = min(maximumDelay, max(renderDelay, cushion + recurring))
        let since = max(0, arrivedAt - (delayUpdatedAt ?? arrivedAt))
        delayUpdatedAt = max(delayUpdatedAt ?? arrivedAt, arrivedAt)
        if wanted > currentDelay {
            currentDelay = min(wanted, currentDelay + Self.delayRiseRate * since)
        } else {
            currentDelay = max(wanted, currentDelay - Self.delayFallRate * since)
        }

        let frame = Keyframe(arrived: arrivedAt, state: state)
        if let last = keyframes.last, state.tick <= last.state.tick {
            guard !keyframes.contains(where: { $0.state.tick == state.tick }) else { return }
            let at = keyframes.firstIndex { $0.state.tick > state.tick } ?? keyframes.count
            keyframes.insert(frame, at: at)
        } else {
            keyframes.append(frame)
        }
        let horizon = state.tick > UInt64(1.5 / stepDuration) ? state.tick - UInt64(1.5 / stepDuration) : 0
        keyframes.removeAll { $0.state.tick < horizon }
        if keyframes.count > 24 { keyframes.removeFirst(keyframes.count - 24) }
    }

    /// Kept so a frame's calls read the same as before: the playhead eases
    /// itself in `shown`, so there is nothing left to decay.
    public mutating func decay(dt: Double) {}

    public mutating func reset() {
        keyframes = []
        lagSamples = []
        lateness = []
        lag = nil
        currentDelay = renderDelay
        delayUpdatedAt = nil
        playhead = nil
        playheadAt = nil
    }

    /// The field as drawn at local time `now`; `transit` is half the ping,
    /// the lead that puts it where the host has it rather than where it
    /// was when the packet left.
    public mutating func shown(at now: TimeInterval, transit: TimeInterval) -> TrackState? {
        guard let lag, !keyframes.isEmpty else { return nil }
        let target = now - lag + transit - currentDelay
        if var head = playhead, let at = playheadAt, abs(target - head) < resyncDistance {
            let elapsed = min(max(now - at, 0), 0.25)
            head += elapsed
            // A share of the error a frame, so a few milliseconds of
            // estimate noise bends the speed by a percent or two, and a
            // real shift of the target by up to `maximumSlew`.
            let error = target - head
            let slew = maximumSlew * elapsed
            head += min(max(error * min(1, elapsed / Self.catchUpTime), -slew), slew)
            playhead = head
        } else {
            playhead = target
        }
        playheadAt = now
        return field(at: playhead ?? target)
    }

    /// The field at host time `target`: between the two snapshots either
    /// side of it, or run on from the newest.
    private func field(at target: Double) -> TrackState {
        let last = keyframes[keyframes.count - 1]
        let lastTime = hostTime(last.state)
        if target >= lastTime || keyframes.count == 1 {
            var shown = last.state
            // Real seconds ahead of the newest snapshot, flown at its clock.
            let lead = last.state.phase == .countdown ? 0
                : min(max(0, target - lastTime), maximumLead) * last.state.timeScale
            for index in shown.cars.indices {
                shown.cars[index].position += shown.cars[index].velocity * lead
            }
            for index in shown.bolts.indices {
                shown.bolts[index].position += shown.bolts[index].velocity * lead
            }
            return shown
        }
        guard let after = keyframes.firstIndex(where: { hostTime($0.state) > target }), after > 0 else {
            return keyframes[0].state
        }
        let a = keyframes[after - 1].state
        let b = keyframes[after].state
        let span = hostTime(b) - hostTime(a)
        return Self.blend(a, b, span > 0 ? (target - hostTime(a)) / span : 1)
    }

    /// `b` with its ships and bolts slid `t` of the way back towards `a`.
    private static func blend(_ a: TrackState, _ b: TrackState, _ t: Double) -> TrackState {
        var shown = b
        let t = min(max(t, 0), 1)
        guard a.cars.count == b.cars.count else { return shown }
        for index in shown.cars.indices {
            let from = a.cars[index]
            let to = b.cars[index]
            shown.cars[index].position = from.position + (to.position - from.position) * t
            shown.cars[index].velocity = from.velocity + (to.velocity - from.velocity) * t
            shown.cars[index].heading = from.heading + remainder(to.heading - from.heading, 2 * .pi) * t
        }
        if a.bolts.count == b.bolts.count {
            for index in shown.bolts.indices where a.bolts[index].owner == b.bolts[index].owner {
                shown.bolts[index].position = a.bolts[index].position + (b.bolts[index].position - a.bolts[index].position) * t
            }
        }
        return shown
    }
}

/// Whether a GameKit table is worth keeping, and what to do with a mid-race
/// invite. GameKit-free so the empty-match hang and the ignored rejoin have
/// tests without a simulator.
public enum MatchDoor: Equatable, Sendable {
    /// An invite search (or an accepted invite) can arrive from GameKit as
    /// `[] · EXPECTING 0` before the other phone has connected. That used
    /// to hang if we configured it with no door to wait on; build 120 then
    /// rejected it at once and tore the match down while the invite was
    /// still out. Hold the table when we are still waiting on someone.
    public static func isHoldingForPlayers(role: OnlineMatchRole, outstandingInvites: Bool) -> Bool {
        outstandingInvites || role != .automatch
    }

    /// A truly empty automatch (nobody here, nobody expected, no invite out)
    /// should not be configured. An invite table with the same 0/0 counts
    /// must be kept until the door or the connect watch gives up.
    public static func shouldConfigure(players: Int, expected: Int, holdingForPlayers: Bool = false) -> Bool {
        players > 0 || expected > 0 || holdingForPlayers
    }

    /// Mid-race incoming invites used to be dropped (`RACE IN PROGRESS`).
    /// If this phone already has a table, add the sender and seat them at
    /// the next vote; otherwise the invite can open a new join.
    public static func seatMidRaceInviteAtNextVote(hasOpenTable: Bool) -> Bool {
        hasOpenTable
    }
}



/// The pilot's input preferences, locked online: every board steers the same
/// way (not inverted, full strength) and holds its own burn (no auto-thrust),
/// whatever its Settings say (Ian, 2026-12-15). Solo keeps the pilot's own.
public enum OnlineInputRules {
    public static let invertSteering = false
    public static let steeringStrength = 1.0
    public static let autoThrust = false

    public static func preferences(
        invertSteering: Bool,
        steeringStrength: Double,
        autoThrust: Bool,
        online: Bool
    ) -> (invertSteering: Bool, steeringStrength: Double, autoThrust: Bool) {
        online ? (Self.invertSteering, Self.steeringStrength, Self.autoThrust) : (invertSteering, steeringStrength, autoThrust)
    }
}
