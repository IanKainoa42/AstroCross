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
    case input(seat: Int, race: Int, values: [PlayerInput])
    /// Unreliable, ~30 Hz: a full keyframe of where every ship is.
    case snapshot(RaceSnapshot)
    /// Unreliable: residuals against an acked keyframe (wire v63).
    case snapshotDelta(SnapshotDelta)
    /// Unreliable, guest to host: the keyframe tick this board has applied.
    case snapshotAck(tick: UInt64)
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
    /// The answer to a ping, straight back to its sender and never echoed
    /// (wire v55). A ping answered *with a ping* bred loops: once a board
    /// forgot one of its own (four were kept, a reply > 4 s late was a
    /// stranger's) the two boards bounced it for the rest of the race at
    /// link speed -- the 250-300 KB/s both ways on build 108's guest log.
    case pong(nanoseconds: UInt64)
    /// Host to every board, reliable: the track vote so far and the count to
    /// the lights.
    case lobby(OnlineLobby)
    /// A pilot's pick for the next race.
    case vote(trackID: String)
    /// Host to every board, reliable: the vote is over, race on this setup.
    /// `inputDelayTicks` is the Smash-style shared delay D the host has
    /// chosen: every car is applied at sampleTick + D. Default 0 is the
    /// pre-delay (wire 65) feel, and lets older call sites compile.
    case go(race: Int, tuning: TrackTuningSnapshot, series: GrandPrix, inputDelayTicks: Int = 0)
    /// Host to every board, reliable: mid-race D has stepped (hysteresis).
    case inputDelay(ticks: Int)
    /// A pilot's hull, by their car on the host's grid. Every board says its
    /// own with the handshake, and again if the hangar changes it at the
    /// table, so every phone draws the ship its pilot chose or bought.
    /// `parts` are the workbench parts bolted to it (`HullBuild.parts`),
    /// looks only. Wire 99.
    case profile(seat: Int, hull: Hull, parts: [String] = [])
    /// Every board to everyone, reliable, with the handshake: the fastest
    /// frame rate (30/60/120) this board's display can hold. The host agrees
    /// the lowest of them (`OnlineFrameRate.agreed`) and every board draws at
    /// that one rate. Nobody picks it. Wire 83.
    case display(maxFrameRate: Int)
    /// Reliable, guest to host: this board has race `race`'s whole track
    /// painted and drawn. Said about once a second until the lights start;
    /// the host holds the grid until every pilot has said it (`LoadGate`).
    case loaded(race: Int)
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
    /// 40: builds 82-98 changed physics and tracks under 39 (hit-weighted
    /// damage, toss lip, hairpin bowl, slope pads, inside berms); pinned by
    /// `WireFingerprintTests` from here on.
    /// 44: outside berm bank force, which changes guest-predicted movement.
    /// 45: accumulated counter-turn and remaining burst duration.
    /// weapons cold through lap one, four-abreast grid, reverse-order grid
    /// from the last race (`GrandPrix.previousRace`).
    /// 46: slick one-way hill on a hairpin's outside half.
    /// 47: bank turns (`bankTurnPull`/`bankTurnSpin`), rear-enders hurt the rammer (`rammerPenalty`), needle bolts (`boltRadius` 0.006, swept hit), refire 0.58.
    /// 48: berm banks fade in with the corner, new race-tuning defaults,
    /// Claw's back slope eased, Koru and Wiggly Woo widths trimmed.
    /// 49: every track reworked against flat-out laps (islands, rough pads,
    /// chicanes, pinches, rollers, crosswinds), Shark Bait smoothed, Ian's
    /// Maze shipped as a track file.
    /// 50: a ship on a beam counters with a fresh press -- the beam pad
    /// slings it along its nose, the bolt pad zaps the holder's engine
    /// flooded (`.countered`).
    /// 51: Shave Ice joins the built-in tracks.
    /// 56: a finished counter-turn flip is held (`counterBurnHeld`) until the
    /// pilot's next fresh gas press instead of firing at once.
    /// 57: `stunSeconds` rides the laps word; bolts stun and kill head-on.
    /// 58: the starting grid is spread further back (row spacing 1.0; since
    ///     sim 111 `TrackGeometry.gridBack`).
    /// 59: counter-turn needs 270 degrees; burst 0.9 s, kick 1.2, ramps in.
    /// 60: Whoop Yard, Gate Pick and Outer Bowl join the built-ins.
    /// 61: a gear rides the pads (`PlayerInput.gear`; 0 is direct drive).
    /// The three supercross laps press toward the right wall the whole way,
    /// and the jumps sit on that wall.
    /// 62: Gate Pick's triple ends in a shallower pocket (0.36 -> 0.28), so a
    /// ship pressed to the wall no longer wrecks on its exit face; a rhythm
    /// can keep every pocket on one wall (`Rhythm.oneWall`).
    /// 63: snapshots are a keyframe plus residuals against an acked
    /// keyframe (`snapshotDelta` / `snapshotAck`); an older peer cannot
    /// reconstruct the race from a delta.
    /// 64: Soggy Gram fingerprint only; input packets were still a binary
    /// plist (~238 B at 60 Hz).
    /// 65: high-frequency packets (inputs, snapshot acks, ping, pong) use
    /// compact `AC28` framing. Inputs carry a 120 Hz window of packed pads
    /// with run-length compression, so a dropped packet is repaired by the
    /// next one. An older peer cannot read the compact body.
    /// 66: Smash-style shared input delay. `.go` carries `inputDelayTicks`,
    /// and mid-race updates ride a reliable `.inputDelay`. An older peer
    /// would apply pads on a different tick and the host would have an
    /// unfair advantage, so the handshake turns them away.
    /// 67: default terminal speed is 0.5 (half of the previous 1.0 cap),
    /// and the host's Race Tuning value (clamped 0.1...3.0) is copied into
    /// the seating/GO snapshot so both boards simulate the same speed.
    /// 68: the host's online frame rate (30/60/120) rides
    /// `TrackTuningSnapshot.onlineFrameRate` in seating and GO so every
    /// board draws at one rate, and snapshot deltas are compact `AC28`
    /// varint packets so an eight-car field gets 30 Hz snapshots in the
    /// 16 KB/s budget. An older peer cannot decode either.
    /// 69: slow motion. Snapshots and deltas carry the host's race clock
    /// (`timeScale`, `slowSeconds`), and `raceSpeed`/`bulletTime` rode the
    /// race tuning.
    /// 70: sprint straights replace bullet-time corners (the clock runs
    /// full speed on long straights, slow motion everywhere else;
    /// `bulletTime` → `sprintStraights` in the race tuning), and steering
    /// makes up part of a slow clock (`TrackConfiguration.turnBoost`).
    /// 71: skipped (an unpublished 131 branch also claimed it).
    /// 72: editable builder jumps. Throw pockets carry an aim (`throwAim`),
    /// builder-aimed rhythm pockets blend smoothly into the next, and berms
    /// carry per-stretch hold and spring (`bermSpring`, bermGrab/bermHold
    /// scaling). Built-in rhythms and blueprints keep their old geometry, but
    /// the physics configuration and a custom track's lay-out changed, so an
    /// older peer would fly different tracks.
    /// 73: build 133. The track engine changed under the builder's throws
    /// (smoother throw drags, landings, bump spin), so a peer on 72 would
    /// fly a custom track differently.
    /// 74: snapshot deltas are based on the newest acked of the last sixteen
    /// keyframes instead of waiting for the one keyframe in flight, and a
    /// guest keeps those sixteen (`SnapshotStream.ringSize`). An older guest
    /// holds one keyframe, so every delta against an older base would be
    /// dropped as unbased; an older host would never send what this guest
    /// expects of it. Delta residuals are Int32 varints, not Int16: the packed
    /// words (stun, damage, spin, flags) moved by more than an Int16 holds and
    /// forced a keyframe each time.
    /// 75: a thinner tractor beam with ship holds capped at `shipRopeSeconds`
    /// (a late release whips the holder), and rails no longer bend or cut
    /// ruts. An older peer would catch, cling, and still be shipping the
    /// wear that used to clog the link.
    /// 76: skipped. Command was staged here, then landed with 77.
    /// 77: Command is a built-in track. The race clock follows the road
    /// (sharpest bend is half speed, straightest road is full speed), and a
    /// rhythm throw leaves the lip and lands halfway down the next face. An
    /// older peer has no geometry for Command, and would run a different
    /// pace and land in the trough.
    /// 78: Claw's double-kick rhythm section is narrower (pocket width 1.85
    /// to 1.4), so a ship at full burn is thrown off the rail again now the
    /// throw leaves from the lip. An older peer would draw the old pockets.
    /// 79: the race clock blurs the road over a longer stretch and eases on
    /// one exponential, a hairpin hill hands most of the climb back as a
    /// quarter-pipe throw, and an unfinished counter-turn leaks away off the
    /// stick. An older peer would fly a different clock and hairpin exit.
    /// Also 79: a berm cushions a ship before the rail (`bermCushionDepth`,
    /// `bermCushionRate`), the berm hold is doubled, and the race clock
    /// spreads mild bends apart from tight ones (`sprintContrast`). An older
    /// peer would strike harder and run a different clock.
    /// 80: the race tuning carries the host's jump guidance
    /// (`jumpGuidance`, `jumpGuidanceReach`), so every board steers a thrown
    /// ship along its jump with the same pull. An older peer cannot decode
    /// the extra keys.
    /// 81-82: see `OnlineVersions`; 82's race tuning carries the host's berm
    /// curve, berm speed and berm squish.
    /// 83: `.display(maxFrameRate:)`, every board's fastest display rate,
    /// said with the handshake. The host agrees the lowest as the match
    /// rate; the picker in Race Tuning is gone. An older peer cannot decode
    /// the new case, and would still draw at a host's pick.
    /// 89: `.loaded(race:)`, each guest's word that its track has painted;
    /// the host starts the lights only once every board has said it. An
    /// older peer cannot decode the new case.
    /// 90: a shared course's blueprint can carry bunker tooth styles, time
    /// warp bunkers, berm thickness/flare and jump takeoff/landing walls.
    /// An older peer would decode it without them and fly a different track.
    /// 91: a drawn inside berm can carry its own width (`InsideLine.width`),
    /// laid on the piece's plain width so bunker teeth don't bend it. An
    /// older peer would decode it without the width and fly a different line.
    /// 92: a berm can carry a flat top deck (`BermStretch.deck`, the builder's
    /// Hold) and a binary rail pull (`BermStretch.pull`). An older peer
    /// would decode it without them and fly a different berm.
    /// 93: every ship has five bolts and five lassos a race, snapshots carry
    /// each ship's ammo and fuel as a 17th word, the race tuning carries the
    /// experimental fuel rules (limitedFuel, fuelCoastRegen, fuelLapTopUp),
    /// and a bolt hit shoves less and spins more. An older peer cannot decode
    /// the tuning or read the wider car.
    /// 96: a bolt's tumble left rides the top four bits of the sample word,
    /// in tenths of a second, so a guest predicts the roll. An older peer
    /// would read those bits as part of the sample index.
    /// 97: snapshots add a grind tilt and a packed fork, grind flags, and
    /// berm-airborne word per car so a guest predicts quarter-pipe grinds
    /// and track forks. An older peer cannot decode the wider car.
    /// 98: keep the airborne flags exact and send vertical speed separately.
    /// Live numbers live in `OnlineVersions`; this is the envelope byte only.
    public static var formatVersion: UInt16 { OnlineVersions.formatVersion }
    public static var simulationVersion: UInt16 { OnlineVersions.simulationVersion }
    /// Format version on the wire (`OnlineVersions.formatVersion`).
    public static var currentVersion: UInt16 { OnlineVersions.formatVersion }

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

