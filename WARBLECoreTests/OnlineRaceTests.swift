import Foundation
import Testing
import simd
@testable import WARBLECore

@Suite("Online racing") struct OnlineRaceTests {
    private func raced(_ tuning: TrackTuningSnapshot, pilots: Int = 1, seconds: Double) -> TrackEngine {
        var engine = TrackEngine(track: tuning.track, configuration: tuning.configuration, laps: tuning.racedLaps, pilots: pilots)
        for tick in 0 ..< Int(seconds * 120) {
            engine.step(input: PlayerInput(tick: UInt64(tick), torque: 0, thrust: true))
        }
        return engine
    }

    // MARK: Wire

    @Test("One send's worth of a full field's ruts fits one reliable packet")
    func aSecondOfRutsFitsOneReliablePacket() throws {
        let codec = WireCodec()
        var tuning = TrackTuningSnapshot.defaults
        tuning.trackID = "omega"
        tuning.rivalCount = TrackEngine.maximumRivals
        var engine = TrackEngine(track: tuning.track, configuration: tuning.configuration, laps: tuning.racedLaps, pilots: 1)
        var sent = engine.state.rutMap
        var largest = 0
        let every = Int(RutSnapshot.interval * 120)
        for tick in 0 ..< 40 * 120 {
            engine.step(input: PlayerInput(tick: UInt64(tick), torque: 0, thrust: true))
            guard tick % every == every - 1 else { continue }
            let carved = RutSnapshot(engine.state.rutMap, since: sent)
            sent = engine.state.rutMap
            largest = max(largest, try codec.encode(WireEnvelope(sequence: 1, payload: .ruts(carved))).count)
        }
        print("largest rut delta: \(largest) bytes")
        // Game Center carries 87 KB reliably; leave room. About 60 KB since
        // the heavier bolt and longer rope (wire v18) scatter the field more.
        #expect(largest < 65000)
    }

    @Test func everyPayloadRoundTrips() throws {
        let codec = WireCodec()
        var tuning = TrackTuningSnapshot.defaults
        tuning.trackID = "oval"
        let engine = raced(tuning, seconds: 5)
        let payloads: [WirePayload] = [
            .input(seat: 2, race: 3, values: [PlayerInput(tick: 9, torque: -0.5, thrust: true, fire: true, rope: true).quantized()]),
            .snapshot(RaceSnapshot(engine.state, race: 3)),
            .snapshotAck(tick: 12),
            .events([
                .railStrike(car: 1, position: SIMD2(0.5, -0.25), severity: 0.4, angle: 0.62, impactSpeed: 0.9),
                .shipContact(first: 0, second: 3, position: SIMD2(1, 2), severity: 0.2),
                .lapCompleted(car: 2, lap: 1, seconds: 31.5),
                .carFinished(car: 2, place: 1),
                .raceFinished(place: 3),
            ]),
            .rails(RailSnapshot(engine.state.deformation, inputTicks: [1: 5, 2: 9_000_000])),
            .ruts(RutSnapshot(engine.state.rutMap, inputTicks: [1: 7])),
            .ready,
            .hello,
            .seating(plan: ["G:a": 0, "G:b": 1], tuning: tuning),
            .ping(nanoseconds: 123_456_789),
            .pong(nanoseconds: 123_456_789),
            .lobby(OnlineLobby(race: 2, votes: ["G:a": "oval", "G:b": "serpent"], secondsLeft: 17)),
            .vote(trackID: "serpent"),
            .go(race: 2, tuning: tuning, series: GrandPrix(rounds: 4, cars: 2), inputDelayTicks: 8),
            .inputDelay(ticks: 8),
            .profile(seat: 1, hull: .wraith),
        ]
        for (sequence, payload) in payloads.enumerated() {
            let envelope = WireEnvelope(sequence: UInt64(sequence), payload: payload)
            #expect(try codec.decode(codec.encode(envelope)) == envelope)
        }
    }

    @Test func aDifferentBuildIsRefusedByName() throws {
        let codec = WireCodec()
        let old = try codec.encode(WireEnvelope(version: 99, sequence: 1, payload: .ready))
        #expect(throws: WireProtocolError.unsupportedVersion(99)) { try codec.decode(old) }
        #expect(throws: WireProtocolError.malformed) { try codec.decode(Data([1, 2, 3])) }
    }

    @Test(arguments: TrackCatalog.blueprints.map(\.id))
    func aFullFieldSnapshotFitsOneUnreliablePacket(trackID: String) throws {
        var tuning = TrackTuningSnapshot.defaults
        tuning.trackID = trackID
        tuning.rivalCount = TrackEngine.maximumRivals
        let engine = raced(tuning, pilots: 4, seconds: 20)
        var state = engine.state
        state.finishOrder = [3, 1, 0, 2, 5, 4]
        for index in state.cars.indices {
            state.cars[index].bestLapSeconds = 30.123
            state.cars[index].finishSeconds = 91.87
        }
        // Every ship with a bolt in the air and a rope on somebody.
        state.bolts = state.cars.indices.map { Bolt(owner: $0, position: state.cars[$0].position, velocity: state.cars[$0].velocity * 2.3, sampleIndex: 0, ticksLeft: 9) }
        state.ropes = state.cars.indices.map { Rope(owner: $0, target: .car(($0 + 1) % state.cars.count), ticksLeft: 9) }
        // Three guests deep into a long race, so the acknowledged ticks are
        // as wide as they get.
        let snapshot = RaceSnapshot(state, inputTicks: [1: 3_000_000, 2: 3_000_000, 3: 3_000_000])
        let encoded = try WireCodec().encodeUnreliableSnapshot(sequence: .max, snapshot)
        #expect(encoded.fitsUnreliable, "\(trackID): \(encoded.data.count) bytes trim \(encoded.trim)")
        guard case .snapshot(let back) = try WireCodec().decode(encoded.data).payload else {
            Issue.record("Expected a snapshot")
            return
        }
        #expect(back.carCount == snapshot.carCount)
        #expect(back.tick == snapshot.tick)
    }

