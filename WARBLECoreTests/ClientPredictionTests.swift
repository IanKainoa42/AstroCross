import Foundation
import Testing
import simd
@testable import WARBLECore

/// One ship, no rivals, more laps than anyone flies in a test.
private func soloTuning(_ trackID: String) -> TrackTuningSnapshot {
    var tuning = TrackTuningSnapshot.defaults
    tuning.trackID = trackID
    tuning.rivalCount = 0
    tuning.laps = 99
    // These tests isolate continuous flight and reconciliation. Wrecks are
    // authoritative events and deliberately stop a host before its guest.
    tuning.crashOutMode = false
    return tuning
}

/// A pilot flying hard enough to hit the rails: full burn, the stick swept
/// side to side, the odd retro.
private func pads(tick: Int) -> PlayerInput {
    let t = Double(tick) / 120
    return PlayerInput(
        tick: UInt64(tick),
        torque: sin(t * 1.9) * 0.95,
        thrust: tick % 400 < 340,
        tractor: tick % 900 < 30
    )
}

private func isStrike(_ event: TrackEvent) -> Bool {
    if case .railStrike = event { true } else { false }
}

/// A host and one guest in seat zero, joined by a link that takes `delay`
/// ticks each way. Pads go every other tick and the host holds the latest
/// between packets; a snapshot goes every fourth tick, as in the app.
private struct Table {
    let tuning: TrackTuningSnapshot
    let delay: Int
    var host: TrackEngine
    var acknowledger = InputAcknowledger()
    var guest: ShipPredictor
    var padsInFlight: [(arrives: Int, input: PlayerInput)] = []
    var snapshotsInFlight: [(arrives: Int, snapshot: RaceSnapshot)] = []
    var latest: PlayerInput?
    var held = PlayerInput.idle(tick: 0)
    var tick = 0
    /// Every reconciliation's correction, in order.
    var corrections: [Double] = []
    /// Pad packets the link loses, by the tick they were sent.
    var dropped: Set<Int> = []
    /// The rails and ruts as the guest has heard them: a quarter second and
    /// a second behind the host, plus the transit, as in the session.
    var rails: RailDeformation
    var railsTick: UInt64 = 0
    var ruts: TrackRutMap
    var rutsTick: UInt64 = 0
    var sentRailRevision: UInt64 = 0
    var sentRuts: TrackRutMap?
    var railsInFlight: [(arrives: Int, rails: RailSnapshot)] = []
    var rutsInFlight: [(arrives: Int, carved: RutSnapshot)] = []

    init(trackID: String, delay: Int) {
        tuning = soloTuning(trackID)
        self.delay = delay
        host = TrackEngine(track: tuning.track, configuration: tuning.configuration, laps: tuning.racedLaps, pilots: 1)
        host.state.phase = .racing
        guest = ShipPredictor(track: tuning.track, configuration: tuning.configuration, car: host.state.cars[0])
        rails = host.state.deformation
        ruts = host.state.rutMap
    }

    mutating func run(ticks: Int) {
        for _ in 0 ..< ticks { step() }
    }

    mutating func step() {
        tick += 1
        // The guest: rails, ruts and snapshots that have landed, then this
        // tick's pads.
        while let first = railsInFlight.first, first.arrives <= tick {
            railsInFlight.removeFirst()
            rails = first.rails.deformation
            railsTick = first.rails.inputTick(forCar: 0) ?? 0
        }
        while let first = rutsInFlight.first, first.arrives <= tick {
            rutsInFlight.removeFirst()
            ruts = first.carved.applied(to: ruts)
            rutsTick = first.carved.inputTick(forCar: 0) ?? 0
        }
        while let first = snapshotsInFlight.first, first.arrives <= tick {
            snapshotsInFlight.removeFirst()
            guest.reconcile(
                authoritative: first.snapshot.state(deformation: rails, rutMap: ruts).cars[0],
                acknowledgedTick: first.snapshot.inputTick(forCar: 0) ?? 0,
                phase: .racing,
                rails: rails,
                railsTick: railsTick,
                ruts: ruts,
                rutsTick: rutsTick
            )
            corrections.append(guest.lastCorrection)
        }
        if tick % 2 == 0 {
            held = pads(tick: tick)
            if !dropped.contains(tick) { padsInFlight.append((tick + delay, held)) }
        }
        var flown = held
        flown.tick = UInt64(tick)
        guest.advance(flown, phase: .racing)
        stepHost()
    }