/// Enough of an envelope to refuse another build before the payload case
/// is decoded (a v63 delta would otherwise look malformed to v62).
struct WireVersionHeader: Decodable {
    var version: UInt16
}

public struct WireCodec: Sendable {
    /// Game Center's documented ceiling for one unreliable packet.
    public static let unreliableBudget = 1000

    public init() {}

    /// How a host trimmed a snapshot so it stayed on the unreliable channel.
    public enum SnapshotWireTrim: Int, Sendable, Comparable {
        case full = 0
        case cappedWeapons = 1
        case withoutRopes = 2
        case withoutBolts = 3
        case withoutWeapons = 4
        case withoutWeaponsOrStandings = 5

        public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    public struct UnreliableSnapshotEncoding: Sendable, Equatable {
        public var data: Data
        public var trim: SnapshotWireTrim
        /// Where the bytes went, for the link log; never read by the wire.
        public var accounting: SnapshotWireAccounting?
        public var fitsUnreliable: Bool { data.count < WireCodec.unreliableBudget }

        public init(data: Data, trim: SnapshotWireTrim, accounting: SnapshotWireAccounting? = nil) {
            self.data = data
            self.trim = trim
            self.accounting = accounting
        }
    }

    public func encode(_ envelope: WireEnvelope) throws -> Data {
        try encodeMeasured(envelope).data
    }