    @Test func fourPilotWorstCaseSnapshotNeverNeedsReliableChannel() throws {
        var tuning = TrackTuningSnapshot.defaults
        tuning.trackID = "omega"
        tuning.rivalCount = TrackEngine.maximumRivals
        let engine = raced(tuning, pilots: OnlineSeating.maximumPilots, seconds: 20)
        var state = engine.state
        state.finishOrder = Array(state.cars.indices)
        for index in state.cars.indices {
            state.cars[index].bestLapSeconds = 30.123
            state.cars[index].finishSeconds = 91.87
            state.cars[index].damage = 0.87
            state.cars[index].stunSeconds = 0.55
        }
        state.bolts = state.cars.indices.map {
            Bolt(owner: $0, position: state.cars[$0].position, velocity: state.cars[$0].velocity * 2.3, sampleIndex: 0, ticksLeft: 9)
        }
        state.ropes = state.cars.indices.map {
            Rope(owner: $0, target: .car(($0 + 1) % state.cars.count), ticksLeft: 9)
        }
        let ticks = Dictionary(uniqueKeysWithValues: (1 ..< OnlineSeating.maximumPilots).map { ($0, UInt64(3_000_000)) })
        let snapshot = RaceSnapshot(state, inputTicks: ticks)
        let codec = WireCodec()
        let encoded = try codec.encodeUnreliableSnapshot(sequence: 9_000, snapshot)
        #expect(encoded.fitsUnreliable)
        #expect(encoded.data.count < WireCodec.unreliableBudget)
        // Build 133's spin word made this contrived field (every ship worn,
        // stunned, with a bolt and a beam out) a few bytes heavier than the
        // 1000 ceiling, so the first trim, a cap on weapons, may apply. Any
        // trim past that would drop standings or weapons wholesale.
        #expect(encoded.trim == .full || encoded.trim == .cappedWeapons, "got \(encoded.data.count) bytes with trim \(encoded.trim)")
        if encoded.trim == .full {
            #expect(try codec.decode(encoded.data) == WireEnvelope(sequence: 9_000, payload: .snapshot(snapshot)))
        }

        let worstSequence = try codec.encodeUnreliableSnapshot(sequence: .max, snapshot)
        #expect(worstSequence.fitsUnreliable, "sequence.max: \(worstSequence.data.count)B trim \(worstSequence.trim)")
    }

    @Test func unreliableSnapshotEncodingNeverMarksOversizedPacketsFitting() throws {
        var tuning = TrackTuningSnapshot.defaults
        tuning.rivalCount = 4
        let snapshot = RaceSnapshot(raced(tuning, pilots: 2, seconds: 1).state)
        let encoded = try WireCodec().encodeUnreliableSnapshot(sequence: 1, snapshot)
        if encoded.data.count >= WireCodec.unreliableBudget {
            #expect(!encoded.fitsUnreliable)
        } else {
            #expect(encoded.fitsUnreliable)
        }
    }

    @Test func snapshotPreservesRailOffsetForPrediction() throws {
        var tuning = TrackTuningSnapshot.defaults
        tuning.rivalCount = 0
        var engine = TrackEngine(track: tuning.track, configuration: tuning.configuration, laps: tuning.racedLaps)
        engine.state.cars[0].railOffset = -0.625
        engine.state.cars[0].railContact = true
        let codec = WireCodec()
        let envelope = WireEnvelope(sequence: 1, payload: .snapshot(RaceSnapshot(engine.state)))
        let decoded = try codec.decode(codec.encode(envelope))
        guard case .snapshot(let snapshot) = decoded.payload else {
            Issue.record("Expected a snapshot")
            return
        }
        let restored = snapshot.state(deformation: engine.state.deformation)
        #expect(restored.player.railOffset == -0.625)
        #expect(restored.player.railContact)
    }

    @Test func aFreshBoltHitsSpinCrossesTheWire() {
        var tuning = TrackTuningSnapshot.defaults
        tuning.rivalCount = 3
        var state = raced(tuning, seconds: 1).state
        let spin = tuning.configuration.boltSpin
        state.cars[1].spin = spin
        state.cars[2].spin = -spin
        state.cars[1].stunSeconds = 2.5
        state.cars[1].damage = 0.4
        let rebuilt = RaceSnapshot(state).state(deformation: state.deformation)
        #expect(abs(rebuilt.cars[1].stunSeconds - 2.5) < 0.03)
        #expect(abs(rebuilt.cars[1].damage - 0.4) < 0.002)
        // Eight bits of sixteenths clipped this at 8 rad/s until wire v24.
        #expect(abs(rebuilt.cars[1].spin - spin) < 0.04)
        #expect(abs(rebuilt.cars[2].spin + spin) < 0.04)
    }