    /// The host: the newest pads that have landed, held until the next.
    /// It waits at the grid until the first packet, as a host does.
    mutating func stepHost() {
        while let first = padsInFlight.first, first.arrives <= tick {
            padsInFlight.removeFirst()
            latest = first.input
        }
        guard let latest else { return }
        host.step(inputs: [0: latest])
        acknowledger.step(inputs: [0: latest])
        if tick % 4 == 0 {
            snapshotsInFlight.append((tick + delay, RaceSnapshot(host.state, inputTicks: acknowledger.applied)))
        }
        if tick % 30 == 0, host.state.deformation.revision != sentRailRevision {
            sentRailRevision = host.state.deformation.revision
            railsInFlight.append((tick + delay, RailSnapshot(host.state.deformation, inputTicks: acknowledger.applied)))
        }
        if tick % 120 == 0 {
            let carved = RutSnapshot(host.state.rutMap, since: sentRuts, inputTicks: acknowledger.applied)
            sentRuts = host.state.rutMap
            if !carved.isEmpty { rutsInFlight.append((tick + delay, carved)) }
        }
    }

    /// Lets the pads still on the wire reach the host, with the guest frozen:
    /// afterwards the host has flown everything the guest has.
    mutating func drainHost() {
        for _ in 0 ..< delay {
            tick += 1
            stepHost()
        }
    }
}

@Suite("Client prediction") struct ClientPredictionTests {
    // MARK: The per-ship step

    @Test(arguments: ["oval", "serpent"]) func stepShipIsTheEngineTickForTick(trackID: String) {
        let tuning = soloTuning(trackID)
        var engine = TrackEngine(track: tuning.track, configuration: tuning.configuration, laps: tuning.racedLaps, pilots: 1)
        // Launch grading belongs to the engine; this test compares only
        // racing integration, not the green-light boost.
        engine.state.phase = .racing
        var ship = engine.state.cars[0]
        var strikes = 0
        for tick in 0 ..< 120 * 12 {
            let input = pads(tick: tick)
            let stepped = TrackEngine.stepShip(
                ship,
                control: input,
                track: tuning.track,
                configuration: tuning.configuration,
                deformation: engine.state.deformation,
                rutMap: engine.state.rutMap,
                phase: engine.state.phase
            )
            engine.step(input: input)
            ship = stepped.car
            strikes += stepped.events.filter(isStrike).count
            guard ship == engine.state.cars[0] else {
                Issue.record("\(trackID): tick \(tick) drifted from the engine")
                return
            }
        }
        #expect(strikes > 0, "\(trackID): the script should hit the rails")
    }

    @Test func stepShipHoldsStillThroughTheCountdown() {
        let tuning = soloTuning("oval")
        let engine = TrackEngine(track: tuning.track, configuration: tuning.configuration, laps: tuning.racedLaps, pilots: 1)
        let stepped = TrackEngine.stepShip(
            engine.state.cars[0],
            control: PlayerInput(tick: 1, torque: 1, thrust: true),
            track: tuning.track,
            configuration: tuning.configuration,
            deformation: engine.state.deformation,
            rutMap: engine.state.rutMap,
            phase: .countdown
        )
        #expect(stepped.car == engine.state.cars[0])
        #expect(stepped.events.isEmpty)
    }

    // MARK: Prediction against a delayed host

