import Foundation

/// Residuals of a `RaceSnapshot` against an acknowledged keyframe, sent
/// unreliable on wire v63. Every field a guest needs to rebuild the race is
/// here; the cars are Int32 residuals so a typical packet is much smaller
/// than a full keyframe. Overflow (a jump the residual cannot hold) means
/// the host sends another keyframe instead.
public struct SnapshotDelta: Codable, Equatable, Sendable {
    public var baseTick: UInt64
    public var race: Int
    public var tick: UInt64
    public var phase: RacePhase
    public var elapsed: Double
    public var timeScale: Float
    public var slowSeconds: Double
    public var lapsToWin: Int
    public var finishOrder: [UInt8]
    public var inputTicks: [UInt32]
    public var cars: [Int32]
    public var bolts: [Float]
    public var ropes: [Float]

    /// Per-field scales so a residual covers a short window of motion without
    /// wasting bits on packed integer words (laps, flags, sample index).
    static let scales: [Float] = [
        4096, 4096, 4096, 4096, 4096,
        4096, 256,
        256, 256,
        1, 1, 1,
        4096, 4096, 4096, 256,
        1, 4096, 1, 65536,
    ]

    init(
        baseTick: UInt64, race: Int, tick: UInt64, phase: RacePhase, elapsed: Double,
        timeScale: Float = 1, slowSeconds: Double = 0,
        lapsToWin: Int, finishOrder: [UInt8], inputTicks: [UInt32], cars: [Int32],
        bolts: [Float], ropes: [Float]
    ) {
        self.baseTick = baseTick
        self.race = race
        self.tick = tick
        self.phase = phase
        self.elapsed = elapsed
        self.timeScale = timeScale
        self.slowSeconds = slowSeconds
        self.lapsToWin = lapsToWin
        self.finishOrder = finishOrder
        self.inputTicks = inputTicks
        self.cars = cars
        self.bolts = bolts
        self.ropes = ropes
    }

    public init?(from snapshot: RaceSnapshot, base keyframe: RaceSnapshot) {
        guard snapshot.race == keyframe.race,
              snapshot.cars.count == keyframe.cars.count,
              snapshot.cars.count.isMultiple(of: RaceSnapshot.fieldsPerCar),
              let residual = Self.residual(from: keyframe.cars, to: snapshot.cars)
        else { return nil }
        baseTick = keyframe.tick
        race = snapshot.race
        tick = snapshot.tick
        phase = snapshot.phase
        elapsed = snapshot.elapsed
        timeScale = snapshot.timeScale
        slowSeconds = snapshot.slowSeconds
        lapsToWin = snapshot.lapsToWin
        finishOrder = snapshot.finishOrder
        inputTicks = snapshot.inputTicks
        cars = residual
        bolts = snapshot.bolts
        ropes = snapshot.ropes
    }

    public func applied(to keyframe: RaceSnapshot) -> RaceSnapshot? {
        guard keyframe.tick == baseTick,
              keyframe.race == race,
              keyframe.cars.count == cars.count
        else { return nil }
        var next = keyframe
        next.tick = tick
        next.phase = phase
        next.elapsed = elapsed
        next.timeScale = timeScale
        next.slowSeconds = slowSeconds
        next.lapsToWin = lapsToWin
        next.finishOrder = finishOrder
        next.inputTicks = inputTicks
        next.cars = Self.apply(cars, to: keyframe.cars)
        next.bolts = bolts
        next.ropes = ropes
        return next
    }

    static func residual(from base: [Float], to current: [Float]) -> [Int32]? {
        guard base.count == current.count else { return nil }
        var out: [Int32] = []
        out.reserveCapacity(current.count)
        for index in current.indices {
            let scale = scales[index % RaceSnapshot.fieldsPerCar]
            let delta = (current[index] - base[index]) * scale
            let rounded = delta.rounded()
            // Int32, not Int16: the packed integer words (stun and damage,
            // flags, the spin a bump leaves) change by thousands in one
            // step, and an Int16 residual refused them and forced a whole
            // keyframe every time (build 133's spin made that half of all
            // snapshots). A varint spends two or three bytes on them.
            guard rounded >= -2_147_483_648, rounded < 2_147_483_648 else { return nil }
            out.append(Int32(rounded))
        }
        return out
    }

    static func apply(_ residual: [Int32], to base: [Float]) -> [Float] {
        zip(base, residual).enumerated().map { index, pair in
            pair.0 + Float(pair.1) / scales[index % RaceSnapshot.fieldsPerCar]
        }
    }