    @Test func aSnapshotRebuildsWhatTheScreenReads() {
        var tuning = TrackTuningSnapshot.defaults
        tuning.hullDamage = true
        var state = raced(tuning, seconds: 12).state
        state.cars[2].bestLapSeconds = 33.25
        state.cars[1].finishSeconds = 70.5
        state.cars[3].thrusting = true
        state.cars[3].retroing = true
        state.cars[2].spin = -2.5
        state.bolts = [Bolt(owner: -1, position: SIMD2(1, 2), velocity: SIMD2(3, -1), sampleIndex: 0, ticksLeft: 0)]
        state.ropes = [Rope(owner: 1, target: .car(3), ticksLeft: 0)]
        state.cars[1].railContact = true
        state.cars[2].wrecked = true
        state.finishOrder = [1]
        #expect(RaceSnapshot(state, race: 4).race == 4)
        let rebuilt = RaceSnapshot(state).state(deformation: state.deformation)
        #expect(rebuilt.cars.map(\.wrecked) == state.cars.map(\.wrecked))
        #expect(rebuilt.tick == state.tick)
        #expect(rebuilt.phase == state.phase)
        #expect(rebuilt.elapsed == state.elapsed)
        #expect(rebuilt.lapsToWin == state.lapsToWin)
        #expect(rebuilt.finishOrder == [1])
        #expect(rebuilt.bolts == state.bolts)
        #expect(rebuilt.ropes == state.ropes)
        #expect(rebuilt.standings == state.standings)
        for (built, car) in zip(rebuilt.cars, state.cars) {
            #expect(simd_distance(built.position, car.position) < 1e-5)
            #expect(simd_distance(built.velocity, car.velocity) < 1e-5)
            #expect(abs(built.heading - car.heading) < 1e-4)
            #expect(abs(built.lapClock - car.lapClock) < 1e-4)
            #expect(built.lapsCompleted == car.lapsCompleted)
            #expect(built.sampleIndex == car.sampleIndex)
            #expect(built.thrusting == car.thrusting)
            #expect(built.retroing == car.retroing)
            #expect(abs(built.spin - car.spin) < 0.04)
            #expect(built.railContact == car.railContact)
            #expect((built.bestLapSeconds == nil) == (car.bestLapSeconds == nil))
            #expect((built.finishSeconds == nil) == (car.finishSeconds == nil))
        }
    }

    @Test func bentRailsRoundTripSparsely() {
        let track = TrackCatalog.track(id: "serpent")
        var deformation = RailDeformation(sampleCount: track.samples.count)
        deformation.bend(.left, around: 40, by: 0.02, radius: 0.12, cap: TrackGeometry.bendCap, track: track)
        deformation.bend(.right, around: 200, by: 0.03, radius: 0.12, cap: TrackGeometry.bendCap, track: track)
        let wire = RailSnapshot(deformation)
        #expect(wire.indices.count < track.samples.count / 2)
        let back = wire.deformation
        #expect(back.revision == deformation.revision)
        #expect(back.left.count == deformation.left.count)
        for index in deformation.left.indices {
            #expect(abs(back.left[index] - deformation.left[index]) < 1e-6)
            #expect(abs(back.right[index] - deformation.right[index]) < 1e-6)
        }
    }

    @Test func aRutPacketCannotAskForMoreBinsThanItCarries() throws {
        // One six-byte run claiming 65,535 bins with no wear behind it.
        struct Forged: Encodable {
            enum CodingKeys: String, CodingKey { case v, n, i, w, t }
            var n = 100
            var i = WireBytes.pack([UInt32(0)]) + WireBytes.pack([UInt16.max])
            func encode(to encoder: Encoder) throws {
                var c = encoder.container(keyedBy: CodingKeys.self)
                try c.encode(UInt64(1), forKey: .v)
                try c.encode(n, forKey: .n)
                try c.encode(i, forKey: .i)
                try c.encode(Data(), forKey: .w)
                try c.encode([UInt32](), forKey: .t)
            }
        }
        let forged = try PropertyListEncoder().encode(Forged())
        #expect(throws: DecodingError.self) { try PropertyListDecoder().decode(RutSnapshot.self, from: forged) }
        let huge = try PropertyListEncoder().encode(Forged(n: Int.max, i: Data()))
        #expect(throws: DecodingError.self) { try PropertyListDecoder().decode(RutSnapshot.self, from: huge) }
        for track in TrackCatalog.all {
            #expect(track.samples.count <= WireBytes.maxSamples, "\(track.id)")
        }
    }