    @Test(arguments: [6, 12, 20]) func thePredictedShipIsWhereTheHostPutsIt(delay: Int) {
        var table = Table(trackID: "serpent", delay: delay)
        table.run(ticks: 120 * 20)
        let predicted = table.guest.car
        table.drainHost()
        let hosted = table.host.state.cars[0]

        let gap = simd_length(predicted.position - hosted.position)
        #expect(gap < 0.02, "delay \(delay): \(gap) apart once the host caught up")
        #expect(abs(remainder(predicted.heading - hosted.heading, 2 * .pi)) < 0.02)
        #expect(simd_length(predicted.velocity - hosted.velocity) < 0.1)
        #expect(table.guest.snapCount == 0)
        // A round trip's worth of pads is always in flight, plus a snapshot.
        #expect(table.guest.unacknowledgedCount <= 2 * delay + 4, "\(table.guest.unacknowledgedCount) pads unacknowledged")
        let settled = table.corrections.dropFirst(10)
        #expect(!settled.isEmpty)
        #expect(settled.max() ?? 1 < 0.05, "worst correction \(settled.max() ?? -1)")
    }

    @Test func aLostPadPacketIsCorrectedNotSnapped() {
        var table = Table(trackID: "serpent", delay: 12)
        table.run(ticks: 400)
        let before = table.corrections.count
        table.dropped = [402, 404]
        table.run(ticks: 200)
        let after = table.corrections[before...]
        #expect(after.max() ?? 0 > 0, "the held pads should have moved the host off the prediction")
        #expect(table.guest.snapCount == 0, "a two-packet hole is eased, not snapped")
        table.drainHost()
        #expect(simd_length(table.guest.car.position - table.host.state.cars[0].position) < 0.02)
    }

    @Test func aCorrectionEasesOutInsteadOfJumping() {
        let tuning = soloTuning("oval")
        let engine = TrackEngine(track: tuning.track, configuration: tuning.configuration, laps: tuning.racedLaps, pilots: 1)
        var predictor = ShipPredictor(track: tuning.track, configuration: tuning.configuration, car: engine.state.cars[0])
        for tick in 1 ... 60 {
            predictor.advance(PlayerInput(tick: UInt64(tick), torque: 0, thrust: true), phase: .racing)
        }
        let shown = predictor.displayed.position
        var authoritative = predictor.car
        authoritative.position += SIMD2(0, 0.1)

        predictor.reconcile(authoritative: authoritative, acknowledgedTick: 60, phase: .racing, on: engine)
        #expect(abs(predictor.lastCorrection - 0.1) < 1e-9)
        #expect(predictor.car.position == authoritative.position)
        #expect(simd_length(predictor.displayed.position - shown) < 1e-9, "the frame after a correction draws the ship where it was")
        predictor.decay(dt: 0.3)
        #expect(simd_length(predictor.displayed.position - predictor.car.position) < 0.005, "and a third of a second later it has eased onto the truth")
        #expect(predictor.snapCount == 0)

        authoritative.position += SIMD2(1, 0)
        predictor.reconcile(authoritative: authoritative, acknowledgedTick: 60, phase: .racing, on: engine)
        #expect(predictor.snapCount == 1)
        #expect(predictor.displayed.position == authoritative.position, "a whole ship-length off is a snap")
    }

    @Test func aHostAheadOfTheGuestPullsItsClockForward() {
        let tuning = soloTuning("oval")
        let engine = TrackEngine(track: tuning.track, configuration: tuning.configuration, laps: tuning.racedLaps, pilots: 1)
        var predictor = ShipPredictor(track: tuning.track, configuration: tuning.configuration, car: engine.state.cars[0])
        for tick in 1 ... 10 {
            predictor.advance(PlayerInput(tick: UInt64(tick), torque: 0, thrust: true), phase: .racing)
        }
        #expect(predictor.unacknowledgedCount == 10)
        predictor.reconcile(authoritative: engine.state.cars[0], acknowledgedTick: 50, phase: .racing, on: engine)
        #expect(predictor.tick == 50)
        #expect(predictor.unacknowledgedCount == 0)
        #expect(predictor.car == engine.state.cars[0].withPlacement(on: tuning.track))
        // Stale pads are ignored; the next fresh tick flies.
        #expect(predictor.advance(PlayerInput(tick: 30, torque: 0, thrust: true), phase: .racing).isEmpty)
        #expect(predictor.tick == 50)
        predictor.advance(PlayerInput(tick: 51, torque: 0, thrust: true), phase: .racing)
        #expect(predictor.tick == 51)
        #expect(predictor.unacknowledgedCount == 1)
    }