    private enum CodingKeys: String, CodingKey {
        case baseTick = "k", race = "r", tick = "t", phase = "p", elapsed = "e"
        case lapsToWin = "l", finishOrder = "f", inputTicks = "i"
        case cars = "c", bolts = "b", ropes = "o"
        case timeScale = "s", slowSeconds = "w"
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(baseTick, forKey: .baseTick)
        try c.encode(race, forKey: .race)
        try c.encode(tick, forKey: .tick)
        try c.encode(phase, forKey: .phase)
        try c.encode(elapsed, forKey: .elapsed)
        try c.encode(timeScale, forKey: .timeScale)
        try c.encode(slowSeconds, forKey: .slowSeconds)
        try c.encode(lapsToWin, forKey: .lapsToWin)
        try c.encode(finishOrder, forKey: .finishOrder)
        try c.encode(WireBytes.pack(inputTicks), forKey: .inputTicks)
        try c.encode(WireBytes.pack(cars), forKey: .cars)
        try c.encode(WireBytes.pack(bolts.map(\.bitPattern)), forKey: .bolts)
        try c.encode(WireBytes.pack(ropes.map(\.bitPattern)), forKey: .ropes)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        baseTick = try c.decode(UInt64.self, forKey: .baseTick)
        race = try c.decode(Int.self, forKey: .race)
        tick = try c.decode(UInt64.self, forKey: .tick)
        phase = try c.decode(RacePhase.self, forKey: .phase)
        elapsed = try c.decode(Double.self, forKey: .elapsed)
        timeScale = try c.decode(Float.self, forKey: .timeScale)
        slowSeconds = try c.decode(Double.self, forKey: .slowSeconds)
        lapsToWin = try c.decode(Int.self, forKey: .lapsToWin)
        finishOrder = try c.decode([UInt8].self, forKey: .finishOrder)
        inputTicks = WireBytes.unpack(try c.decode(Data.self, forKey: .inputTicks))
        cars = WireBytes.unpack(try c.decode(Data.self, forKey: .cars))
        bolts = WireBytes.unpack(try c.decode(Data.self, forKey: .bolts)).map(Float.init(bitPattern:))
        ropes = WireBytes.unpack(try c.decode(Data.self, forKey: .ropes)).map(Float.init(bitPattern:))
        guard cars.count.isMultiple(of: RaceSnapshot.fieldsPerCar),
              bolts.count.isMultiple(of: 4),
              ropes.count.isMultiple(of: 4)
        else { throw WireProtocolError.malformed }
    }
}

/// Host policy: a keyframe first, then deltas against a keyframe the guest
/// has acked, with a fresh keyframe at least every `keyframeEvery` snapshots.
///
/// Build 133's logs showed every snapshot going out as a ~665 B keyframe
/// (19.5 KB/s against a 16 KB/s budget). The old policy kept one keyframe and
/// wanted its ack before the next snapshot (33 ms): any round trip longer than
/// one snapshot interval meant the ack always named a keyframe that had
/// already been replaced, so deltas never started. Now the host remembers the
/// last `ringSize` (16) keyframes it sent, bases deltas on the newest one that has
/// been acked, and keeps sending deltas against it while newer keyframes are
/// still on their way back. The guest keeps the same number of keyframes
/// (`SnapshotInbox`), so any base the host may name is one it still holds.
public struct SnapshotStream: Sendable {
    public static let keyframeEvery = 8
    /// The fewest snapshots between two keyframes once one has gone out, on
    /// every path (`nextWithinBudget`). Build 150's race 9 (SHARKBAIT, host
    /// OUT 13-20 KB/s against the 16 KB/s link budget, KEY 150 DELTA 0) is
    /// what an unanswered ack looks like: until the first ack the host sends
    /// every snapshot as a ~700 B keyframe, a round trip over the ring's
    /// 16 snapshots (about half a second) evicts the very keyframe being
    /// acked, and the flood never ends. At 1 keyframe in 4 (7.5 a second,
    /// ~5 KB/s of eight-car keyframes) the same 16-keyframe ring reaches back
    /// 64 snapshots, over two seconds: it outlives any round trip the link
    /// can still carry, so the first ack finds its keyframe and deltas start.
    public static let minimumKeyframeGap = 4
    /// Keyframes the host will base a delta on, and the guest keeps. Until
    /// the first ack the host sends a keyframe every snapshot, so the ring
    /// must reach back a whole round trip to still hold the one being
    /// acked: 16 snapshots is about 530 ms. Both ends use this number: a
    /// base the host names is among the newest `ringSize` it sent, so it is
    /// among the newest `ringSize` the guest received (the guest's are a
    /// subset of the host's, newest first).
    public static let ringSize = 16

    public enum Packet: Equatable, Sendable {
        case keyframe(RaceSnapshot)
        case delta(SnapshotDelta)
    }

    /// The newest keyframes sent, oldest first.
    private var sent: [RaceSnapshot] = []
    /// The newest acked keyframe's tick, always one in `sent`.
    private var ackedTick: UInt64?
    private var sinceKeyframe = 0

    public init() {}

    /// The packet for this snapshot with no cap on keyframes: every snapshot
    /// is a keyframe until a delta can be based. The host uses
    /// `nextWithinBudget`; this is the unpaced policy the budget tests compare to.
    public mutating func next(from snapshot: RaceSnapshot) -> Packet {
        decide(snapshot, paced: false) ?? .keyframe(snapshot)
    }

