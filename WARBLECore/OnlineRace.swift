import Foundation
import simd

// Online racing over Game Center, kept free of GameKit so every decision in
// it runs under `swift test`. The host steps the one real engine with every
// pilot's input; guests send inputs and draw the host's snapshots.

// MARK: - Wire

public enum WirePayload: Codable, Equatable, Sendable {
    /// A pilot's pads, keyed by the car they fly on the host's grid. Pads
    /// from an earlier race are thrown away: their ticks would block the new
    /// race's.
    case input(seat: Int, race: Int, value: PlayerInput)
    /// Unreliable, ~30 Hz: where every ship is.
    case snapshot(RaceSnapshot)
    /// Reliable: laps, finishes, sparks and knocks, in host car indices.
    case events([TrackEvent])
    /// Reliable, only when a rail has bent since the last one.
    case rails(RailSnapshot)
    case ready
    /// The host's seating plan, Game Center player ID to car, and the whole
    /// race setup, so every board draws the same track and field.
    case seating(plan: [String: Int], tuning: TrackTuningSnapshot)
    case ping(nanoseconds: UInt64)
    /// Host to every board, reliable: the track vote so far and the count to
    /// the lights.
    case lobby(OnlineLobby)
    /// A pilot's pick for the next race.
    case vote(trackID: String)
    /// Host to every board, reliable: the vote is over, race on this setup.
    case go(race: Int, tuning: TrackTuningSnapshot)
}

public struct WireEnvelope: Codable, Equatable, Sendable {
    // 1: first online race.
    // 2: guests hook their race in `start()` (build 4). A build-3 phone
    // would freeze against it, so the handshake says so instead.
    /// 3: angled thrusters in the pads and the snapshot, the lobby vote, race
    /// numbers. Build 9 guests' pads could not be read by a newer host, so
    /// they watched their ship fly itself. Bump this whenever anything on the
    /// wire changes shape.
    public static let currentVersion: UInt16 = 3

    public var version: UInt16
    public var sequence: UInt64
    public var payload: WirePayload

    public init(version: UInt16 = WireEnvelope.currentVersion, sequence: UInt64, payload: WirePayload) {
        self.version = version
        self.sequence = sequence
        self.payload = payload
    }
}

public enum WireProtocolError: Error, Equatable, Sendable {
    case unsupportedVersion(UInt16)
    case malformed
}

public struct WireCodec: Sendable {
    /// Game Center's documented ceiling for one unreliable packet.
    public static let unreliableBudget = 1000

    public init() {}

    public func encode(_ envelope: WireEnvelope) throws -> Data {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        return try encoder.encode(envelope)
    }

    public func decode(_ data: Data) throws -> WireEnvelope {
        let envelope: WireEnvelope
        do {
            envelope = try PropertyListDecoder().decode(WireEnvelope.self, from: data)
        } catch {
            throw WireProtocolError.malformed
        }
        guard envelope.version == WireEnvelope.currentVersion else {
            throw WireProtocolError.unsupportedVersion(envelope.version)
        }
        return envelope
    }
}

// MARK: - Snapshots

/// Everything the scene, the HUD and the results card read, and nothing
/// else: no rails (they go separately, reliably) and no contact bookkeeping.
/// Cars are packed flat as Float32 so a full six-ship field stays well under
/// Game Center's unreliable packet ceiling.
public struct RaceSnapshot: Codable, Equatable, Sendable {
    static let fieldsPerCar = 12

    /// Which race of the match: a late packet from the last one is not drawn.
    public var race: Int
    public var tick: UInt64
    public var phase: RacePhase
    public var elapsed: Double
    public var lapsToWin: Int
    public var finishOrder: [UInt8]
    public var cars: [Float]

    public init(_ state: TrackState, race: Int = 0) {
        self.race = race
        tick = state.tick
        phase = state.phase
        elapsed = state.elapsed
        lapsToWin = state.lapsToWin
        finishOrder = state.finishOrder.map { UInt8(clamping: $0) }
        cars = state.cars.flatMap { car -> [Float] in
            [
                Float(car.position.x), Float(car.position.y),
                Float(car.velocity.x), Float(car.velocity.y),
                Float(car.heading), Float(car.damage),
                Float(car.lapProgress), Float(car.lapClock),
                Float(car.bestLapSeconds ?? -1), Float(car.finishSeconds ?? -1),
                Float(car.lapsCompleted),
                Float(car.sampleIndex * 32 + (car.thrusting ? 1 : 0) + (car.retroing ? 2 : 0)
                    + (car.veeringLeft ? 4 : 0) + (car.veeringRight ? 8 : 0) + (car.railContact ? 16 : 0)),
            ]
        }
    }