    @Test func theGuestRidesTheDentItJustMadeUntilTheHostConfirmsIt() {
        // Rails and ruts from the host only every half second: between two,
        // the guest's own dents and wear stay in its copies across
        // reconciliations, so its ship rides them as the host's does. Each
        // packet then takes them over, and nothing changes under the ship.
        let tuning = soloTuning("serpent")
        var host = TrackEngine(track: tuning.track, configuration: tuning.configuration, laps: tuning.racedLaps, pilots: 1)
        host.state.phase = .racing
        var predictor = ShipPredictor(track: tuning.track, configuration: tuning.configuration, car: host.state.cars[0])
        var rails = (copy: host.state.deformation, tick: UInt64(0))
        var ruts = (copy: host.state.rutMap, tick: UInt64(0))
        var struck = false
        for tick in 1 ... 120 * 8 {
            let input = pads(tick: tick)
            host.step(input: input)
            let strikes = predictor.advance(input, phase: .racing).filter(isStrike)
            struck = struck || !strikes.isEmpty
            if tick % 60 == 0 {
                rails = (host.state.deformation, UInt64(tick))
                ruts = (host.state.rutMap, UInt64(tick))
            }
            guard tick % 4 == 0 else { continue }
            predictor.reconcile(
                authoritative: host.state.cars[0],
                acknowledgedTick: UInt64(tick),
                phase: .racing,
                rails: rails.copy,
                railsTick: rails.tick,
                ruts: ruts.copy,
                rutsTick: ruts.tick
            )
            guard predictor.lastCorrection == 0,
                  predictor.deformation.left == host.state.deformation.left,
                  predictor.deformation.right == host.state.deformation.right,
                  predictor.rutMap.wear == host.state.rutMap.wear
            else {
                Issue.record("tick \(tick): the guest's track fell behind the host's, \(predictor.lastCorrection) correction")
                return
            }
        }
        #expect(struck)
        #expect(predictor.deformation.deepest > 0)
        #expect(predictor.deformation == host.state.deformation, "the last packet carried every dent, and took them over")
    }

    @Test func rutDeltasAddUpToTheHostsMap() throws {
        let tuning = soloTuning("oval")
        var host = TrackEngine(track: tuning.track, configuration: tuning.configuration, laps: tuning.racedLaps, pilots: 1)
        host.state.phase = .racing
        var guest = TrackRutMap(sampleCount: tuning.track.samples.count)
        var sent: TrackRutMap?
        var deltas: [RutSnapshot] = []
        for tick in 0 ..< 120 * 45 {
            host.step(input: pads(tick: tick))
            if tick % 120 == 119 {
                let carved = RutSnapshot(host.state.rutMap, since: sent)
                sent = host.state.rutMap
                guard !carved.isEmpty else { continue }
                deltas.append(carved)
                let codec = WireCodec()
                let data = try codec.encode(WireEnvelope(sequence: UInt64(tick), payload: .ruts(carved)))
                guard case let .ruts(received) = try codec.decode(data).payload else {
                    Issue.record("not a rut delta")
                    return
                }
                #expect(received == carved)
                guest = received.applied(to: guest)
            }
        }
        #expect(host.state.rutMap.wear.contains { $0 > 0.05 }, "the ovals should have carved a groove by now")
        let whole = RutSnapshot(host.state.rutMap).applied(to: TrackRutMap(sampleCount: tuning.track.samples.count))
        #expect(guest.wear == whole.wear, "deltas in order rebuild the whole map")
        #expect(guest.revision == host.state.rutMap.revision)
        for (index, level) in guest.wear.enumerated() {
            #expect(abs(level - host.state.rutMap.wear[index]) <= 1.5 / 65535 / 2 + 1e-6)
        }
        #expect(deltas.count > 1)
        #expect(deltas.last!.indices.count < whole.wear.filter { $0 > 0 }.count, "a delta is smaller than the map")
    }

    // MARK: Bookkeeping

