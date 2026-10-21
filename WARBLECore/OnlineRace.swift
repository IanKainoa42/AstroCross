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
    /// Reliable, about once a second: the ruts carved since the last one.
    case ruts(RutSnapshot)
    case ready
    /// Said by every board the moment it joins a table, before any seating:
    /// the envelope's version is the point, so a pilot on another build is
    /// turned away at the door rather than seated and lost at the lights.
    case hello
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
    case go(race: Int, tuning: TrackTuningSnapshot, series: GrandPrix)
    /// A pilot's hull, by their car on the host's grid. Every board says its
    /// own with the handshake, and again if the hangar changes it at the
    /// table, so every phone draws the ship its pilot chose or bought.
    case profile(seat: Int, hull: Hull)
}

public struct WireEnvelope: Codable, Equatable, Sendable {
    // 1: first online race.
    // 2: guests hook their race in `start()` (build 4). A build-3 phone
    // would freeze against it, so the handshake says so instead.
    /// 3: angled thrusters in the pads and the snapshot, the lobby vote, race
    /// numbers. Build 9 guests' pads could not be read by a newer host, so
    /// they watched their ship fly itself. Bump this whenever anything on the
    /// wire changes shape.
    /// 4: the snapshot, the rails and the ruts carry, per car, the tick of
    /// that pilot's pads the host had flown when they were sent, so guests
    /// can predict their own ship and reconcile; the ruts go on the wire at
    /// all (build 21).
    /// 5: bump bolts and gravity ropes; the angled thrusters are gone from
    /// the pads and the snapshot.
    /// 7: the tuning carries berm hold, rail hold and rail scrape; a berm holds
    /// the ship rather than the nose, so an older peer would fly different
    /// physics on the same grid.
    /// 8: a berm no longer presses or smooths its rail, so every built-in
    /// with berms has different rails under the same id.
    /// 9: decoupled rotation (no lateral friction on coast), heavy bolts, 
    /// charge-cast lasso (fire on release).
    /// 11: an inside berm on a straight holds the middle of the road; before
    /// it only ever held a corner's inside line.
    /// 12: the Grand Prix. The lobby and the go carry the series table; the
    /// tuning carries the race count.
    /// 13: every pilot's hull rides the wire (`profile`); before, hulls
    /// followed car numbers and the hangar did not exist.
    /// 14: rhythm pockets are free pins with chicanes and tosses, inside
    /// berms are drawn anywhere across the road, and islands stand on it --
    /// all in the track, and all flown by the engine.
    /// 15: Crossover and The Claw reshaped; Warble, Shark Bait, Treble Cliffs,
    /// Bristler and Led Tasso added to the built-ins that race online; drawn
    /// inside lines smoothed.
    /// 16: `hello`, so a pilot on another build is found before the grid.
    /// 18: Crash Out (the tuning's `crashOutMode`, a wrecked bit in the
    /// snapshot, `carWrecked`), a longer, wider, faster rope and a heavier
    /// bolt.
    /// 19: Crash Out takes any hard hit, rails included, and says how close
    /// each one came (`impact`).
    /// 20: the host's Crash Out limits ride the race setup.
    /// 21: rail glance angle and head-on speed kept in the setup.
    /// 24: start lights with a random hold, graded launches (`launch`), a
    /// weapons-cold start, and a spread, standings-ordered grid -- an older
    /// peer would seat the field and time the green differently.
    /// Spin rides in twelve bits, not eight.
    /// 25: the same rope input now casts on press at full reach and a second
    /// press releases; mixing with charge-on-release peers would disagree.
    /// 26: Omega and The Claw reshaped -- an older peer races other rails.
    /// 27: snapshots pack and compress numeric arrays and carry rail offset.
    /// 28: weapons refire at 0.5 s, not 0.4; a guest predicting at the old
    /// rate would see shots the host never fired.
    /// 29: the host re-sends `.seating` mid-match to seat a late or returning
    /// pilot; an older guest ignores it and races a different field.
    /// 30: Floopfinity joins the built-ins.
    /// 31: Omega reshaped again -- an older peer races other rails.
    /// 32: Kraken joins the built-ins; damage rides in the laps word.
    // v33: Itzakadoozie joins the built-in catalog; every peer must have it.
    /// 34: laps 0 means auto, by track length -- an older peer would race none.
    /// 35: launches carry their reaction and every ship is paid by it, a
    /// jump start floods until it is pumped back (`.relit`), bolts 20%
    /// lighter, refire 0.65 s, one-letter snapshot keys.
    /// 36: rails go as dents since the last packet, rails and ruts as raw
    /// bytes -- an older peer would read deltas as the whole rail.
    /// 39: the rope is a held tractor beam with a narrow cone, and coasting
    /// carries no drag -- an older peer flies other physics.
    public static let currentVersion: UInt16 = 39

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
        let data = try encoder.encode(envelope)
        if case .snapshot = envelope.payload {
            // The maximum field includes eleven ships, bolts and ropes.
            // Lossless compression keeps that snapshot under Game Center's
            // ceiling without dropping ships or quantizing their motion.
            return Data([0x41, 0x43, 0x32, 0x37]) + (try (data as NSData).compressed(using: .lzfse) as Data)
        }
        return data
    }

    public func decode(_ data: Data) throws -> WireEnvelope {
        let envelope: WireEnvelope
        do {
            let payload: Data
            if data.starts(with: [0x41, 0x43, 0x32, 0x37]) {
                payload = try (Data(data.dropFirst(4)) as NSData).decompressed(using: .lzfse) as Data
            } else {
                payload = data
            }
            envelope = try PropertyListDecoder().decode(WireEnvelope.self, from: payload)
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

/// Everything the scene, the HUD and the results card read, plus the little
/// bookkeeping a guest needs to fly its own ship on from it (the strike
/// cooldown, the rut it is in); no rails or ruts, which go separately,
/// reliably. Cars are packed flat as Float32 so a full six-ship field stays
/// well under Game Center's unreliable packet ceiling.
public struct RaceSnapshot: Codable, Equatable, Sendable {
    static let fieldsPerCar = 14

    /// Which race of the match: a late packet from the last one is not drawn.
    public var race: Int
    public var tick: UInt64
    public var phase: RacePhase
    public var elapsed: Double
    public var lapsToWin: Int
    public var finishOrder: [UInt8]
    public var cars: [Float]
    /// Per car, the tick of that pilot's own pads the host had flown by
    /// `tick`: what a guest's `ShipPredictor` reconciles against. Zero for
    /// the host's car and for bots, whose pads never cross the wire.
    public var inputTicks: [UInt32]
    /// Bolts in flight, flat: x, y, vx, vy. Whose they are stays with the
    /// host: nothing a guest draws depends on it, and the packet is tight.
    public var bolts: [Float]
    public var ropes: [Float]

    public init(_ state: TrackState, race: Int = 0, inputTicks: [Int: UInt64] = [:]) {
        self.race = race
        tick = state.tick
        phase = state.phase
        elapsed = state.elapsed
        lapsToWin = state.lapsToWin
        finishOrder = state.finishOrder.map { UInt8(clamping: $0) }
        self.inputTicks = AcknowledgedTicks.packed(inputTicks, cars: state.cars.count)
        bolts = state.bolts.flatMap { bolt -> [Float] in
            [Float(bolt.position.x), Float(bolt.position.y), Float(bolt.velocity.x), Float(bolt.velocity.y)]
        }
        ropes = state.ropes.flatMap { rope -> [Float] in
            switch rope.target {
            case .car(let target):
                return [Float(rope.owner), 0, Float(target), 0]
            case .wall(let anchor):
                return [Float(rope.owner), 1, Float(anchor.x), Float(anchor.y)]
            }
        }
        cars = state.cars.flatMap { car -> [Float] in
            [
                Float(car.position.x), Float(car.position.y),
                Float(car.velocity.x), Float(car.velocity.y),
                Float(car.heading),
                Float(car.lapProgress), Float(car.lapClock),
                Float(car.bestLapSeconds ?? -1), Float(car.finishSeconds ?? -1),
                // Laps (under 64) and damage in thousandths share a word: a
                // float of its own cost ~2 bytes a ship even compressed, and
                // with hull damage on by default (wire v32) a full field ran
                // past 1000 bytes.
                Float(min(63, max(0, car.lapsCompleted))
                    + 64 * Int((min(1, max(0, car.damage)) * 1000).rounded())),
                Float(car.sampleIndex * 32 + (car.thrusting ? 1 : 0) + (car.retroing ? 2 : 0)
                    + (car.wrecked ? 4 : 0) + (car.railContact ? 16 : 0)),
                // What the next tick's physics reads besides the motion: the
                // strike cooldown (under 16), the rut wobble left (under 64),
                // whether the ship is in a rut and which way it wobbles, and
                // the spin a bolt left it with, in sixteenths of a radian a
                // second either side of 2048. Twelve bits, so the whole word
                // stays under 2^24 and a Float carries it exactly; eight bits
                // clipped at 8 rad/s, under a fresh bolt hit's `boltSpin`.
                Float(min(15, car.strikeCooldown) + 16 * min(63, car.rutWobbleTicks)
                    + (car.inRut ? 1024 : 0) + (car.rutWobbleSign >= 0 ? 2048 : 0)
                    + 4096 * Int(max(0, min(4095, (car.spin * 16).rounded() + 2048)))),
                Float(car.rutWobbleIntensity),
                Float(car.railOffset),
            ]
        }
    }

    // One-letter keys: a plist stores each key once and short unique text
    // barely compresses, so this is ~50 bytes off every snapshot whatever
    // the race looks like (a full omega field sat on the 1000 ceiling).
    private enum CodingKeys: String, CodingKey {
        case race = "r", tick = "t", phase = "p", elapsed = "e", lapsToWin = "l"
        case finishOrder = "f", cars = "c", inputTicks = "i", bolts = "b", ropes = "o"
    }

    // Binary plists store each array number as a separate object. Pack the
    // 32-bit words explicitly so size does not depend on value deduplication.
    private static func packed(_ words: [UInt32]) -> Data {
        var data = Data(capacity: words.count * 4)
        for word in words {
            var littleEndian = word.littleEndian
            withUnsafeBytes(of: &littleEndian) { data.append(contentsOf: $0) }
        }
        return data
    }

    private static func unpacked(_ data: Data) throws -> [UInt32] {
        guard data.count.isMultiple(of: 4) else { throw WireProtocolError.malformed }
        let bytes = Array(data)
        return stride(from: 0, to: bytes.count, by: 4).map { i in
            UInt32(bytes[i]) | UInt32(bytes[i + 1]) << 8
                | UInt32(bytes[i + 2]) << 16 | UInt32(bytes[i + 3]) << 24
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(race, forKey: .race)
        try c.encode(tick, forKey: .tick)
        try c.encode(phase, forKey: .phase)
        try c.encode(elapsed, forKey: .elapsed)
        try c.encode(lapsToWin, forKey: .lapsToWin)
        try c.encode(finishOrder, forKey: .finishOrder)
        try c.encode(Self.packed(cars.map(\.bitPattern)), forKey: .cars)
        try c.encode(Self.packed(inputTicks), forKey: .inputTicks)
        try c.encode(Self.packed(bolts.map(\.bitPattern)), forKey: .bolts)
        try c.encode(Self.packed(ropes.map(\.bitPattern)), forKey: .ropes)
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        race = try c.decode(Int.self, forKey: .race)
        tick = try c.decode(UInt64.self, forKey: .tick)
        phase = try c.decode(RacePhase.self, forKey: .phase)
        elapsed = try c.decode(Double.self, forKey: .elapsed)
        lapsToWin = try c.decode(Int.self, forKey: .lapsToWin)
        finishOrder = try c.decode([UInt8].self, forKey: .finishOrder)
        cars = try Self.unpacked(c.decode(Data.self, forKey: .cars)).map(Float.init(bitPattern:))
        inputTicks = try Self.unpacked(c.decode(Data.self, forKey: .inputTicks))
        bolts = try Self.unpacked(c.decode(Data.self, forKey: .bolts)).map(Float.init(bitPattern:))
        ropes = try Self.unpacked(c.decode(Data.self, forKey: .ropes)).map(Float.init(bitPattern:))
        guard cars.count.isMultiple(of: Self.fieldsPerCar),
              bolts.count.isMultiple(of: 4), ropes.count.isMultiple(of: 4) else {
            throw WireProtocolError.malformed
        }
    }

    public var carCount: Int { cars.count / Self.fieldsPerCar }

    /// The tick of `car`'s own pads the host had flown, in the host's
    /// numbering; nil when the host had none of them yet.
    public func inputTick(forCar car: Int) -> UInt64? {
        AcknowledgedTicks.tick(inputTicks, forCar: car)
    }

    /// The host's race rebuilt around the rails and ruts this guest last
    /// heard about.
    public func state(deformation: RailDeformation, rutMap: TrackRutMap? = nil) -> TrackState {
        var built: [CarState] = []
        for index in 0 ..< carCount {
            let f = Array(cars[(index * Self.fieldsPerCar) ..< ((index + 1) * Self.fieldsPerCar)])
            let packed = Int(f[10])
            let bookkeeping = Int(f[11])
            var car = CarState(
                position: SIMD2(Double(f[0]), Double(f[1])),
                heading: Double(f[4]),
                velocity: SIMD2(Double(f[2]), Double(f[3])),
                sampleIndex: packed >> 5,
                lapProgress: Double(f[5])
            )
            let laps = Int(f[9])
            car.lapsCompleted = laps & 63
            car.damage = Double(laps >> 6) / 1000
            car.lapClock = Double(f[6])
            car.bestLapSeconds = f[7] < 0 ? nil : Double(f[7])
            car.finishSeconds = f[8] < 0 ? nil : Double(f[8])
            car.thrusting = packed & 1 != 0
            car.retroing = packed & 2 != 0
            car.wrecked = packed & 4 != 0
            car.railContact = packed & 16 != 0
            car.strikeCooldown = bookkeeping & 15
            car.rutWobbleTicks = (bookkeeping >> 4) & 63
            car.inRut = bookkeeping & 1024 != 0
            car.rutWobbleSign = bookkeeping & 2048 != 0 ? 1 : -1
            car.spin = Double((bookkeeping >> 12) - 2048) / 16
            car.rutWobbleIntensity = Double(f[12])
            car.railOffset = Double(f[13])
            built.append(car)
        }
        var state = TrackState(cars: built, lapsToWin: lapsToWin, deformation: deformation, rutMap: rutMap)
        state.tick = tick
        state.phase = phase
        state.elapsed = elapsed
        state.finishOrder = finishOrder.map(Int.init)
        state.bolts = stride(from: 0, to: bolts.count - 3, by: 4).map { at in
            Bolt(
                owner: -1,
                position: SIMD2(Double(bolts[at]), Double(bolts[at + 1])),
                velocity: SIMD2(Double(bolts[at + 2]), Double(bolts[at + 3])),
                sampleIndex: 0,
                ticksLeft: 0
            )
        }
        state.ropes = stride(from: 0, to: ropes.count - 3, by: 4).map { at in
            let owner = Int(ropes[at])
            let type = Int(ropes[at + 1])
            if type == 0 {
                return Rope(owner: owner, target: .car(Int(ropes[at + 2])), ticksLeft: 0)
            } else {
                return Rope(owner: owner, target: .wall(SIMD2<Double>(Double(ropes[at + 2]), Double(ropes[at + 3]))), ticksLeft: 0)
            }
        }
        return state
    }
}

/// Every dent in both rails, sparse: only samples that have moved.
/// Per host car, the tick of that pilot's own pads the host had flown when
/// a packet went out, packed for the wire: zero for the host's car and for
/// bots, whose pads never cross it. A guest's `ShipPredictor` reads its own
/// car's to know which of its ticks the packet already reflects.
enum AcknowledgedTicks {
    static func packed(_ ticks: [Int: UInt64], cars: Int? = nil) -> [UInt32] {
        let count = cars ?? ((ticks.keys.max() ?? -1) + 1)
        return (0 ..< max(0, count)).map { UInt32(clamping: ticks[$0] ?? 0) }
    }

    static func tick(_ packed: [UInt32], forCar car: Int) -> UInt64? {
        guard packed.indices.contains(car), packed[car] > 0 else { return nil }
        return UInt64(packed[car])
    }
}

/// The rails dented since the last one of these: only the samples that
/// moved. Dents only ever deepen, so a guest's rails are the sum of them,
/// reliable and in order. Sending every dent four times a second grew with
/// the race -- past 100 KB a packet late on Serpent, over Game Center's
/// reliable ceiling, and the backlog held up the pads behind it (wire v36).
public struct RailSnapshot: Codable, Equatable, Sendable {
    public var revision: UInt64
    public var sampleCount: Int
    public var indices: [UInt16]
    public var left: [Float]
    public var right: [Float]
    /// Per host car, the tick of that pilot's pads whose dents are in here.
    public var inputTicks: [UInt32]

    /// The samples of `deformation` that read differently from `previous`;
    /// every dented sample when there is no previous.
    public init(_ deformation: RailDeformation, since previous: RailDeformation? = nil, inputTicks: [Int: UInt64] = [:]) {
        revision = deformation.revision
        sampleCount = deformation.left.count
        self.inputTicks = AcknowledgedTicks.packed(inputTicks)
        let before = previous?.left.count == deformation.left.count ? previous : nil
        var indices: [UInt16] = []
        var left: [Float] = []
        var right: [Float] = []
        for index in deformation.left.indices {
            let l = Float(deformation.left[index])
            let r = Float(deformation.right[index])
            let was = before.map { (Float($0.left[index]), Float($0.right[index])) } ?? (0, 0)
            guard l != was.0 || r != was.1 else { continue }
            indices.append(UInt16(clamping: index))
            left.append(l)
            right.append(r)
        }
        self.indices = indices
        self.left = left
        self.right = right
    }

    public var isEmpty: Bool { indices.isEmpty }

    /// The tick of `car`'s own pads the host had flown when it sent these
    /// rails, in the host's numbering; nil when it had none of them yet.
    public func inputTick(forCar car: Int) -> UInt64? {
        AcknowledgedTicks.tick(inputTicks, forCar: car)
    }

    /// `rails` with these samples written over it, at this revision.
    public func applied(to rails: RailDeformation) -> RailDeformation {
        var l = rails.left.count == sampleCount ? rails.left : Array(repeating: 0.0, count: sampleCount)
        var r = rails.right.count == sampleCount ? rails.right : Array(repeating: 0.0, count: sampleCount)
        for (slot, index) in indices.enumerated() where Int(index) < sampleCount && slot < left.count && slot < right.count {
            l[Int(index)] = Double(left[slot])
            r[Int(index)] = Double(right[slot])
        }
        return RailDeformation(left: l, right: r, revision: revision)
    }

    /// The rails this alone describes: straight wherever it says nothing.
    public var deformation: RailDeformation {
        applied(to: RailDeformation(sampleCount: sampleCount))
    }

    // Raw bytes, not a plist number per value: a number costs a plist
    // three or four times its own size.
    private enum CodingKeys: String, CodingKey { case v, n, i, l, r, t }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        revision = try c.decode(UInt64.self, forKey: .v)
        sampleCount = try c.decode(Int.self, forKey: .n)
        guard (0 ... WireBytes.maxSamples).contains(sampleCount) else {
            throw DecodingError.dataCorruptedError(forKey: .n, in: c, debugDescription: "sample count out of range")
        }
        indices = WireBytes.unpack(try c.decode(Data.self, forKey: .i))
        left = WireBytes.unpack(try c.decode(Data.self, forKey: .l))
        right = WireBytes.unpack(try c.decode(Data.self, forKey: .r))
        inputTicks = try c.decode([UInt32].self, forKey: .t)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(revision, forKey: .v)
        try c.encode(sampleCount, forKey: .n)
        try c.encode(WireBytes.pack(indices), forKey: .i)
        try c.encode(WireBytes.pack(left), forKey: .l)
        try c.encode(WireBytes.pack(right), forKey: .r)
        try c.encode(inputTicks, forKey: .t)
    }
}

/// Fixed-width numbers to and from little-endian bytes, for the wire.
enum WireBytes {
    static func pack<T: FixedWidthInteger>(_ values: [T]) -> Data {
        var data = Data(capacity: values.count * MemoryLayout<T>.size)
        for value in values { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        return data
    }

    static func unpack<T: FixedWidthInteger>(_ data: Data) -> [T] {
        let size = MemoryLayout<T>.size
        let bytes = [UInt8](data)
        return stride(from: 0, to: bytes.count - size + 1, by: size).map { start in
            var value: T = 0
            for offset in 0 ..< size { value |= T(truncatingIfNeeded: bytes[start + offset]) << (8 * offset) }
            return value
        }
    }

    /// Ascending indices as (start, count) pairs, 32 and 16 bits.
    static func runs(_ indices: [UInt32]) -> Data {
        var pairs: [(UInt32, UInt16)] = []
        for index in indices {
            if let last = pairs.last, last.1 < UInt16.max, index == last.0 &+ UInt32(last.1) {
                pairs[pairs.count - 1].1 += 1
            } else {
                pairs.append((index, 1))
            }
        }
        var data = Data(capacity: pairs.count * 6)
        for (start, count) in pairs {
            data.append(pack([start]))
            data.append(pack([count]))
        }
        return data
    }

    /// The most samples a track sent over the wire may claim; a peer's
    /// count sizes arrays on this end, so it is checked before any are made.
    static let maxSamples = 1 << 16

    /// The indices `runs` packed, or nil when they come to more than
    /// `limit`: six bytes can ask for 65,535 of them, so a bad peer could
    /// otherwise make a few kilobytes cost gigabytes.
    static func expandRuns(_ data: Data, limit: Int) -> [UInt32]? {
        let bytes = [UInt8](data)
        var total = 0
        var at = 0
        while at + 6 <= bytes.count {
            total += Int((unpack(Data(bytes[at + 4 ..< at + 6])) as [UInt16])[0])
            guard total <= limit else { return nil }
            at += 6
        }
        var indices: [UInt32] = []
        indices.reserveCapacity(total)
        at = 0
        while at + 6 <= bytes.count {
            let start: UInt32 = unpack(Data(bytes[at ..< at + 4]))[0]
            let count: UInt16 = unpack(Data(bytes[at + 4 ..< at + 6]))[0]
            indices.append(contentsOf: (0 ..< UInt32(count)).map { start &+ $0 })
            at += 6
        }
        return indices
    }

    static func pack(_ values: [Float]) -> Data { pack(values.map(\.bitPattern)) }

    static func unpack(_ data: Data) -> [Float] {
        (unpack(data) as [UInt32]).map(Float.init(bitPattern:))
    }
}

/// The ruts carved since the last one of these: only the bins whose wear
/// changed, each in sixteen bits. Reliable and in order, so a guest's map
/// is the sum of them. A guest flies its predicted ship over this copy and
/// draws it; the host's own map stays exact. Sixteen bits, not eight: a
/// groove starts to steer past a fixed depth, and a coarser copy could sit
/// on the other side of that line from the host's while the guest carves
/// its own wear on top.
public struct RutSnapshot: Codable, Equatable, Sendable {
    /// How often the host sends what the field carved. Half a second since
    /// Omega's reshape (wire v31): a full second of a full field there ran
    /// ~78 KB, too near Game Center's 87 KB reliable ceiling.
    public static let interval: Double = 0.5
    /// Wear tops out here in the map; the full sixteen bits span it.
    static let fullWear: Float = 1.5
    static let fullLevel = Float(UInt16.max)

    public var revision: UInt64
    public var sampleCount: Int
    public var indices: [UInt32]
    public var wear: [UInt16]
    /// Per host car, the tick of that pilot's pads whose wear is in here.
    public var inputTicks: [UInt32]

    /// The bins of `rutMap` that read differently from `previous`; every
    /// worn bin when there is no previous.
    public init(_ rutMap: TrackRutMap, since previous: TrackRutMap? = nil, inputTicks: [Int: UInt64] = [:]) {
        revision = rutMap.revision
        sampleCount = rutMap.sampleCount
        self.inputTicks = AcknowledgedTicks.packed(inputTicks)
        let before = previous?.sampleCount == rutMap.sampleCount ? previous?.wear : nil
        var indices: [UInt32] = []
        var wear: [UInt16] = []
        for (index, level) in rutMap.wear.enumerated() {
            let quantized = Self.level(level)
            let sent = before.map { index < $0.count ? Self.level($0[index]) : 0 } ?? 0
            guard quantized != sent else { continue }
            indices.append(UInt32(clamping: index))
            wear.append(quantized)
        }
        self.indices = indices
        self.wear = wear
    }

    public var isEmpty: Bool { indices.isEmpty }

    // Raw bytes, as the rails, and the bins as runs: a ship wears a strip of
    // neighbours at once, so a run's start and length beat an index a bin.
    private enum CodingKeys: String, CodingKey { case v, n, i, w, t }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        revision = try c.decode(UInt64.self, forKey: .v)
        sampleCount = try c.decode(Int.self, forKey: .n)
        guard (0 ... WireBytes.maxSamples).contains(sampleCount) else {
            throw DecodingError.dataCorruptedError(forKey: .n, in: c, debugDescription: "sample count out of range")
        }
        wear = WireBytes.unpack(try c.decode(Data.self, forKey: .w))
        guard let indices = WireBytes.expandRuns(try c.decode(Data.self, forKey: .i), limit: wear.count),
              indices.count == wear.count else {
            throw DecodingError.dataCorruptedError(forKey: .i, in: c, debugDescription: "runs do not match the wear")
        }
        self.indices = indices
        inputTicks = try c.decode([UInt32].self, forKey: .t)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(revision, forKey: .v)
        try c.encode(sampleCount, forKey: .n)
        try c.encode(WireBytes.runs(indices), forKey: .i)
        try c.encode(WireBytes.pack(wear), forKey: .w)
        try c.encode(inputTicks, forKey: .t)
    }

    /// The tick of `car`'s own pads the host had flown when it sent these
    /// ruts, in the host's numbering; nil when it had none of them yet.
    public func inputTick(forCar car: Int) -> UInt64? {
        AcknowledgedTicks.tick(inputTicks, forCar: car)
    }

    static func level(_ wear: Float) -> UInt16 {
        UInt16(clamping: Int((max(0, min(wear, fullWear)) / fullWear * fullLevel).rounded()))
    }

    /// `rutMap` with these bins written over it, at this revision.
    public func applied(to rutMap: TrackRutMap) -> TrackRutMap {
        var levels = rutMap.sampleCount == sampleCount
            ? rutMap.wear
            : Array(repeating: Float(0), count: max(1, sampleCount * TrackRutMap.binCount))
        for (slot, index) in indices.enumerated() where Int(index) < levels.count && slot < wear.count {
            levels[Int(index)] = Float(wear[slot]) / Self.fullLevel * Self.fullWear
        }
        return TrackRutMap(sampleCount: sampleCount, wear: levels, revision: revision)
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
        for at in local.bolts.indices where bolts[at].owner >= 0 {
            local.bolts[at].owner = OnlineSeating.localCar(bolts[at].owner, seat: seat)
        }
        for at in local.ropes.indices {
            local.ropes[at].owner = OnlineSeating.localCar(ropes[at].owner, seat: seat)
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

    /// Every online race flies on the standard feel, not whatever the host's
    /// solo sliders happen to be set to -- only the format (track, laps,
    /// field size) and the host's cosmetic hull scale are theirs to choose.
    /// A host sitting on a custom track races the first built-in instead:
    /// customs stay solo, since no guest has one to draw.
    public static func raceTuning(_ tuning: TrackTuningSnapshot, pilots: Int) -> TrackTuningSnapshot {
        var race = TrackTuningSnapshot.defaults
        race.trackID = TrackCatalog.racesOnline(tuning.trackID) ? tuning.trackID : TrackCatalog.builtInBlueprints[0].id
        race.laps = tuning.laps
        race.races = tuning.races
        race.shipScale = tuning.shipScale
        race.crashOutMode = tuning.crashOutMode
        race.crashOutWallSpeed = tuning.crashOutWallSpeed
        race.crashOutShipSpeed = tuning.crashOutShipSpeed
        race.rivalCount = min(TrackEngine.maximumRivals, max(tuning.rivalCount, pilots - 1))
        return race
    }

    /// Why a guest can't race the setup the host sent, if it can't: a track
    /// this build doesn't have is refused, never swapped for another one
    /// while the host's ships fly the real one.
    public static func refusal(of tuning: TrackTuningSnapshot, hostName: String) -> ConnectionFailureReason? {
        TrackCatalog.racesOnline(tuning.trackID) ? nil : .unknownTrack(hostName: hostName, trackID: tuning.trackID)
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
/// Snapshots go into a short buffer keyed by host tick, and each frame is
/// drawn a little behind the newest one, between the two snapshots either
/// side of that moment, so a packet that lands early or late moves nothing.
/// Past the newest snapshot the ships run on along their velocity (a short
/// way, so a lost packet does not fling them). The clock that says what host
/// time it is now is the least arrival lag seen, crept up slowly; when it
/// jumps, the jump is kept as an offset that decays over a few frames. A
/// jump bigger than `snapDistance` is a real correction and snaps.
///
/// It used to extrapolate each snapshot from its arrival time and measure
/// the correction against the raw snapshot, so every packet surged each
/// rival ahead by the ping lead and then eased it back: the field moved at
/// an uneven speed even on a good connection.
public struct RaceSmoothing: Sendable {
    public var stepDuration: Double
    public var decayRate: Double
    public var snapDistance: Double
    public var maximumLead: TimeInterval
    /// How far behind the newest snapshot's host time the field is drawn
    /// at zero jitter; measured jitter adds to it, up to `maximumDelay`.
    public var renderDelay: TimeInterval
    public var maximumDelay: TimeInterval

    private struct Keyframe: Sendable {
        var arrived: TimeInterval
        var state: TrackState
    }

    private var keyframes: [Keyframe] = []
    /// Arrival time minus host time, at best.
    private var lag: Double?
    /// What `lag` was before it last jumped, until the jump is folded away.
    private var previousLag: Double?
    /// How late packets run behind the best, eased.
    private var jitter = 0.0
    /// The delay in use, walked towards what the jitter asks for a little
    /// a packet: fed in raw, every packet nudged every ship on screen.
    private var currentDelay: Double
    private var offsets: [SIMD2<Double>] = []
    private var headingOffsets: [Double] = []

    public init(
        stepDuration: Double = 1.0 / 120.0,
        decayRate: Double = 12,
        snapDistance: Double = 0.3,
        maximumLead: TimeInterval = 0.12,
        renderDelay: TimeInterval = 0.05,
        maximumDelay: TimeInterval = 0.15
    ) {
        self.stepDuration = stepDuration
        self.decayRate = decayRate
        self.snapDistance = snapDistance
        self.maximumLead = maximumLead
        self.renderDelay = renderDelay
        self.maximumDelay = maximumDelay
        currentDelay = renderDelay
    }

    public var newest: TrackState? { keyframes.last?.state }

    /// The delay the field is drawn at, for the HUD.
    public var delay: TimeInterval { currentDelay }

    private func hostTime(_ state: TrackState) -> Double { Double(state.tick) * stepDuration }

    public mutating func insert(_ state: TrackState, arrivedAt: TimeInterval) {
        let sample = arrivedAt - hostTime(state)
        if let lag, abs(sample - lag) < 1 {
            if sample < lag {
                if lag - sample > 0.002, previousLag == nil { previousLag = lag }
                self.lag = sample
                jitter *= 0.9
            } else {
                // A path that got slower for good shows as every packet
                // late: creep up, slowly enough that one fast packet still
                // sets the clock.
                self.lag = lag + (sample - lag) * 0.002
                jitter += (sample - lag - jitter) * 0.1
            }
        } else {
            lag = sample
            previousLag = nil
            jitter = 0
            offsets = []
            headingOffsets = []
        }
        let wanted = min(maximumDelay, renderDelay + 2 * jitter)
        currentDelay += max(-0.0005, min(0.0005, wanted - currentDelay))
        let frame = Keyframe(arrived: arrivedAt, state: state)
        if let last = keyframes.last, state.tick <= last.state.tick {
            guard !keyframes.contains(where: { $0.state.tick == state.tick }) else { return }
            let at = keyframes.firstIndex { $0.state.tick > state.tick } ?? keyframes.count
            keyframes.insert(frame, at: at)
        } else {
            keyframes.append(frame)
        }
        let horizon = state.tick > UInt64(1 / stepDuration) ? state.tick - UInt64(1 / stepDuration) : 0
        keyframes.removeAll { $0.state.tick < horizon }
        if keyframes.count > 12 { keyframes.removeFirst(keyframes.count - 12) }
    }

    public mutating func decay(dt: Double) {
        let factor = exp(-decayRate * max(0, dt))
        for index in offsets.indices {
            offsets[index] *= factor
            headingOffsets[index] *= factor
        }
    }

    public mutating func reset() {
        keyframes = []
        lag = nil
        previousLag = nil
        jitter = 0
        currentDelay = renderDelay
        offsets = []
        headingOffsets = []
    }

    /// The field as drawn at local time `now`; `transit` is half the ping,
    /// the lead that puts it where the host has it rather than where it
    /// was when the packet left.
    public mutating func shown(at now: TimeInterval, transit: TimeInterval) -> TrackState? {
        guard let lag, !keyframes.isEmpty else { return nil }
        var shown = field(at: now - lag + transit - currentDelay)
        if shown.cars.count != offsets.count {
            offsets = Array(repeating: .zero, count: shown.cars.count)
            headingOffsets = Array(repeating: 0, count: shown.cars.count)
        }
        if let previousLag {
            // The clock just jumped: keep each ship where the old clock had
            // it and let the difference fade, unless it is a real correction.
            self.previousLag = nil
            let before = field(at: now - previousLag + transit - currentDelay)
            if before.cars.count == shown.cars.count {
                for index in shown.cars.indices {
                    let offset = before.cars[index].position - shown.cars[index].position + offsets[index]
                    guard simd_length(offset) <= snapDistance else {
                        offsets[index] = .zero
                        headingOffsets[index] = 0
                        continue
                    }
                    offsets[index] = offset
                    headingOffsets[index] += remainder(before.cars[index].heading - shown.cars[index].heading, 2 * .pi)
                }
            }
        }
        for index in shown.cars.indices {
            shown.cars[index].position += offsets[index]
            shown.cars[index].heading += headingOffsets[index]
        }
        return shown
    }

    /// The field at host time `target`: between the two snapshots either
    /// side of it, or run on from the newest.
    private func field(at target: Double) -> TrackState {
        let last = keyframes[keyframes.count - 1]
        let lastTime = hostTime(last.state)
        if target >= lastTime || keyframes.count == 1 {
            var shown = last.state
            let lead = last.state.phase == .countdown ? 0 : min(max(0, target - lastTime), maximumLead)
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
