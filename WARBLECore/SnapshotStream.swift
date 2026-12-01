import Foundation

/// Residuals of a `RaceSnapshot` against an acknowledged keyframe, sent
/// unreliable on wire v63. Every field a guest needs to rebuild the race is
/// here; the cars are Int16 residuals so a typical packet is much smaller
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
    public var cars: [Int16]
    public var bolts: [Float]
    public var ropes: [Float]

    /// Per-field scales so an Int16 covers a short window of motion without
    /// wasting bits on packed integer words (laps, flags, sample index).
    static let scales: [Float] = [
        4096, 4096, 4096, 4096, 4096,
        4096, 256,
        256, 256,
        1, 1, 1,
        4096, 4096, 4096, 256,
    ]

    init(
        baseTick: UInt64, race: Int, tick: UInt64, phase: RacePhase, elapsed: Double,
        timeScale: Float = 1, slowSeconds: Double = 0,
        lapsToWin: Int, finishOrder: [UInt8], inputTicks: [UInt32], cars: [Int16],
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

    static func residual(from base: [Float], to current: [Float]) -> [Int16]? {
        guard base.count == current.count else { return nil }
        var out: [Int16] = []
        out.reserveCapacity(current.count)
        for index in current.indices {
            let scale = scales[index % RaceSnapshot.fieldsPerCar]
            let delta = (current[index] - base[index]) * scale
            let rounded = delta.rounded()
            guard rounded >= Float(Int16.min), rounded <= Float(Int16.max) else { return nil }
            out.append(Int16(rounded))
        }
        return out
    }

    static func apply(_ residual: [Int16], to base: [Float]) -> [Float] {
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

/// Host policy: a keyframe first, then deltas against it only after a guest
/// has acked that keyframe. Lost deltas are dropped; the host falls back to
/// a keyframe until a new ack arrives.
public struct SnapshotStream: Sendable {
    public static let keyframeEvery = 8

    public enum Packet: Equatable, Sendable {
        case keyframe(RaceSnapshot)
        case delta(SnapshotDelta)
    }

    private var lastKeyframe: RaceSnapshot?
    private var ackedTick: UInt64?
    private var sinceKeyframe = 0

    public init() {}

    public mutating func next(from snapshot: RaceSnapshot) -> Packet {
        if lastKeyframe != nil { sinceKeyframe += 1 }
        let needKeyframe = lastKeyframe == nil
            || ackedTick != lastKeyframe?.tick
            || sinceKeyframe >= Self.keyframeEvery
            || snapshot.race != lastKeyframe?.race
        if !needKeyframe, let key = lastKeyframe, let delta = SnapshotDelta(from: snapshot, base: key) {
            return .delta(delta)
        }
        lastKeyframe = snapshot
        ackedTick = nil
        sinceKeyframe = 0
        return .keyframe(snapshot)
    }

    public mutating func acknowledged(_ tick: UInt64) {
        if lastKeyframe?.tick == tick { ackedTick = tick }
    }

    public mutating func reset() {
        lastKeyframe = nil
        ackedTick = nil
        sinceKeyframe = 0
    }
}

/// Guest policy: keep the last keyframe, apply a delta only when it names
/// that keyframe, and ack the keyframe so the host may send deltas.
public struct SnapshotInbox: Sendable {
    public private(set) var keyframe: RaceSnapshot?

    public init() {}

    public mutating func receiveKeyframe(_ snapshot: RaceSnapshot) -> RaceSnapshot {
        keyframe = snapshot
        return snapshot
    }

    public mutating func receiveDelta(_ delta: SnapshotDelta) -> RaceSnapshot? {
        guard let keyframe else { return nil }
        return delta.applied(to: keyframe)
    }

    public var ackTick: UInt64? { keyframe?.tick }

    public mutating func reset() {
        keyframe = nil
    }
}