    @Test func railAndRutPacketsStayBoundedAndAddUpToTheHostsTrack() throws {
        // A full field worn into Serpent for a minute. Every dent ever made
        // went four times a second until wire v36: past 100 KB a packet late
        // in a race, over Game Center's reliable ceiling, and the backlog
        // held up the guest's pads behind it.
        var tuning = TrackTuningSnapshot.defaults
        tuning.trackID = "serpent"
        tuning.rivalCount = 7
        tuning.laps = 99
        var engine = TrackEngine(track: tuning.track, configuration: tuning.configuration, laps: tuning.racedLaps, pilots: 2)
        engine.state.phase = .racing
        let codec = WireCodec()
        var sentRails: RailDeformation?
        var sentRuts: TrackRutMap?
        var guestRails = RailDeformation(sampleCount: tuning.track.samples.count)
        var guestRuts = TrackRutMap(sampleCount: tuning.track.samples.count)
        var railPackets = 0
        for tick in 1 ... 120 * 60 {
            engine.step(inputs: [:])
            if tick % 30 == 0 {
                let dented = RailSnapshot(engine.state.deformation, since: sentRails, inputTicks: [1: UInt64(tick)])
                sentRails = engine.state.deformation
                if !dented.isEmpty {
                    let data = try codec.encode(WireEnvelope(sequence: 0, payload: .rails(dented)))
                    #expect(data.count < 4_000, "rails packet \(data.count) bytes at tick \(tick)")
                    guard case let .rails(back) = try codec.decode(data).payload else { Issue.record("not rails"); return }
                    #expect(back == dented)
                    guestRails = back.applied(to: guestRails)
                    railPackets += 1
                }
            }
            if tick % 60 == 0 {
                let carved = RutSnapshot(engine.state.rutMap, since: sentRuts)
                sentRuts = engine.state.rutMap
                if !carved.isEmpty {
                    let data = try codec.encode(WireEnvelope(sequence: 0, payload: .ruts(carved)))
                    #expect(data.count < 20_000, "ruts packet \(data.count) bytes at tick \(tick)")
                    guard case let .ruts(back) = try codec.decode(data).payload else { Issue.record("not ruts"); return }
                    #expect(back == carved)
                    guestRuts = back.applied(to: guestRuts)
                }
            }
        }
        #expect(railPackets > 10, "the field should have dented the rails")
        let host = engine.state.deformation
        #expect(guestRails.revision == host.revision)
        for index in host.left.indices {
            #expect(Float(guestRails.left[index]) == Float(host.left[index]))
            #expect(Float(guestRails.right[index]) == Float(host.right[index]))
        }
        for (index, wear) in engine.state.rutMap.wear.enumerated() {
            #expect(abs(guestRuts.wear[index] - wear) <= RutSnapshot.fullWear / RutSnapshot.fullLevel)
        }
    }

    // MARK: Lobby

    @Test func mostVotesWinsAndATieIsRolled() {
        var lobby = OnlineLobby(race: 1)
        #expect(lobby.winner(raced: ["oval"], roll: 7) != "oval")

        lobby.votes = ["A": "serpent", "B": "serpent", "C": "oval", "D": "no-such-track"]
        #expect(lobby.tally == ["serpent": 2, "oval": 1])
        #expect(lobby.winner(raced: ["oval"], roll: 0) == "serpent")
        #expect(lobby.winner(raced: ["oval"], roll: 5) == "serpent")

        lobby.votes = ["A": "serpent", "B": "oval"]
        #expect(Set(lobby.leaders) == ["serpent", "oval"])
        let picks = Set((0 ..< 4).map { lobby.winner(raced: ["iansmaze"], roll: $0) })
        #expect(picks == ["serpent", "oval"], "both tied tracks can win a roll")
        #expect(lobby.winner(raced: ["iansmaze"], roll: -3) != "iansmaze")
    }