    /// The packet for this snapshot, or nil to skip it: a keyframe is never
    /// sent sooner than `minimumKeyframeGap` snapshots after the last one.
    /// Deltas are never held back. While nothing is acked (the first seconds,
    /// or a link slower than the ring) that is a keyframe every fourth
    /// snapshot and silence between, so the host stays inside the link budget
    /// and the guest still gets 7.5 snapshots a second to draw; the moment an
    /// ack lands, the stream is deltas again.
    public mutating func nextWithinBudget(from snapshot: RaceSnapshot) -> Packet? {
        decide(snapshot, paced: true)
    }

    private mutating func decide(_ snapshot: RaceSnapshot, paced: Bool) -> Packet? {
        if let last = sent.last, snapshot.race != last.race { reset() }
        if !sent.isEmpty { sinceKeyframe += 1 }
        if sinceKeyframe < Self.keyframeEvery,
           let ackedTick,
           let base = sent.first(where: { $0.tick == ackedTick }),
           let delta = SnapshotDelta(from: snapshot, base: base) {
            return .delta(delta)
        }
        if paced, !sent.isEmpty, sinceKeyframe < Self.minimumKeyframeGap { return nil }
        sent.append(snapshot)
        if sent.count > Self.ringSize { sent.removeFirst(sent.count - Self.ringSize) }
        // A base that fell out of the ring is no longer one the guest is
        // promised to hold.
        if let ackedTick, !sent.contains(where: { $0.tick == ackedTick }) { self.ackedTick = nil }
        sinceKeyframe = 0
        return .keyframe(snapshot)
    }

    /// The guest holds the keyframe at `tick`. Only a keyframe still in the
    /// ring counts, and only if it is newer than the one already trusted.
    public mutating func acknowledged(_ tick: UInt64) {
        guard sent.contains(where: { $0.tick == tick }) else { return }
        if let ackedTick, tick <= ackedTick { return }
        ackedTick = tick
    }

    /// Ticks of the keyframes a delta could be based on, for tests and logs.
    public var ringTicks: [UInt64] { sent.map(\.tick) }
    public var baseTick: UInt64? { ackedTick }

    public mutating func reset() {
        sent = []
        ackedTick = nil
        sinceKeyframe = 0
    }
}

/// Guest policy: keep the last `SnapshotStream.ringSize` keyframes, apply a
/// delta against the one it names, and ack each keyframe so the host may
/// send deltas against it.
public struct SnapshotInbox: Sendable {
    /// Oldest first, by tick.
    private var keyframes: [RaceSnapshot] = []

    public init() {}

    /// The newest keyframe held.
    public var keyframe: RaceSnapshot? { keyframes.last }

    public mutating func receiveKeyframe(_ snapshot: RaceSnapshot) -> RaceSnapshot {
        if let at = keyframes.firstIndex(where: { $0.tick == snapshot.tick }) {
            keyframes[at] = snapshot
        } else {
            let at = keyframes.firstIndex { $0.tick > snapshot.tick } ?? keyframes.count
            keyframes.insert(snapshot, at: at)
        }
        if keyframes.count > SnapshotStream.ringSize { keyframes.removeFirst(keyframes.count - SnapshotStream.ringSize) }
        return snapshot
    }

    /// Whether a delta's base is a keyframe this guest holds.
    public func hasBase(for delta: SnapshotDelta) -> Bool {
        keyframes.contains { $0.tick == delta.baseTick }
    }

    public func receiveDelta(_ delta: SnapshotDelta) -> RaceSnapshot? {
        guard let base = keyframes.first(where: { $0.tick == delta.baseTick }) else { return nil }
        return delta.applied(to: base)
    }

    public var ackTick: UInt64? { keyframe?.tick }

    public mutating func reset() {
        keyframes = []
    }
}

/// Snapshots a guest has received but not yet drawn. The newest is what the
/// guest reconciles against; the older ones still go to the interpolation
/// buffer, stamped with when they really arrived. Build 133 kept only the
/// newest and threw the rest away, so a frame that found two packets waiting
/// (a hitch, or Game Center delivering a pair) lost one: the guest saw about
/// 25 snapshots a second while the host sent 30.
public struct PendingSnapshots: Sendable {
    public struct Entry: Sendable, Equatable {
        public var snapshot: RaceSnapshot
        public var arrivedAt: TimeInterval

        public init(snapshot: RaceSnapshot, arrivedAt: TimeInterval) {
            self.snapshot = snapshot
            self.arrivedAt = arrivedAt
        }
    }

    /// More than this waiting means the guest stalled for most of a second;
    /// the oldest are not worth drawing.
    public static let capacity = 12

    private var entries: [Entry] = []

    public init() {}

    public var isEmpty: Bool { entries.isEmpty }
    public var count: Int { entries.count }

    public mutating func append(_ snapshot: RaceSnapshot, arrivedAt: TimeInterval) {
        entries.append(Entry(snapshot: snapshot, arrivedAt: arrivedAt))
        if entries.count > Self.capacity { entries.removeFirst(entries.count - Self.capacity) }
    }

    /// Everything waiting, oldest first; empties the queue.
    public mutating func drain() -> [Entry] {
        defer { entries = [] }
        return entries
    }

    public mutating func reset() { entries = [] }
}