    public var carCount: Int { cars.count / Self.fieldsPerCar }

    /// The host's race rebuilt around the rails this guest last heard about.
    public func state(deformation: RailDeformation) -> TrackState {
        var built: [CarState] = []
        for index in 0 ..< carCount {
            let f = Array(cars[(index * Self.fieldsPerCar) ..< ((index + 1) * Self.fieldsPerCar)])
            let packed = Int(f[11])
            var car = CarState(
                position: SIMD2(Double(f[0]), Double(f[1])),
                heading: Double(f[4]),
                velocity: SIMD2(Double(f[2]), Double(f[3])),
                sampleIndex: packed >> 5,
                lapProgress: Double(f[6])
            )
            car.damage = Double(f[5])
            car.lapClock = Double(f[7])
            car.bestLapSeconds = f[8] < 0 ? nil : Double(f[8])
            car.finishSeconds = f[9] < 0 ? nil : Double(f[9])
            car.lapsCompleted = Int(f[10])
            car.thrusting = packed & 1 != 0
            car.retroing = packed & 2 != 0
            car.veeringLeft = packed & 4 != 0
            car.veeringRight = packed & 8 != 0
            car.railContact = packed & 16 != 0
            built.append(car)
        }
        var state = TrackState(cars: built, lapsToWin: lapsToWin, deformation: deformation)
        state.tick = tick
        state.phase = phase
        state.elapsed = elapsed
        state.finishOrder = finishOrder.map(Int.init)
        return state
    }
}

/// Every dent in both rails, sparse: only samples that have moved.
public struct RailSnapshot: Codable, Equatable, Sendable {
    public var revision: UInt64
    public var sampleCount: Int
    public var indices: [UInt16]
    public var left: [Float]
    public var right: [Float]

    public init(_ deformation: RailDeformation) {
        revision = deformation.revision
        sampleCount = deformation.left.count
        var indices: [UInt16] = []
        var left: [Float] = []
        var right: [Float] = []
        for index in deformation.left.indices where deformation.left[index] != 0 || deformation.right[index] != 0 {
            indices.append(UInt16(clamping: index))
            left.append(Float(deformation.left[index]))
            right.append(Float(deformation.right[index]))
        }
        self.indices = indices
        self.left = left
        self.right = right
    }