    /// `encode`, plus for a snapshot (keyframe or delta) a breakdown of its
    /// bytes. The same packet either way; the breakdown is log-only.
    public func encodeMeasured(_ envelope: WireEnvelope) throws -> (data: Data, accounting: SnapshotWireAccounting?) {
        // Sanitize before either path so a gapped window never ships as a
        // raw plist array (first-write-wins on the host would also leave
        // stale ticks in a mixed compact/plist stream).
        let envelope = try Self.preparedForSend(envelope)
        var accounting: SnapshotWireAccounting?
        do {
            if let compact = try CompactWire.encode(envelope, accounting: &accounting) {
                return (compact, accounting)
            }
        } catch {
            // Last resort: a binary-plist envelope is still legal as a plist fallback.
            switch envelope.payload {
            case .input(_, _, let values) where !values.isEmpty:
                break
            case .snapshotAck, .ping, .pong:
                break
            default:
                throw error
            }
        }
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        var data = try encoder.encode(envelope)
        switch envelope.payload {
        case .snapshot, .snapshotDelta:
            // The maximum field includes eleven ships, bolts and ropes.
            // Lossless compression keeps that snapshot under Game Center's
            // ceiling without dropping ships or quantizing their motion.
            let packet = Data([0x41, 0x43, 0x32, 0x37]) + (try (data as NSData).compressed(using: .lzfse) as Data)
            var measured: SnapshotWireAccounting?
            if case .snapshot(let snapshot) = envelope.payload {
                var keyframe = SnapshotWireAccounting(kind: .keyframe)
                keyframe.headerBytes = 4
                keyframe.carBytes = snapshot.cars.count * 4
                keyframe.tickBytes = snapshot.inputTicks.count * 4
                keyframe.boltBytes = snapshot.bolts.count * 4
                keyframe.ropeBytes = snapshot.ropes.count * 4
                keyframe.otherBytes = max(
                    0,
                    data.count - keyframe.carBytes - keyframe.tickBytes - keyframe.boltBytes - keyframe.ropeBytes
                )
                keyframe.compressed = true
                keyframe.wireBytes = packet.count
                measured = keyframe
            }
            return (packet, measured)
        case .input(let seat, let race, let values):
            // A packed 24-tick plist can clear Game Center's unreliable
            // ceiling; send the live pad only so the fallback still fits.
            if data.count >= WireCodec.unreliableBudget, values.count > 1, let last = values.last {
                let slim = WireEnvelope(
                    version: envelope.version,
                    sequence: envelope.sequence,
                    payload: .input(seat: seat, race: race, values: [last])
                )
                data = try encoder.encode(slim)
            }
        default:
            break
        }
        return (data, nil)
    }