    /// Ian 2026-10-29: with no votes it shuffles, and never the same track.
    @Test func noVotesShufflesWithoutRepeating() {
        let lobby = OnlineLobby(race: 1)
        let tracks = TrackCatalog.onlineTracks.map(\.id)
        var raced: [String] = []
        for race in 0 ..< tracks.count * 3 {
            let pick = lobby.winner(raced: raced, roll: Int.random(in: 0 ..< 1_000_000))
            #expect(pick != raced.last, "race \(race) repeated \(pick)")
            if race < tracks.count { #expect(!raced.contains(pick), "\(pick) came round before every track had a go") }
            raced.append(pick)
        }
        #expect(Set(raced.prefix(tracks.count)) == Set(tracks))
        // Different rolls land on different tracks: it is a shuffle, not a fixed order.
        #expect(Set((0 ..< 50).map { lobby.winner(raced: [], roll: $0) }).count > 1)
    }

    @Test func theLightsGoWhenTheClockRunsOutOrSoonAfterTheLastVote() {
        #expect(OnlineLobby.secondsLeft(elapsed: 0, allVotedAt: nil) == OnlineLobby.waitSeconds)
        #expect(OnlineLobby.secondsLeft(elapsed: 12, allVotedAt: nil) == OnlineLobby.waitSeconds - 12)
        #expect(OnlineLobby.secondsLeft(elapsed: 99, allVotedAt: nil) == 0)
        #expect(OnlineLobby.secondsLeft(elapsed: 10, allVotedAt: 10) == OnlineLobby.allVotedSeconds)
        #expect(OnlineLobby.secondsLeft(elapsed: 13, allVotedAt: 10) == 0)
        // Voting late never buys more time than the clock had.
        #expect(OnlineLobby.secondsLeft(elapsed: 29, allVotedAt: 29) == 1)

        #expect(!OnlineLobby.everyoneVoted(votes: [:], pilots: [String]()))
        #expect(!OnlineLobby.everyoneVoted(votes: ["A": "oval"], pilots: ["A", "B"]))
        #expect(OnlineLobby.everyoneVoted(votes: ["A": "oval", "B": "oval"], pilots: ["A", "B"]))
    }

    // MARK: Seating

    @Test func aLateArrivalGetsTheirOldCarOrTheFirstFreeOne() {
        let table = ["H": 0, "A": 1, "B": 2]
        // A pilot who left and came back flies the car they had.
        #expect(OnlineSeating.lateSeat(for: "A", seating: table, dropped: [1]) == table)
        // A newcomer never takes a seat someone may come back to while one is free.
        #expect(OnlineSeating.lateSeat(for: "N", seating: table, dropped: [1]) == ["H": 0, "A": 1, "B": 2, "N": 3])
        #expect(OnlineSeating.lateSeat(for: "N", seating: ["H": 0, "B": 2], dropped: []) == ["H": 0, "B": 2, "N": 1])
        // Full: only a car whose pilot has gone, never the host's.
        let full = ["H": 0, "A": 1, "B": 2, "C": 3]
        #expect(OnlineSeating.lateSeat(for: "N", seating: full, dropped: [2, 3]) == ["H": 0, "A": 1, "N": 2, "C": 3])
        #expect(OnlineSeating.lateSeat(for: "N", seating: full, dropped: [0]) == nil)
        #expect(OnlineSeating.lateSeat(for: "N", seating: full, dropped: []) == nil)
    }

    @Test func seatingIsTheSameOnEveryBoard() {
        #expect(OnlineSeating.localHosts(localID: "B", peerIDs: ["A"], role: .inviter))
        #expect(!OnlineSeating.localHosts(localID: "A", peerIDs: ["B"], role: .invitee))
        #expect(OnlineSeating.localHosts(localID: "A", peerIDs: ["C", "B"], role: .automatch))
        #expect(!OnlineSeating.localHosts(localID: "B", peerIDs: ["A", "C"], role: .automatch))

        let plan = OnlineSeating.plan(hostID: "M", peerIDs: ["Z", "A", "K", "B", "M"])
        #expect(plan == ["M": 0, "A": 1, "B": 2, "K": 3])

        #expect(!OnlineSeating.allPeersReady(seating: ["M": 0], localID: "M", readyPeers: []))
        #expect(!OnlineSeating.allPeersReady(seating: plan, localID: "M", readyPeers: ["A", "B"]))
        #expect(OnlineSeating.allPeersReady(seating: plan, localID: "M", readyPeers: ["A", "B", "K"]))

        #expect(TrackTuningSnapshot.defaults.rivalCount == 9, "offline default stays a 10-car field")
        for pilots in 1 ... OnlineSeating.maximumPilots {
            var solo = TrackTuningSnapshot.defaults
            solo.rivalCount = 0
            let race = OnlineSeating.raceTuning(solo, pilots: pilots)
            #expect(race.rivalCount == OnlineSeating.onlineField - 1)
            #expect(race.rivalCount >= pilots - 1)
        }
    }

    @Test func raceTuningIgnoresTheHostsPersonalFeelSliders() {
        var solo = TrackTuningSnapshot.defaults
        solo.trackID = "serpent"
        solo.laps = 7
        // The host's solo field is ignored: online always fills to eight.
        solo.rivalCount = 3
        solo.shipScale = 4.2
        solo.drift = 0.9
        solo.turnRate = 12
        solo.friction = 0.01
        solo.hullDamage = false
        solo.bermGrab = 3.5
        solo.crashOutMode = true

        let race = OnlineSeating.raceTuning(solo, pilots: 3)

        // Race format and the host's cosmetic hull scale still come along.
        // Field size is the online fill, not the host's solo slider.
        #expect(race.trackID == "serpent")
        #expect(race.laps == 7)
        #expect(race.shipScale == 4.2)
        #expect(race.rivalCount == OnlineSeating.onlineField - 1)
        #expect(race.crashOutMode, "Crash Out is the race's format, not a feel slider")

        // Every feel/physics field is pinned to the standard, not the host's.
        let defaults = TrackTuningSnapshot.defaults
        #expect(race.drift == defaults.drift)
        #expect(race.turnRate == defaults.turnRate)
        #expect(race.friction == defaults.friction)
        #expect(race.hullDamage == defaults.hullDamage)
        #expect(race.bermGrab == defaults.bermGrab)
        // Terminal speed is the exception: the host's Race Tuning value
        // is authoritative, so the default comes through here.
        #expect(race.terminalSpeed == defaults.terminalSpeed)
    }

    @Test func hostTerminalSpeedIsAuthoritativeAndReachesTheGuest() throws {
        var solo = TrackTuningSnapshot.defaults
        #expect(solo.terminalSpeed == 0.5)

        solo.terminalSpeed = 0.25
        let race = OnlineSeating.raceTuning(solo, pilots: 2)
        #expect(race.terminalSpeed == 0.25)
        #expect(race.configuration.terminalSpeed == 0.25)

        solo.terminalSpeed = 0.01
        #expect(OnlineSeating.raceTuning(solo, pilots: 2).terminalSpeed == 0.1)
        solo.terminalSpeed = 9
        #expect(OnlineSeating.raceTuning(solo, pilots: 2).terminalSpeed == 3.0)
        solo.terminalSpeed = .infinity
        #expect(OnlineSeating.raceTuning(solo, pilots: 2).terminalSpeed == 0.5)

        solo.terminalSpeed = 0.15
        let host = OnlineSeating.raceTuning(solo, pilots: 2)
        let envelope = WireEnvelope(
            sequence: 1,
            payload: .go(race: 1, tuning: host, series: GrandPrix(rounds: 2, cars: 8), inputDelayTicks: 8)
        )
        let back = try WireCodec().decode(WireCodec().encode(envelope))
        guard case let .go(_, guestTuning, _, _) = back.payload else {
            Issue.record("GO did not decode")
            return
        }
        #expect(guestTuning.terminalSpeed == 0.15)
        #expect(guestTuning.configuration.terminalSpeed == 0.15)
    }

    @Test("Customs stay solo: a host on one races a built-in, a guest handed one refuses it")
    func customTracksStaySolo() {
        #expect(TrackCatalog.onlineTracks.map(\.id) == TrackCatalog.builtInBlueprints.map(\.id))

        var solo = TrackTuningSnapshot.defaults
        solo.trackID = "custom_berm_circuit"
        #expect(OnlineSeating.raceTuning(solo, pilots: 2).trackID == TrackCatalog.builtInBlueprints[0].id)
        solo.trackID = "serpent"
        #expect(OnlineSeating.raceTuning(solo, pilots: 2).trackID == "serpent")

        // What an older host still sends: said and refused, not swapped for
        // track zero with the host's ships drawn off its rails.
        var sent = TrackTuningSnapshot.defaults
        sent.trackID = "custom_iansmaze_1789752301"
        #expect(OnlineSeating.refusal(of: sent, hostName: "NOKAOI42")
            == .unknownTrack(hostName: "NOKAOI42", trackID: "custom_iansmaze_1789752301"))
        sent.trackID = "omega"
        #expect(OnlineSeating.refusal(of: sent, hostName: "NOKAOI42") == nil)

        #expect(InviteNotice.soloTrack(name: "Berm Odyssey", racing: "Ian's Maze").message
            == "BERM ODYSSEY IS SOLO ONLY · RACING IAN'S MAZE")
        #expect(InviteNotice.soloTrack(name: "Berm Odyssey", racing: nil).message
            == "BERM ODYSSEY IS SOLO ONLY · VOTE A TRACK")

        let lobby = OnlineLobby(race: 1, votes: ["A": "custom_berm_circuit", "B": "oval"])
        #expect(lobby.tally == ["oval": 1])
        #expect(lobby.winner(raced: ["iansmaze"], roll: 0) == "oval")
    }

    @Test func pilotsStartBehindEveryBot() {
        var tuning = TrackTuningSnapshot.defaults
        // A four-car grid, whatever the default field size is: this test is
        // about the order ships are placed in, not how many there are.
        tuning.rivalCount = 3
        let track = tuning.track
        let solo = TrackEngine(track: track, configuration: tuning.configuration, laps: 3)
        let online = TrackEngine(track: track, configuration: tuning.configuration, laps: 3, pilots: 3)
        let field = online.state.cars.count
        #expect(field == 4)
        // One pilot: the grid is exactly what it always was.
        #expect(solo.state.cars[0].position == track.gridSlot(field - 1, shipRadius: tuning.configuration.shipRadius).position)
        #expect(solo.state.cars[1].position == track.gridSlot(0, shipRadius: tuning.configuration.shipRadius).position)
        // Three pilots: host last, guests ahead of it, the one bot on pole.
        for (car, slot) in [(0, 3), (1, 2), (2, 1), (3, 0)] {
            #expect(online.state.cars[car].position == track.gridSlot(slot, shipRadius: tuning.configuration.shipRadius).position)
        }
    }

    // MARK: Stepping

    @Test func everyPilotFliesTheirOwnCarAndEmptySeatsFlyThemselves() {
        let tuning = TrackTuningSnapshot.defaults
        var byHand = TrackEngine(track: tuning.track, configuration: tuning.configuration, laps: 3, pilots: 3)
        var botsOnly = byHand
        var single = byHand
        for tick in 0 ..< 900 {  // 5.5 s of staging and lights, then racing
            let t = UInt64(tick)
            let host = PlayerInput(tick: t, torque: 0, thrust: true)
            byHand.step(inputs: [0: host, 2: PlayerInput(tick: t, torque: 1, thrust: true)])
            botsOnly.step(inputs: [0: host])
            single.step(input: host)
        }
        // Car 2 was steered by hand, so it went somewhere the bot would not.
        #expect(simd_distance(byHand.state.cars[2].position, botsOnly.state.cars[2].position) > 0.05)
        // One input keyed to car zero is exactly the single-player step.
        #expect(botsOnly.state == single.state)
    }

    @Test func aFinishedCarIgnoresItsPilot() {
        var tuning = TrackTuningSnapshot.defaults
        tuning.laps = 1
        var engine = TrackEngine(track: tuning.track, configuration: tuning.configuration, laps: 1, pilots: 2)
        // Set up the post-flag state directly: tactical competitors can now
        // wreck an unattended guest before it reaches the flag.
        engine.state.phase = .racing
        engine.state.cars[1].finishSeconds = 1
        var steered = engine
        steered.step(inputs: [1: PlayerInput(tick: engine.state.tick, torque: 1, thrust: false, tractor: true)])
        engine.step(inputs: [:])
        #expect(steered.state.cars[1] == engine.state.cars[1])
    }

    @Test func aGuestCountsDownFromTheTickAlone() {
        let tuning = TrackTuningSnapshot.defaults
        var engine = TrackEngine(track: tuning.track, configuration: tuning.configuration, laps: 3)
        for tick in 0 ..< 400 {
            #expect(abs(TrackEngine.countdownSecondsRemaining(tick: engine.state.tick, configuration: engine.configuration)
                - engine.countdownSecondsRemaining) < 1e-9, "tick \(tick)")
            engine.step(input: .idle(tick: UInt64(tick)))
        }
    }

    // MARK: Gates

    @Test func staleAndDuplicatePacketsAreDropped() {
        var snapshots = AuthoritativeSnapshotGate()
        let r1 = snapshots.accept(tick: 10)
        #expect(r1)
        let r2 = snapshots.accept(tick: 10)
        #expect(!r2)
        let r3 = snapshots.accept(tick: 4)
        #expect(!r3)
        let r4 = snapshots.accept(tick: 11)
        #expect(r4)
        snapshots.reset()
        let r5 = snapshots.accept(tick: 0)
        #expect(r5)

        var events = MonotonicSequenceGate()
        let r6 = events.accept(sequence: 1)
        #expect(r6)
        let r7 = events.accept(sequence: 1)
        #expect(!r7)
        let r8 = events.accept(sequence: 7)
        #expect(r8)
        events.reset()
        let r9 = events.accept(sequence: 2)
        #expect(r9)
    }

    @Test func aQuietPilotsInputExpires() {
        var buffer = RemoteInputBuffer()
        let burn = PlayerInput(tick: 5, torque: 0.3, thrust: true)
        let r10 = buffer.accept(burn, at: 10)
        #expect(r10)
        // A delayed packet with an older tick fills a hole; the newest pad stays.
        let late = PlayerInput(tick: 4, torque: 0, thrust: false)
        let r11 = buffer.accept(late, at: 10.1)
        #expect(r11)
        #expect(buffer.input(forTick: 4, at: 10.1, expiringAfter: 0.5) == late)
        #expect(buffer.current(at: 10.5, expiringAfter: 0.5) == burn)
        #expect(buffer.current(at: 10.6, expiringAfter: 0.5) == nil)
        buffer.reset()
        let r12 = buffer.accept(PlayerInput(tick: 0, torque: 0, thrust: false), at: 11)
        #expect(r12)
    }

    @Test func silenceIsReportedOncePerPilot() {
        var monitor = PeerLivenessMonitor(silenceSeconds: 5)
        monitor.begin(peers: ["A", "B"], at: 0)
        let r13 = monitor.check(peers: ["A", "B"], at: 3)
        #expect(r13.isEmpty)
        monitor.heard("A", at: 4)
        let r14 = monitor.check(peers: ["A", "B"], at: 5)
        #expect(r14 == ["B"])
        let r15 = monitor.check(peers: ["A", "B"], at: 6)
        #expect(r15.isEmpty)
        let r16 = monitor.check(peers: ["A", "B"], at: 9.5)
        #expect(r16 == ["A"])
        #expect(monitor.silentPeers == ["A", "B"])
    }

    @Test func recentlyHeardCountsPacketsNotAReseededClock() {
        var monitor = PeerLivenessMonitor(silenceSeconds: 5)
        monitor.begin(peers: ["A", "B"], at: 0)
        #expect(monitor.heard(within: 2, at: 1).isEmpty)
        monitor.heard("A", at: 3)
        #expect(monitor.heard(within: 2, at: 4) == ["A"])
        // A local stall re-seeds the silence clock; that is not a packet.
        monitor.begin(peers: ["A", "B"], at: 10)
        #expect(monitor.heard(within: 2, at: 10.5).isEmpty)
        #expect(monitor.check(peers: ["A", "B"], at: 12).isEmpty)
        monitor.reset()
        #expect(monitor.heard(within: 100, at: 12).isEmpty)
    }

    @Test func lifecycleOnlyTakesRaceDataWhileRacing() {
        var lifecycle = OnlineMatchLifecycle()
        #expect(!lifecycle.acceptsNetworkMessages)
        lifecycle.beginConfiguration()
        #expect(lifecycle.acceptsNetworkMessages && !lifecycle.acceptsGameplayData)
        lifecycle.beginMatch()
        #expect(lifecycle.acceptsGameplayData)
        lifecycle.finish()
        #expect(!lifecycle.acceptsNetworkMessages)
    }

    // MARK: The guest's view

    @Test func aGuestSeesTheirOwnCarAsCarZero() {
        var state = raced(.defaults, pilots: 3, seconds: 6).state
        state.cars[2].finishSeconds = 50
        state.finishOrder = [2, 0]
        state.phase = .finished // the host took the flag
        let guest = state.localized(for: 2)
        #expect(guest.cars[0] == state.cars[2])
        #expect(guest.cars[2] == state.cars[0])
        #expect(guest.cars[1] == state.cars[1])
        #expect(guest.finishOrder == [0, 2])
        #expect(guest.phase == .finished)
        #expect(guest.place(of: 0) == state.place(of: 2))

        let stillFlying = state.localized(for: 1)
        #expect(stillFlying.phase == .racing)
        #expect(state.localized(for: 0) == state)
    }

    @Test func aGuestsFlagComesFromTheirOwnCar() {
        let host: [TrackEvent] = [
            .lapCompleted(car: 2, lap: 1, seconds: 30),
            .lapCompleted(car: 0, lap: 1, seconds: 31),
            .carFinished(car: 0, place: 1),
            .raceFinished(place: 1),
            .shipContact(first: 0, second: 2, position: .zero, severity: 0.5),
            .carFinished(car: 2, place: 2),
        ]
        let guest = host.localized(for: 2)
        #expect(guest == [
            .lapCompleted(car: 0, lap: 1, seconds: 30),
            .lapCompleted(car: 2, lap: 1, seconds: 31),
            .carFinished(car: 2, place: 1),
            .shipContact(first: 2, second: 0, position: .zero, severity: 0.5),
            .carFinished(car: 0, place: 2),
            .raceFinished(place: 2),
        ])
        // The guest's scores see their own laps and a P2, not a win.
        var tracker = LeaderboardTracker()
        let submissions = tracker.consume(guest, trackID: "serpent", fieldSize: 4)
        #expect(submissions == [.lap(leaderboardID: "astrocross.bestlap.superpent", hundredths: 3000)])
        #expect(host.localized(for: 0) == host)
    }

    @Test func smoothingDrawsBetweenSnapshotsAndRunsOnPastTheNewest() {
        var state = raced(.defaults, seconds: 6).state
        // Pinned to a 1× clock: the run-on scales with the race clock
        // (SlowMotionTests), this test pins the keyframe timing.
        state.timeScale = 1
        state.slowSeconds = 0
        state.cars[1].velocity = SIMD2(1, 0)
        var smoothing = RaceSmoothing(renderDelay: 0, maximumDelay: 0)
        let step = smoothing.stepDuration
        // Two snapshots four ticks apart, the host's clock at zero lag.
        var a = state
        a.tick = 1200
        var b = state
        b.tick = 1204
        b.cars[1].position.x += 4 * step
        smoothing.insert(a, arrivedAt: 1200 * step)
        smoothing.insert(b, arrivedAt: 1204 * step)

        // Halfway between them in host time: halfway between them on screen.
        let mid = smoothing.shown(at: 1202 * step, transit: 0)!
        #expect(abs(mid.cars[1].position.x - (a.cars[1].position.x + 2 * step)) < 1e-9)
        #expect(mid.cars[0] == b.cars[0])

        // Past the newest the ships run on along their velocity, but not far.
        let later = smoothing.shown(at: 1204 * step + 5, transit: 0)!
        let lead = b.cars[1].velocity * smoothing.maximumLead
        #expect(simd_distance(later.cars[1].position, b.cars[1].position + lead) < 1e-9)
        let lead2 = b.cars[2].velocity * smoothing.maximumLead

        // A faster packet says the host's clock is 10 ms further along. The
        // playhead is eased onto that, a fraction of a frame at a time, not
        // jumped: the ship's next step is a frame's motion plus under a
        // millisecond (`RaceSmoothing.catchUpTime`), where the old clock
        // moved it 10 ms at once and kept the difference as an offset.
        var c = b
        c.tick = 1208
        c.cars[1].position = b.cars[1].position + SIMD2(4 * step, 0)
        smoothing.insert(c, arrivedAt: 1208 * step)
        let before = smoothing.shown(at: 1208 * step, transit: 0)!
        #expect(abs(before.cars[1].position.x - (c.cars[1].position.x)) < 1e-9)
        var d = c
        d.tick = 1212
        d.cars[1].position = c.cars[1].position + SIMD2(4 * step, 0)
        smoothing.insert(d, arrivedAt: 1212 * step - 0.01)
        let frame = 1.0 / 60
        let next = smoothing.shown(at: 1208 * step + frame, transit: 0)!
        let moved = next.cars[1].position.x - before.cars[1].position.x
        #expect(moved > frame, "the playhead did not move towards the new clock")
        #expect(moved < frame + 0.001, "the playhead jumped \(moved - frame)")
    }

    /// Snapshots every four ticks, landing anything up to 40 ms late: a
    /// rival on screen must still move at one steady speed. The old
    /// extrapolate-from-arrival drawing surged it ahead on every packet.
    @Test func rivalsGlideThroughJitteredSnapshots() {
        var state = raced(.defaults, seconds: 6).state
        state.phase = .racing
        let speed = 3.0
        state.cars[1].velocity = SIMD2(speed, 0)
        var smoothing = RaceSmoothing()
        let step = smoothing.stepDuration
        var seed: UInt64 = 7
        func noise() -> Double {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Double(seed >> 33) / Double(1 << 31)
        }
        let transit = 0.03
        let startX = state.cars[1].position.x
        var nextTick: UInt64 = 0
        var now = 0.0
        var lastX: Double?
        var steps: [Double] = []
        while now < 4 {
            while Double(nextTick) * step + transit <= now {
                var snapshot = state
                snapshot.tick = nextTick
                snapshot.cars[1].position.x += speed * Double(nextTick) * step
                smoothing.insert(snapshot, arrivedAt: Double(nextTick) * step + transit + 0.04 * noise())
                nextTick += 4
            }
            let dt = 1.0 / 60
            smoothing.decay(dt: dt)
            if let shown = smoothing.shown(at: now, transit: transit), now > 1 {
                let x = shown.cars[1].position.x - startX
                if let lastX { steps.append((x - lastX) / dt) }
                lastX = x
                // Never more than a quarter second behind the host.
                #expect(speed * (now - 0.25) <= x && x <= speed * (now + 0.01))
            }
            now += dt
        }
        let slowest = steps.min()!
        let fastest = steps.max()!
        #expect(slowest > speed * 0.7, "stalled to \(slowest)")
        #expect(fastest < speed * 1.3, "surged to \(fastest)")
    }

    @Test func hostFieldSmoothingGlidesRemoteCarsBetweenFrames() {
        var state = raced(.defaults, seconds: 6).state
        state.phase = .racing
        state.cars[1].velocity = SIMD2(2.5, 0)
        var smoothing = RaceSmoothing()
        let step = smoothing.stepDuration
        for frame in 0 ..< 240 {
            state.tick = UInt64(frame)
            state.cars[1].position.x = 2.5 * Double(frame) * step
            smoothing.insert(state, arrivedAt: Double(frame) * step)
            let shown = smoothing.shown(at: Double(frame) * step, transit: 0.05)!
            if frame > 1 {
                let delta = shown.cars[1].position.x - state.cars[1].position.x
                #expect(abs(delta) < 0.35, "remote car jumped \(delta) at frame \(frame)")
            }
        }
    }
}