    @Test func inputHistoryKeepsOnlyWhatTheHostHasNotFlown() {
        var history = InputHistory(capacity: 240)
        for tick in 1 ... 300 {
            let recorded = history.record(.idle(tick: UInt64(tick)))
            #expect(recorded)
        }
        #expect(history.count == 240)
        #expect(history.oldestTick == 61)
        #expect(history.newestTick == 300)
        let repeated = history.record(.idle(tick: 300))
        #expect(!repeated, "a repeat is dropped")
        let older = history.record(.idle(tick: 120))
        #expect(!older, "so is an older tick")

        history.acknowledge(through: 100)
        #expect(history.count == 200)
        #expect(history.oldestTick == 101)
        #expect(history.unacknowledged(after: 250).map(\.tick) == Array(251 ... 300))
        #expect(history.unacknowledged(after: 300).isEmpty)
        history.acknowledge(through: 1_000)
        #expect(history.isEmpty)
    }

    @Test func theAcknowledgerWalksHeldPadsAndNeverStepsBack() {
        var acknowledger = InputAcknowledger()
        acknowledger.step(inputs: [1: .idle(tick: 10), 2: .idle(tick: 7)])
        #expect(acknowledger.applied == [1: 10, 2: 7])
        acknowledger.step(inputs: [1: .idle(tick: 10), 2: .idle(tick: 7)])
        #expect(acknowledger.applied == [1: 11, 2: 8], "held pads count up a tick at a time")
        acknowledger.step(inputs: [1: .idle(tick: 14), 2: .idle(tick: 7)])
        #expect(acknowledger.applied == [1: 14, 2: 9], "a newer packet moves on")
        acknowledger.step(inputs: [1: .idle(tick: 12), 2: .idle(tick: 7)])
        #expect(acknowledger.applied == [1: 15, 2: 10], "a packet behind the walk never moves it back")
        acknowledger.step(inputs: [1: .idle(tick: 12)])
        #expect(acknowledger.applied == [1: 16], "a quiet seat is forgotten")
        acknowledger.step(inputs: [1: .idle(tick: 12), 2: .idle(tick: 40)])
        #expect(acknowledger.applied == [1: 17, 2: 40], "and starts again from its next packet")
        acknowledger.reset()
        #expect(acknowledger.applied.isEmpty)
    }

    @Test func theSnapshotCarriesEveryPilotsAcknowledgedTick() throws {
        var tuning = TrackTuningSnapshot.defaults
        tuning.trackID = "oval"
        let engine = TrackEngine(track: tuning.track, configuration: tuning.configuration, laps: tuning.racedLaps, pilots: 3)
        let snapshot = RaceSnapshot(engine.state, race: 2, inputTicks: [1: 4_000, 2: 123_456_789])
        let codec = WireCodec()
        let data = try codec.encode(WireEnvelope(sequence: 1, payload: .snapshot(snapshot)))
        guard case let .snapshot(received) = try codec.decode(data).payload else {
            Issue.record("not a snapshot")
            return
        }
        #expect(received == snapshot)
        #expect(received.inputTick(forCar: 0) == nil, "the host's own pads never cross the wire")
        #expect(received.inputTick(forCar: 1) == 4_000)
        #expect(received.inputTick(forCar: 2) == 123_456_789)
        #expect(received.inputTick(forCar: 3) == nil)
        #expect(received.inputTick(forCar: 9) == nil)
    }
}

private extension CarState {
    /// What `ShipPredictor.reconcile` rebuilds that the wire does not carry.
    func withPlacement(on track: TrackGeometry) -> CarState {
        var car = self
        let placement = track.placement(of: position, near: sampleIndex)
        car.lastProgress = placement.progress
        car.railOffset = placement.offset
        return car
    }
}

private extension ShipPredictor {
    /// Reconciles against a track the host has never sent anew.
    mutating func reconcile(authoritative: CarState, acknowledgedTick: UInt64, phase: RacePhase, on engine: TrackEngine) {
        reconcile(
            authoritative: authoritative,
            acknowledgedTick: acknowledgedTick,
            phase: phase,
            rails: engine.state.deformation,
            railsTick: 0,
            ruts: engine.state.rutMap,
            rutsTick: 0
        )
    }
}