    /// Legal compact body, or an empty-input refusal.
    static func preparedForSend(_ envelope: WireEnvelope) throws -> WireEnvelope {
        guard case let .input(seat, race, values) = envelope.payload else { return envelope }
        let window = GuestInputWindow.sanitized(values)
        if window.isEmpty { throw WireProtocolError.malformed }
        if window == values { return envelope }
        return WireEnvelope(
            version: envelope.version,
            sequence: envelope.sequence,
            payload: .input(seat: seat, race: race, values: window)
        )
    }

    /// Encodes a snapshot for GKMatch unreliable delivery, progressively
    /// dropping lower-value fields if entropy still clears the ceiling.
    /// Keyframes stay under the unreliable ceiling by dropping lower-value
    /// fields last. Deltas use `encode` directly and should already fit.
    public func encodeUnreliableSnapshot(sequence: UInt64, _ snapshot: RaceSnapshot) throws -> UnreliableSnapshotEncoding {
        let trims: [SnapshotWireTrim] = [
            .full, .cappedWeapons, .withoutRopes, .withoutBolts, .withoutWeapons, .withoutWeaponsOrStandings,
        ]
        var smallest: UnreliableSnapshotEncoding?
        for trim in trims {
            var trimmed = snapshot
            trim.apply(to: &trimmed)
            let (data, accounting) = try encodeMeasured(WireEnvelope(sequence: sequence, payload: .snapshot(trimmed)))
            let encoding = UnreliableSnapshotEncoding(data: data, trim: trim, accounting: accounting)
            if encoding.fitsUnreliable { return encoding }
            if smallest == nil || data.count < smallest!.data.count {
                smallest = encoding
            }
        }
        return smallest!
    }