    public var deformation: RailDeformation {
        var l = Array(repeating: 0.0, count: sampleCount)
        var r = Array(repeating: 0.0, count: sampleCount)
        for (slot, index) in indices.enumerated() where Int(index) < sampleCount {
            l[Int(index)] = Double(left[slot])
            r[Int(index)] = Double(right[slot])
        }
        return RailDeformation(left: l, right: r, revision: revision)
    }
}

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
        if phase != .countdown {
            local.phase = cars[seat].finishSeconds == nil ? .racing : .finished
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
            case let .railStrike(car, position, severity, impactSpeed):
                local.append(.railStrike(car: map(car), position: position, severity: severity, impactSpeed: impactSpeed))
            case let .shipContact(first, second, position, severity):
                local.append(.shipContact(first: map(first), second: map(second), position: position, severity: severity))
            case let .lapCompleted(car, lap, seconds):
                local.append(.lapCompleted(car: map(car), lap: lap, seconds: seconds))
            case let .carFinished(car, place):
                local.append(.carFinished(car: map(car), place: place))
                if car == seat { local.append(.raceFinished(place: place)) }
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

    /// Every online race flies on the standard feel, not whatever the host's
    /// solo sliders happen to be set to -- only the format (track, laps,
    /// field size) and the host's cosmetic hull scale are theirs to choose.
    public static func raceTuning(_ tuning: TrackTuningSnapshot, pilots: Int) -> TrackTuningSnapshot {
        var race = TrackTuningSnapshot.defaults
        race.trackID = tuning.trackID
        race.laps = tuning.laps
        race.shipScale = tuning.shipScale
        race.rivalCount = min(TrackEngine.maximumRivals, max(tuning.rivalCount, pilots - 1))
        return race
    }

    /// True once every pilot in the plan other than the local one has sent
    /// `.ready`.
    public static func allPeersReady(seating: [String: Int], localID: String, readyPeers: Set<String>) -> Bool {
        let peers = seating.keys.filter { $0 != localID }
        return !peers.isEmpty && peers.allSatisfy(readyPeers.contains)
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

    /// The race this vote is for, counting from one.
    public var race: Int
    /// Game Center player ID to the track they picked.
    public var votes: [String: String]
    /// Until the lights, on the host's clock.
    public var secondsLeft: Int

    public init(race: Int, votes: [String: String] = [:], secondsLeft: Int = OnlineLobby.waitSeconds) {
        self.race = race
        self.votes = votes
        self.secondsLeft = secondsLeft
    }

    /// Votes per track, for tracks this build knows.
    public var tally: [String: Int] {
        votes.values.filter(TrackCatalog.contains).reduce(into: [:]) { $0[$1, default: 0] += 1 }
    }

    /// The tracks with the most votes, in catalog order. Empty with no votes.
    public var leaders: [String] {
        let tally = tally
        guard let top = tally.values.max() else { return [] }
        return TrackCatalog.blueprints.map(\.id).filter { tally[$0] == top }
    }

    /// Most votes wins; a tie is settled by `roll` (the host rolls it at
    /// random); no votes at all keeps `fallback`.
    public func winner(fallback: String, roll: Int) -> String {
        let leaders = leaders
        guard !leaders.isEmpty else { return fallback }
        return leaders[((roll % leaders.count) + leaders.count) % leaders.count]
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
    public private(set) var latest: PlayerInput?
    /// When `latest` arrived, on the receiver's own clock.
    public private(set) var receivedAt: TimeInterval = 0

    public init() {}

    @discardableResult
    public mutating func accept(_ input: PlayerInput, at time: TimeInterval) -> Bool {
        if let latest, input.tick <= latest.tick { return false }
        latest = input
        receivedAt = time
        return true
    }

    /// The pilot's last input, or nil once it is too old to fly by -- and a
    /// car with no input flies on autopilot, so a dead link hands the ship to
    /// a bot instead of holding a burn into the rail.
    public func current(at time: TimeInterval, expiringAfter timeout: TimeInterval) -> PlayerInput? {
        guard let latest, time - receivedAt < timeout else { return nil }
        return latest
    }

    public mutating func reset() {
        latest = nil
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

/// GameKit does not always say a pilot has gone: a backgrounded app or a
/// Wi-Fi handoff just stops the packets. Silence is the signal.
public struct PeerLivenessMonitor: Equatable, Sendable {
    public let silenceSeconds: TimeInterval
    private var lastHeard: [String: TimeInterval] = [:]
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
    }

    public mutating func reset() {
        lastHeard = [:]
        silent = []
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
/// Between snapshots each ship runs on along its velocity (a short way, so a
/// lost packet does not fling it); when a snapshot lands, the jump from what
/// was on screen is kept as an offset that decays over a few frames. A jump
/// bigger than `snapDistance` is a real correction and snaps.
public struct RaceSmoothing: Sendable {
    public var decayRate: Double
    public var snapDistance: Double
    public var maximumLead: TimeInterval
    private var offsets: [SIMD2<Double>] = []
    private var headingOffsets: [Double] = []

    public init(decayRate: Double = 12, snapDistance: Double = 0.3, maximumLead: TimeInterval = 0.12) {
        self.decayRate = decayRate
        self.snapDistance = snapDistance
        self.maximumLead = maximumLead
    }

    public mutating func capture(displayed: TrackState?, corrected: TrackState) {
        offsets = Array(repeating: .zero, count: corrected.cars.count)
        headingOffsets = Array(repeating: 0, count: corrected.cars.count)
        guard let displayed, displayed.cars.count == corrected.cars.count else { return }
        for index in corrected.cars.indices {
            let offset = displayed.cars[index].position - corrected.cars[index].position
            guard simd_length(offset) <= snapDistance else { continue }
            offsets[index] = offset
            headingOffsets[index] = remainder(displayed.cars[index].heading - corrected.cars[index].heading, 2 * .pi)
        }
    }

    public mutating func decay(dt: Double) {
        let factor = exp(-decayRate * max(0, dt))
        for index in offsets.indices {
            offsets[index] *= factor
            headingOffsets[index] *= factor
        }
    }

    public mutating func reset() {
        offsets = []
        headingOffsets = []
    }

    /// `age` is how long ago the snapshot arrived.
    public func apply(to state: TrackState, age: TimeInterval) -> TrackState {
        var shown = state
        let lead = state.phase == .countdown ? 0 : min(max(0, age), maximumLead)
        for index in shown.cars.indices {
            shown.cars[index].position += shown.cars[index].velocity * lead
            if offsets.indices.contains(index) {
                shown.cars[index].position += offsets[index]
                shown.cars[index].heading += headingOffsets[index]
            }
        }
        return shown
    }
}