    public func decode(_ data: Data) throws -> WireEnvelope {
        if CompactWire.matches(data) {
            return try CompactWire.decode(data)
        }
        let payload: Data
        do {
            if data.starts(with: [0x41, 0x43, 0x32, 0x37]) {
                payload = try (Data(data.dropFirst(4)) as NSData).decompressed(using: .lzfse) as Data
            } else {
                payload = data
            }
        } catch {
            throw WireProtocolError.malformed
        }
        // Read the version before the payload case so a newer shape is
        // reported as a version mismatch, not an unreadable packet.
        do {
            let header = try PropertyListDecoder().decode(WireVersionHeader.self, from: payload)
            guard header.version == WireEnvelope.currentVersion else {
                throw WireProtocolError.unsupportedVersion(header.version)
            }
        } catch let error as WireProtocolError {
            throw error
        } catch {
            throw WireProtocolError.malformed
        }
        do {
            return try PropertyListDecoder().decode(WireEnvelope.self, from: payload)
        } catch {
            throw WireProtocolError.malformed
        }
    }
}

extension WireCodec.SnapshotWireTrim {
    fileprivate func apply(to snapshot: inout RaceSnapshot) {
        switch self {
        case .full:
            break
        case .cappedWeapons:
            snapshot.bolts = Array(snapshot.bolts.prefix(16))
            snapshot.ropes = Array(snapshot.ropes.prefix(16))
        case .withoutRopes:
            snapshot.ropes = []
        case .withoutBolts:
            snapshot.bolts = []
        case .withoutWeapons:
            snapshot.bolts = []
            snapshot.ropes = []
        case .withoutWeaponsOrStandings:
            snapshot.bolts = []
            snapshot.ropes = []
            snapshot.finishOrder = []
        }
    }
}

// MARK: - Snapshots

/// Everything the scene, the HUD and the results card read, plus the little
/// bookkeeping a guest needs to fly its own ship on from it (the strike
/// cooldown, the rut it is in); no rails or ruts, which go separately,
/// reliably. Cars are packed flat as Float32 so a full six-ship field stays
/// well under Game Center's unreliable packet ceiling.
public struct RaceSnapshot: Codable, Equatable, Sendable {
    static let fieldsPerCar = 20

    /// Which race of the match: a late packet from the last one is not drawn.
    public var race: Int
    public var tick: UInt64
    public var phase: RacePhase
    public var elapsed: Double
    /// The host's race clock (`TrackState.timeScale`) and the real seconds
    /// it has added (`slowSeconds`): a guest runs its own clock on the one
    /// and keys its smoothing by the other.
    public var timeScale: Float = 1
    public var slowSeconds: Double = 0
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
        timeScale = Float(state.timeScale)
        // Rounded to what the wire carries, so a decoded snapshot equals it.
        slowSeconds = Double(Float(state.slowSeconds))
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
        cars = state.cars.enumerated().flatMap { index, car -> [Float] in
            // Only seated pilots (`0 ..< maximumPilots`) can ever be reconciled
            // by a guest's `ShipPredictor`; bots are interpolated on guests and
            // never read counter-turn state, so zeroing their two floats saves
            // ~30 compressed bytes in an 11-ship field.
            let predicted = index < OnlineSeating.maximumPilots
            return [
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
                    + 64 * Int((min(1, max(0, car.damage)) * 1000).rounded())
                    + 65536 * min(255, Int((max(0, car.stunSeconds) * 50).rounded(.up)))),
                // Bits 20-23 (wire 96): a bolt's tumble left, in tenths of a
                // second rounded up (0-15), so a guest predicts the roll,
                // its slow spin decay and its drag. Sample indices stay
                // under 16384 (the longest built-in track has 7176).
                Float(car.sampleIndex * 64 + (car.counterBurnHeld ? 32 : 0) + (car.thrusting ? 1 : 0) + (car.retroing ? 2 : 0)
                    + (car.wrecked ? 4 : 0) + (car.counterBurnArmed ? 8 : 0) + (car.railContact ? 16 : 0)
                    + 1048576 * (car.boltTumbleSeconds > 0
                        ? min(15, max(1, Int((car.boltTumbleSeconds * 10).rounded(.up)))) : 0)),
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
                predicted ? Float(car.counterTurnRadians) : 0,
                // Every ship's: the renderer stretches the flame on it.
                Float(car.counterTurnBoostSeconds),
                // Ammo, fuel, and carve edge (wire 94): bolts (0-7), lassos
                // (0-7, << 3), fuel in hundredths (0-100, << 6), and signed
                // carveEdge in thousandths + 1000 (0-2000, << 13).
                Float(min(7, max(0, car.boltAmmo)) + 8 * min(7, max(0, car.lassoAmmo))
                    + 64 * Int((min(1, max(0, car.fuel)) * 100).rounded())
                    + 8192 * (Int((min(1, max(-1, car.carveEdge)) * 1000).rounded()) + 1000)),
                // The tilt (-1...1), in fours above it the targeting laser, and
                // in twelves above that the place handicap in fifteenths
                // (format 101).
                Float(car.grind.tilt + 4 * Double(min(2, max(0, car.aim)))
                    + 12 * (min(1, max(0, car.trail)) * 15).rounded()),
                Float(Self.packedGrindForkBerm(car)),
                Float(car.jumpAir?.verticalSpeed ?? car.bermAirborne?.verticalSpeed ?? car.landingSeconds),
            ]
        }
    }

    // Five flag bits plus nineteen height bits fit exactly in Float.
    // Wire 97 used 28 bits, rounding off the airborne flag near the apex.
    private static let heightUnits = 524288.0

    private static func packedGrindForkBerm(_ car: CarState) -> Int {
        var word = car.forkBranch
        if let air = car.jumpAir {
            // Bit 1 alone (`word & 6 == 2`) is unused by grind (which uses 4 or 6),
            // so `8 | 2` unambiguously tags a Supercross vertical jump without
            // colliding with any grind + bermAirborne combination.
            word |= 8 | 2
            let height = Int((min(1, max(0, air.height)) * heightUnits).rounded())
            word |= min(524287, height) << 5
            return word
        }
        // Both bits: a berm's lip. The second alone: a spine's bar.
        if car.grind.active { word |= car.grind.spine ? 4 : 6 }
        if let air = car.bermAirborne {
            word |= 8
            if air.side == .right { word |= 16 }
            let height = Int((min(1, max(0, air.height)) * heightUnits).rounded())
            word |= min(524287, height) << 5
        }
        return word
    }

    private static func unpackedGrindForkBerm(_ word: Int, verticalSpeed: Float) -> (grind: TrackGrind.State, forkBranch: Int, bermAirborne: BermAirborne?, jumpAir: JumpAirborne?) {
        let forkBranch = word & 1
        if word & 8 != 0, word & 6 == 2 {
            let height = Double((word >> 5) & 524287) / heightUnits
            return (TrackGrind.State(), forkBranch, nil, JumpAirborne(height: height, verticalSpeed: Double(verticalSpeed)))
        }
        var grind = TrackGrind.State()
        grind.active = word & 6 != 0
        grind.balanced = grind.active
        grind.spine = word & 6 == 4
        let berm: BermAirborne?
        if word & 8 != 0 {
            let side: RailSide = word & 16 != 0 ? .right : .left
            let height = Double((word >> 5) & 524287) / heightUnits
            let vertical = Double(verticalSpeed)
            berm = BermAirborne(side: side, height: height, verticalSpeed: vertical, faceIndex: 0)
        } else {
            berm = nil
        }
        return (grind, forkBranch, berm, nil)
    }

    // One-letter keys: a plist stores each key once and short unique text
    // barely compresses, so this is ~50 bytes off every snapshot whatever
    // the race looks like (a full omega field sat on the 1000 ceiling).
    private enum CodingKeys: String, CodingKey {
        case race = "r", tick = "t", phase = "p", elapsed = "e", lapsToWin = "l"
        case finishOrder = "f", cars = "c", inputTicks = "i", bolts = "b", ropes = "o"
        case clock = "s"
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
        // One 8-byte blob, not two plist numbers: a worst-case keyframe sits
        // a few bytes under Game Center's unreliable ceiling.
        try c.encode(Self.packed([timeScale.bitPattern, Float(slowSeconds).bitPattern]), forKey: .clock)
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
        let clock = try Self.unpacked(c.decode(Data.self, forKey: .clock))
        guard clock.count == 2 else { throw WireProtocolError.malformed }
        timeScale = Float(bitPattern: clock[0])
        slowSeconds = Double(Float(bitPattern: clock[1]))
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
                sampleIndex: (packed >> 6) & 16383,
                lapProgress: Double(f[5])
            )
            let laps = Int(f[9])
            car.lapsCompleted = laps & 63
            car.damage = Double((laps >> 6) & 1023) / 1000
            car.stunSeconds = Double(laps >> 16) / 50
            car.lapClock = Double(f[6])
            car.bestLapSeconds = f[7] < 0 ? nil : Double(f[7])
            car.finishSeconds = f[8] < 0 ? nil : Double(f[8])
            car.thrusting = packed & 1 != 0
            car.retroing = packed & 2 != 0
            car.wrecked = packed & 4 != 0
            car.counterBurnArmed = packed & 8 != 0
            car.counterBurnHeld = packed & 32 != 0
            car.railContact = packed & 16 != 0
            car.boltTumbleSeconds = Double(packed >> 20) / 10
            car.strikeCooldown = bookkeeping & 15
            car.rutWobbleTicks = (bookkeeping >> 4) & 63
            car.inRut = bookkeeping & 1024 != 0
            car.rutWobbleSign = bookkeeping & 2048 != 0 ? 1 : -1
            car.spin = Double((bookkeeping >> 12) - 2048) / 16
            car.rutWobbleIntensity = Double(f[12])
            car.railOffset = Double(f[13])
            car.counterTurnRadians = Double(f[14])
            car.counterTurnBoostSeconds = Double(f[15])
            let stores = Int(f[16])
            car.boltAmmo = stores & 7
            car.lassoAmmo = (stores >> 3) & 7
            car.fuel = Double(min(100, (stores >> 6) & 127)) / 100
            car.carveEdge = Double(min(2000, max(0, stores >> 13)) - 1000) / 1000
            // A peer's word: never hand a NaN or a huge value to `Int`.
            let word = f[17].isFinite ? min(191, max(-1, Double(f[17]))) : 0
            let level = min(15, max(0, ((word + 2) / 12).rounded(.down)))
            let marks = word - 12 * level
            car.trail = level / 15
            car.aim = min(2, max(0, Int(((marks + 2) / 4).rounded(.down))))
            car.grind.tilt = marks - 4 * Double(car.aim)
            let extra = Self.unpackedGrindForkBerm(Int(f[18]), verticalSpeed: f[19])
            car.grind.active = extra.grind.active
            car.grind.balanced = extra.grind.balanced
            car.grind.spine = extra.grind.spine
            car.forkBranch = extra.forkBranch
            car.bermAirborne = extra.bermAirborne
            car.jumpAir = extra.jumpAir
            if extra.bermAirborne == nil && extra.jumpAir == nil { car.landingSeconds = min(1, max(0, Double(f[19]))) }
            built.append(car)
        }
        var state = TrackState(cars: built, lapsToWin: lapsToWin, deformation: deformation, rutMap: rutMap)
        state.tick = tick
        state.phase = phase
        state.elapsed = elapsed
        // Peer-supplied: clamp to what a host can produce so a bad packet
        // can never blow up the guest's tick maths.
        state.timeScale = timeScale.isFinite ? min(1, max(0.05, Double(timeScale))) : 1
        state.slowSeconds = slowSeconds.isFinite ? min(1e7, max(0, slowSeconds)) : 0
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

    /// Conservative on-wire size used to reserve `WearBudget` at enqueue.
    public var reservedWireBytes: Int { 256 + indices.count * 16 }
    /// One packet stays at or under this so four rail sends a second, plus
    /// ruts, remain clearly under the 16 KB/s reliable budget.
    public static let reservedByteCap = 1_536

    /// The leading samples that fit `cap`. `leftover` is true when later
    /// samples wait for the next interval (the host must not mark those sent).
    public func fitting(reservedByteCap cap: Int = reservedByteCap) -> (RailSnapshot, leftover: Bool) {
        let maxCount = max(0, (cap - 256) / 16)
        guard indices.count > maxCount else { return (self, leftover: false) }
        var prefix = self
        prefix.indices = Array(indices.prefix(maxCount))
        prefix.left = Array(left.prefix(maxCount))
        prefix.right = Array(right.prefix(maxCount))
        return (prefix, leftover: true)
    }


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

    /// Conservative on-wire size used to reserve `WearBudget` at enqueue.
    public var reservedWireBytes: Int { 256 + indices.count * 8 }
    /// Two of these a second, plus capped rails, stay under the 16 KB/s budget.
    public static let reservedByteCap = 2_560

    /// The leading bins that fit `cap`. `leftover` is true when later bins
    /// wait for the next interval (the host must not mark those sent).
    public func fitting(reservedByteCap cap: Int = reservedByteCap) -> (RutSnapshot, leftover: Bool) {
        let maxCount = max(0, (cap - 256) / 8)
        guard indices.count > maxCount else { return (self, leftover: false) }
        var prefix = self
        prefix.indices = Array(indices.prefix(maxCount))
        prefix.wear = Array(wear.prefix(maxCount))
        return (prefix, leftover: true)
    }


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
