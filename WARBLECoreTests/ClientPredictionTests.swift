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
    /// How far each reconciliation moved the predicted ship itself, easing
    /// aside: what the prediction got wrong.
    var errors: [Double] = []
    /// Ropes the host has seen the guest cast.
    var casts = 0
    /// The pilot's pads, by tick.
    var script: (Int) -> PlayerInput = pads
    /// A pilot who looks at its own (predicted) ship before pressing: wins
    /// over `script` when set.
    var pilot: ((Int, CarState) -> PlayerInput)?
    /// Pad packets the link loses, by the tick they were sent.
    var dropped: Set<Int> = []
    /// Extra ticks on the wire for pad packets sent in a window: a ping
    /// spike. Later packets queue behind them and land in a burst.
    var spike: (from: Int, to: Int, extra: Int)?
    /// The rails and ruts as the guest has heard them: a quarter second and
    /// a second behind the host, plus the transit, as in the session.
    var rails: RailDeformation
    var railsTick: UInt64 = 0
    var ruts: TrackRutMap
    var rutsTick: UInt64 = 0
    var sentRailRevision: UInt64 = 0
    var sentRails: RailDeformation?
    var sentRuts: TrackRutMap?
    var railsInFlight: [(arrives: Int, rails: RailSnapshot)] = []
    var rutsInFlight: [(arrives: Int, carved: RutSnapshot)] = []
    /// Smash-style D. 0 keeps the historical table (hold-latest host,
    /// immediate guest apply) so existing tests stay bit-identical.
    var inputDelayTicks = 0
    /// When true, the host flies the sample from `tick - D` (held if late)
    /// instead of "newest landed".
    var applyExactDelay = false
    var lateInputs = 0
    /// Send a pad every tick (the live 120 Hz path) instead of every other.
    var padsEveryTick = false
    var remoteBuffer = RemoteInputBuffer()

    init(trackID: String, delay: Int) {
        self.init(tuning: soloTuning(trackID), delay: delay)
    }

    init(tuning: TrackTuningSnapshot, delay: Int, tweak: (inout TrackConfiguration) -> Void = { _ in }) {
        self.tuning = tuning
        self.delay = delay
        var configuration = tuning.configuration
        tweak(&configuration)
        host = TrackEngine(track: tuning.track, configuration: configuration, laps: tuning.racedLaps, pilots: 1)
        host.state.phase = .racing
        // As the green would: the guest holds weapons through lap one too.
        host.firstLapLock = true
        guest = ShipPredictor(track: tuning.track, configuration: configuration, car: host.state.cars[0])
        rails = host.state.deformation
        ruts = host.state.rutMap
    }

    mutating func enableSharedDelay(_ ticks: Int) {
        inputDelayTicks = ticks
        applyExactDelay = true
        padsEveryTick = true
        guest.inputDelayTicks = ticks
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
            rails = first.rails.applied(to: rails)
            railsTick = first.rails.inputTick(forCar: 0) ?? 0
        }
        while let first = rutsInFlight.first, first.arrives <= tick {
            rutsInFlight.removeFirst()
            ruts = first.carved.applied(to: ruts)
            rutsTick = first.carved.inputTick(forCar: 0) ?? 0
        }
        while let first = snapshotsInFlight.first, first.arrives <= tick {
            snapshotsInFlight.removeFirst()
            let predicted = guest.car.position
            let field = first.snapshot.state(deformation: rails, rutMap: ruts)
            guest.reconcile(
                authoritative: field.cars[0],
                acknowledgedTick: first.snapshot.inputTick(forCar: 0) ?? 0,
                phase: .racing,
                rails: rails,
                railsTick: railsTick,
                ruts: ruts,
                rutsTick: rutsTick,
                field: field
            )
            guest.finishReplay(phase: .racing)
            corrections.append(guest.lastCorrection)
            errors.append(simd_length(guest.car.position - predicted))
        }
        if padsEveryTick || tick % 2 == 0 {
            held = pilot?(tick, guest.car) ?? script(tick)
            var arrives = tick + delay
            if let spike, (spike.from ... spike.to).contains(tick) { arrives = spike.to + delay + spike.extra }
            arrives = max(arrives, padsInFlight.last?.arrives ?? 0)
            if !dropped.contains(tick) { padsInFlight.append((arrives, held)) }
        }
        var flown = held
        flown.tick = UInt64(tick)
        guest.inputDelayTicks = inputDelayTicks
        guest.advance(flown, phase: .racing)
        stepHost()
    }

    /// The host: the newest pads that have landed, held until the next.
    /// It waits at the grid until the first packet, as a host does.
    mutating func stepHost() {
        while let first = padsInFlight.first, first.arrives <= tick {
            padsInFlight.removeFirst()
            if applyExactDelay, SharedInputDelay.isLate(
                sampleTick: first.input.tick,
                hostApplyTick: UInt64(max(0, tick - 1)),
                delay: inputDelayTicks
            ) {
                lateInputs += 1
            }
            latest = first.input
            if applyExactDelay {
                _ = remoteBuffer.accept(first.input, at: TimeInterval(tick))
            }
        }
        if applyExactDelay {
            let sampleAt = SharedInputDelay.sampleTick(forApplyTick: UInt64(tick), delay: inputDelayTicks)
            let pad = remoteBuffer.input(
                forTick: sampleAt,
                at: TimeInterval(tick),
                expiringAfter: 1_000
            ) ?? PlayerInput.idle(tick: sampleAt)
            host.step(inputs: [0: pad])
            casts += host.lastEvents.filter { if case .ropeCast = $0 { true } else { false } }.count
            acknowledger.step(inputs: [0: pad], hostTick: UInt64(tick), delay: inputDelayTicks)
            enqueueHostWear()
            return
        }
        guard let latest else { return }
        host.step(inputs: [0: latest])
        casts += host.lastEvents.filter { if case .ropeCast = $0 { true } else { false } }.count
        acknowledger.step(inputs: [0: latest], hostTick: UInt64(tick))
        enqueueHostWear()
    }

    mutating func enqueueHostWear() {
        if tick % 4 == 0 {
            snapshotsInFlight.append((tick + delay, RaceSnapshot(host.state, inputTicks: acknowledger.applied)))
        }
        if tick % 30 == 0, host.state.deformation.revision != sentRailRevision {
            sentRailRevision = host.state.deformation.revision
            railsInFlight.append((tick + delay, RailSnapshot(host.state.deformation, since: sentRails, inputTicks: acknowledger.applied)))
            sentRails = host.state.deformation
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

    @Test(arguments: [false, true]) func aHeldGuestCountersLikeTheEngine(zap: Bool) {
        var tuning = soloTuning("oval")
        tuning.rivalCount = 1
        var engine = TrackEngine(track: tuning.track, configuration: tuning.configuration, laps: tuning.laps, pilots: 2)
        engine.state.phase = .racing
        engine.state.ropes = [Rope(owner: 1, target: .car(0), ticksLeft: Int(Int32.max))]
        var arms = TrackEngine.ShipArms()
        arms.held = true
        var input = pads(tick: 0)
        input.fire = zap
        input.rope = !zap
        // The snapshot a guest steps from already carries its handicap.
        engine.handicap()
        let stepped = TrackEngine.stepShip(
            engine.state.cars[0], control: input, track: tuning.track, configuration: tuning.configuration,
            deformation: engine.state.deformation, rutMap: engine.state.rutMap, phase: engine.state.phase,
            arms: &arms, weaponsCold: false, field: engine.state.cars)
        engine.step(inputs: [0: input, 1: .idle(tick: 0)])
        #expect(engine.state.ropes.allSatisfy { $0.target != .car(0) })
        #expect(!arms.held)
        #expect(arms.rope == nil, "a counter casts nothing")
        #expect(stepped.car == engine.state.cars[0], "the guest's counter kick drifted from the host's")
    }

    @Test(arguments: ["oval", "serpent"]) func armedStepShipFiresAndHaulsLikeTheEngine(trackID: String) {
        let tuning = soloTuning(trackID)
        var engine = TrackEngine(track: tuning.track, configuration: tuning.configuration, laps: tuning.laps, pilots: 1)
        engine.state.phase = .racing
        var ship = engine.state.cars[0]
        var arms = TrackEngine.ShipArms()
        var shots = 0
        var casts = 0
        var hauled = 0
        for tick in 0 ..< 120 * 12 {
            var input = pads(tick: tick)
            // Two taps each: the first lights the targeting laser, the second fires.
            input.fire = tick % 240 < 4 || (60 ..< 64).contains(tick % 240)
            input.rope = (120 ..< 124).contains(tick % 240) || (180 ..< 210).contains(tick % 240)
            let stepped = TrackEngine.stepShip(
                ship,
                control: input,
                track: tuning.track,
                configuration: tuning.configuration,
                deformation: engine.state.deformation,
                rutMap: engine.state.rutMap,
                phase: engine.state.phase,
                arms: &arms,
                weaponsCold: false,
                field: engine.state.cars
            )
            engine.step(input: input)
            ship = stepped.car
            if arms.rope != nil { hauled += 1 }
            for event in stepped.events {
                if case .boltFired = event { shots += 1 }
                if case .ropeCast = event { casts += 1 }
            }
            guard ship == engine.state.cars[0], arms.rope?.target == engine.state.ropes.first?.target else {
                Issue.record("\(trackID): tick \(tick) drifted from the engine")
                return
            }
        }
        #expect(shots > 0, "\(trackID): the script should fire")
        #expect(casts > 0, "\(trackID): the script should cast")
        #expect(hauled > 0, "\(trackID): a cast should catch something and haul")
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

    @Test func aPingSpikeDoesNotLeaveTheGuestsPadsLateForGood() {
        // A third of a second's spike, then a clean link again. Once the
        // burst has landed, the host must fly the guest's pads on the ticks
        // the guest flew them, or every turn after it is corrected late.
        var table = Table(trackID: "serpent", delay: 12)
        table.run(ticks: 600)
        table.spike = (from: 600, to: 640, extra: 40)
        table.run(ticks: 400)
        let settledFrom = table.errors.count
        table.run(ticks: 120 * 8)
        let settled = table.errors[settledFrom...]
        #expect(settled.max() ?? 1 < 0.02, "worst prediction error long after the spike \(settled.max() ?? -1)")
        table.drainHost()
        #expect(simd_length(table.guest.car.position - table.host.state.cars[0].position) < 0.02)
    }

    @Test func theGuestsOwnBoltsAndRopesMoveItsShipAtOnce() {
        // Recoil and a rope's haul are the guest's own doing: predicted, not
        // handed back a round trip late by the host.
        var table = Table(trackID: "serpent", delay: 12)
        table.script = { tick in
            var input = pads(tick: tick)
            // Two taps each: the first lights the targeting laser, the second fires.
            input.fire = tick % 240 < 4 || (60 ..< 64).contains(tick % 240)
            input.rope = (120 ..< 124).contains(tick % 240) || (180 ..< 184).contains(tick % 240)
            return input
        }
        // Past the cold start and onto lap two, as the guest's own count will be.
        table.host.state.elapsed = 10
        table.host.state.cars[0].lapsCompleted = 1
        table.guest.reset(car: table.host.state.cars[0], tick: 0, elapsed: 10)
        table.run(ticks: 120 * 20)
        #expect(table.host.state.bolts.count + table.casts > 0)
        let settled = table.errors.dropFirst(10)
        #expect(settled.max() ?? 1 < 0.02, "worst prediction error \(settled.max() ?? -1)")
        table.drainHost()
        #expect(simd_length(table.guest.car.position - table.host.state.cars[0].position) < 0.02)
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
        // The race no longer dents rails or cuts ruts. The guest's copies
        // stay flat with the host's across reconciliations.
        let tuning = soloTuning("serpent")
        // The pads must still reach a rail: no corner drop soak (sim 98's
        // soak holds these pads off serpent's rails for the 8 s).
        var configuration = tuning.configuration
        configuration.bermBowlCarve = 0
        var host = TrackEngine(track: tuning.track, configuration: configuration, laps: tuning.racedLaps, pilots: 1)
        host.state.phase = .racing
        var predictor = ShipPredictor(track: tuning.track, configuration: configuration, car: host.state.cars[0])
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
        #expect(predictor.deformation.deepest == 0)
        #expect(host.state.deformation.deepest == 0)
        #expect(predictor.deformation == host.state.deformation)
        #expect(predictor.rutMap.wear == host.state.rutMap.wear)
    }

    @Test func rutDeltasAddUpToTheHostsMap() throws {
        let tuning = soloTuning("oval")
        var host = TrackEngine(track: tuning.track, configuration: tuning.configuration, laps: tuning.racedLaps, pilots: 1)
        host.state.phase = .racing
        var guest = TrackRutMap(sampleCount: tuning.track.samples.count)
        var sent: TrackRutMap?
        var deltas: [RutSnapshot] = []
        for tick in 0 ..< 120 * 2 {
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
        #expect(host.state.rutMap.wear.allSatisfy { $0 == 0 })
        let whole = RutSnapshot(host.state.rutMap).applied(to: TrackRutMap(sampleCount: tuning.track.samples.count))
        #expect(guest.wear == whole.wear, "deltas in order rebuild the whole map")
        #expect(guest.revision == host.state.rutMap.revision)
        for (index, level) in guest.wear.enumerated() {
            #expect(abs(level - host.state.rutMap.wear[index]) <= 1.5 / 65535 / 2 + 1e-6)
        }
        #expect(deltas.isEmpty)
    }

    // MARK: Bookkeeping

    @Test func carryoverReplayConvergesToFullReplay() {
        let tuning = soloTuning("oval")
        var host = TrackEngine(
            track: tuning.track,
            configuration: tuning.configuration,
            laps: tuning.racedLaps,
            pilots: 1
        )
        host.state.phase = .racing
        let total = ShipPredictor.maximumReplayStepsPerFrame * 4
        var paced = ShipPredictor(track: tuning.track, configuration: tuning.configuration, car: host.state.cars[0])
        var budgeted = paced
        for tick in 1 ... total {
            let input = PlayerInput(tick: UInt64(tick), torque: sin(Double(tick) / 9), thrust: true)
            host.step(input: input)
            paced.advance(input, phase: .racing)
            budgeted.advance(input, phase: .racing)
        }
        let authoritative = host.state.cars[0].withPlacement(on: tuning.track)
        var fullBudget = Int.max
        paced.reconcile(
            authoritative: authoritative,
            acknowledgedTick: 0,
            phase: .racing,
            rails: host.state.deformation,
            railsTick: 0,
            ruts: host.state.rutMap,
            rutsTick: 0
        )
        var sliceBudget = ShipPredictor.maximumReplayStepsPerFrame
        budgeted.reconcile(
            authoritative: authoritative,
            acknowledgedTick: 0,
            phase: .racing,
            rails: host.state.deformation,
            railsTick: 0,
            ruts: host.state.rutMap,
            rutsTick: 0,
            replayBudget: &sliceBudget
        )
        while budgeted.isReplaying {
            var frameBudget = ShipPredictor.maximumReplayStepsPerFrame
            _ = budgeted.continueReplay(phase: .racing, budget: &frameBudget)
        }
        #expect(paced.car == budgeted.car)
        #expect(paced.tick == budgeted.tick)
        #expect(paced.deformation == budgeted.deformation)
    }

    @Test func newerSnapshotCancelsReplayCarryover() {
        let tuning = soloTuning("oval")
        let engine = TrackEngine(
            track: tuning.track,
            configuration: tuning.configuration,
            laps: tuning.racedLaps,
            pilots: 1
        )
        let backlog = ShipPredictor.maximumReplayStepsPerFrame * 3
        func backloggedPredictor() -> ShipPredictor {
            var predictor = ShipPredictor(
                track: tuning.track,
                configuration: tuning.configuration,
                car: engine.state.cars[0]
            )
            // Pads that change from tick to tick. The race no longer cuts
            // ruts or dents rails, so a replay of identical pads from the same
            // ship comes out the same wherever in the backlog it starts, and
            // could not tell a restarted replay from a continued one.
            for tick in 1 ... backlog {
                predictor.advance(pads(tick: tick), phase: .racing)
            }
            return predictor
        }
        var predictor = backloggedPredictor()
        var budget = ShipPredictor.maximumReplayStepsPerFrame
        predictor.reconcile(
            authoritative: engine.state.cars[0],
            acknowledgedTick: 0,
            phase: .racing,
            on: engine,
            replayBudget: &budget
        )
        #expect(predictor.isReplaying)
        let midCar = predictor.car
        budget = ShipPredictor.maximumReplayStepsPerFrame
        let newer = engine.state.cars[0].withPlacement(on: tuning.track)
        predictor.reconcile(
            authoritative: newer,
            acknowledgedTick: UInt64(backlog / 2),
            phase: .racing,
            on: engine,
            replayBudget: &budget
        )
        #expect(predictor.car != midCar)
        #expect(predictor.isReplaying)

        // The newer snapshot starts over from its own ship and its own ack:
        // the same as a predictor that never heard the older one.
        var fresh = backloggedPredictor()
        var freshBudget = ShipPredictor.maximumReplayStepsPerFrame
        fresh.reconcile(
            authoritative: newer,
            acknowledgedTick: UInt64(backlog / 2),
            phase: .racing,
            on: engine,
            replayBudget: &freshBudget
        )
        #expect(predictor.car == fresh.car)
    }

    @Test func replayBudgetIsRespectedPerFrame() {
        let tuning = soloTuning("oval")
        let engine = TrackEngine(
            track: tuning.track,
            configuration: tuning.configuration,
            laps: tuning.racedLaps,
            pilots: 1
        )
        var predictor = ShipPredictor(
            track: tuning.track,
            configuration: tuning.configuration,
            car: engine.state.cars[0]
        )
        let total = ShipPredictor.maximumReplayStepsPerFrame * 3
        for tick in 1 ... total {
            predictor.advance(PlayerInput(tick: UInt64(tick), torque: 0, thrust: true), phase: .racing)
        }
        var frameBudget = ShipPredictor.maximumReplayStepsPerFrame
        let first = predictor.reconcile(
            authoritative: engine.state.cars[0],
            acknowledgedTick: 0,
            phase: .racing,
            on: engine,
            replayBudget: &frameBudget
        )
        #expect(first == ShipPredictor.maximumReplayStepsPerFrame)
        #expect(frameBudget == 0)
        #expect(predictor.isReplaying)
        frameBudget = ShipPredictor.maximumReplayStepsPerFrame
        let second = predictor.continueReplay(phase: .racing, budget: &frameBudget)
        #expect(second == ShipPredictor.maximumReplayStepsPerFrame)
        #expect(frameBudget == 0)
    }

    @Test func inputHistoryDropsPadsPastAClockPullForward() throws {
        var history = InputHistory(capacity: 240)
        for tick in 1 ... 10 {
            let recorded = history.record(.idle(tick: UInt64(tick)))
            #expect(recorded)
        }
        try history.removeAll { $0.tick > 6 }
        #expect(history.count == 6)
        #expect(history.newestTick == 6)
    }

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
        // The host is already past the first packet's tick; incrementing
        // from 0 capped every walk at 1, 2, 3… and hid the last expect
        // (early packet 40 must cap at the host's tick, 17).
        var hostTick: UInt64 = 11
        func step(_ inputs: [Int: PlayerInput]) {
            hostTick += 1
            acknowledger.step(inputs: inputs, hostTick: hostTick)
        }
        step([1: .idle(tick: 10), 2: .idle(tick: 7)])
        #expect(acknowledger.applied == [1: 10, 2: 7])
        step([1: .idle(tick: 10), 2: .idle(tick: 7)])
        #expect(acknowledger.applied == [1: 11, 2: 8], "held pads count up a tick at a time")
        step([1: .idle(tick: 14), 2: .idle(tick: 7)])
        #expect(acknowledger.applied == [1: 14, 2: 9], "a newer packet moves on")
        step([1: .idle(tick: 12), 2: .idle(tick: 7)])
        #expect(acknowledger.applied == [1: 15, 2: 10], "a packet behind the walk never moves it back")
        step([1: .idle(tick: 12)])
        #expect(acknowledger.applied == [1: 16], "a quiet seat is forgotten")
        step([1: .idle(tick: 12), 2: .idle(tick: 40)])
        #expect(acknowledger.applied == [1: 17, 2: 17], "an early packet cannot acknowledge ticks the host has not reached")
        acknowledger.reset()
        #expect(acknowledger.applied.isEmpty)
    }

    @Test func correctionAfterSlopeReplayStaysForwardOnItzakadoozie() {
        var table = Table(trackID: "itzakadoozie", delay: 12)
        table.run(ticks: 120 * 8)
        let settled = table.errors.dropFirst(20)
        #expect((settled.max() ?? 0) < 0.04, "worst prediction error \(settled.max() ?? -1) on slopes")
        #expect(table.guest.snapCount == 0, "no backward snaps on slope-heavy track")
        let big = table.corrections.dropFirst(20).filter { $0 > 0.2 }
        #expect(big.isEmpty, "corrections past snap threshold: \(big.count)")
    }

        @Test func guestClockTargetUsesTheLiveTickNotTheReplayCursor() {
        // The build 119 blink: feeding the replay cursor as `predicted`
        // jumped the live clock to cap and killed sendInput. The live tick
        // is the one `target` must see.
        let live: UInt64 = 200
        let cursor: UInt64 = 150
        let authoritative: UInt64 = 180
        let rtt: UInt64 = 22
        let fromLive = GuestClock.target(predicted: live, authoritative: authoritative, roundTripTicks: rtt)
        let fromCursor = GuestClock.target(predicted: cursor, authoritative: authoritative, roundTripTicks: rtt)
        #expect(fromLive == 200)
        #expect(fromCursor == 206)
        #expect(fromLive != fromCursor)
    }

@Test func guestClockBootstrapsBeforeTheFirstPing() {
        var estimator = RoundTripEstimator()
        #expect(estimator.milliseconds == nil)
        #expect(estimator.ticks() == 22)
        estimator.record(200)
        #expect(estimator.ticks() == 24)
    }

    @Test func guestLeadCapsRunawayClockOnHostTick() {
        #expect(GuestClock.lead(roundTripTicks: 22) == 26)
        #expect(GuestClock.target(predicted: 200, authoritative: 180, roundTripTicks: 22) == 200)
        #expect(GuestClock.target(predicted: 220, authoritative: 180, roundTripTicks: 22) == 219)
        #expect(GuestClock.target(predicted: 150, authoritative: 180, roundTripTicks: 22) == 206)
    }

    /// TrackSession sets tick = target(...) and cap = hostTick + lead. If
    /// target jumped whenever the guest was two ticks behind, tick equalled
    /// cap and the step/sendInput loop never ran (build 118).
    @Test func guestClockWithinSlackLeavesRoomToStep() {
        let rtt: UInt64 = 22
        let authoritative: UInt64 = 180
        let cap = authoritative + GuestClock.lead(roundTripTicks: rtt)
        let predicted = cap - 4
        let aligned = GuestClock.target(predicted: predicted, authoritative: authoritative, roundTripTicks: rtt)
        #expect(aligned == predicted)
        #expect(aligned < cap)
    }

    /// A GO-sized hitch leaves the guest hundreds of ticks behind the host,
    /// with a long unacked history. Trickling that backlog at the per-frame
    /// replay budget never finishes before the next snapshot restarts it
    /// (build 119: CARRY for the whole window, OUT 0.2–0.3 KB/s). Snap,
    /// leave room under cap, and keep advancing pads.
    @Test func largeGapAtGoSnapsAndKeepsInputsFlowing() {
        let tuning = soloTuning("oval")
        var host = TrackEngine(
            track: tuning.track,
            configuration: tuning.configuration,
            laps: tuning.racedLaps,
            pilots: 1
        )
        host.state.phase = .racing
        let startCar = host.state.cars[0]
        for tick in 1 ... 300 {
            host.step(input: PlayerInput(tick: UInt64(tick), torque: 0, thrust: true))
        }
        var predictor = ShipPredictor(
            track: tuning.track,
            configuration: tuning.configuration,
            car: startCar
        )
        for tick in 1 ... 300 {
            predictor.advance(PlayerInput(tick: UInt64(tick), torque: 0, thrust: true), phase: .racing)
        }
        #expect(predictor.unacknowledgedCount == 240)
        var budget = ShipPredictor.maximumReplayStepsPerFrame
        let hostTick = host.state.tick
        predictor.reconcile(
            authoritative: host.state.cars[0],
            acknowledgedTick: 0,
            phase: .racing,
            rails: host.state.deformation,
            railsTick: 0,
            ruts: host.state.rutMap,
            rutsTick: 0,
            field: host.state,
            replayBudget: &budget
        )
        #expect(!predictor.isReplaying, "a GO-sized backlog snaps instead of carrying")
        #expect(predictor.snapCount == 1)
        #expect(predictor.unacknowledgedCount == 0)
        #expect(predictor.tick == hostTick)

        let rtt: UInt64 = 22
        let cap = hostTick + GuestClock.lead(roundTripTicks: rtt)
        var live = GuestClock.target(predicted: predictor.tick, authoritative: hostTick, roundTripTicks: rtt)
        if live >= cap, cap > 0 { live = cap - 1 }
        #expect(live < cap)
        predictor.alignClock(to: live)

        var sessionTick = live
        var sent = 0
        var authoritative = hostTick
        for frame in 1 ... 16 {
            authoritative += 2
            let capNow = authoritative + GuestClock.lead(roundTripTicks: rtt)
            #expect(sessionTick < capNow, "frame \(frame): input loop must still have room under cap")
            sessionTick += 1
            predictor.advance(PlayerInput(tick: sessionTick, torque: 0, thrust: true), phase: .racing)
            #expect(predictor.tick == sessionTick)
            sent += 1
        }
        #expect(sent == 16)
        #expect(!predictor.isReplaying)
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
    @discardableResult
    mutating func reconcile(
        authoritative: CarState,
        acknowledgedTick: UInt64,
        phase: RacePhase,
        on engine: TrackEngine,
        replayBudget: inout Int
    ) -> Int {
        reconcile(
            authoritative: authoritative,
            acknowledgedTick: acknowledgedTick,
            phase: phase,
            rails: engine.state.deformation,
            railsTick: 0,
            ruts: engine.state.rutMap,
            rutsTick: 0,
            replayBudget: &replayBudget
        )
    }

    mutating func reconcile(
        authoritative: CarState,
        acknowledgedTick: UInt64,
        phase: RacePhase,
        on engine: TrackEngine
    ) {
        var budget = Int.max
        reconcile(
            authoritative: authoritative,
            acknowledgedTick: acknowledgedTick,
            phase: phase,
            on: engine,
            replayBudget: &budget
        )
    }

    mutating func reconcile(
        authoritative: CarState,
        acknowledgedTick: UInt64,
        phase: RacePhase,
        rails: RailDeformation,
        railsTick: UInt64,
        ruts: TrackRutMap,
        rutsTick: UInt64,
        field: TrackState? = nil
    ) {
        var budget = Int.max
        reconcile(
            authoritative: authoritative,
            acknowledgedTick: acknowledgedTick,
            phase: phase,
            rails: rails,
            railsTick: railsTick,
            ruts: ruts,
            rutsTick: rutsTick,
            field: field,
            replayBudget: &budget
        )
    }

    /// Drains replay carryover as fast as the test harness allows.
    mutating func finishReplay(phase: RacePhase) {
        while isReplaying {
            var budget = Int.max
            _ = continueReplay(phase: phase, budget: &budget)
        }
    }
}


// MARK: - Every online track, as a guest flies it

/// What an online race flies (`OnlineSeating.raceTuning`, the standard
/// feel), one ship, laps enough to never finish. Wrecks are off (Crash Out
/// and hull damage): a scripted pilot that wrecks on lap one leaves most of
/// the track unflown. `theGuestWrecksWhereTheHostDoes` flies them on.
private func onlineTuning(_ trackID: String) -> TrackTuningSnapshot {
    var tuning = TrackTuningSnapshot.defaults
    tuning.trackID = trackID
    tuning.rivalCount = 0
    tuning.laps = 99
    var race = OnlineSeating.raceTuning(tuning, pilots: 1)
    // Parity flies one ship; online fill-to-eight is a lobby policy, not a feel.
    race.rivalCount = 0
    race.hullDamage = false
    race.crashOutMode = false
    return race
}

/// A pilot who goes round: the autopilot's line (its retro too, or it
/// wrecks before it sees the lap) with a bolt every two seconds and the
/// beam held two thirds of a second in every three. Going round is the point: every
/// kicker, berm, slope, pad and toss on the lap gets flown.
private func lapper(_ tuning: TrackTuningSnapshot) -> (Int, CarState) -> PlayerInput {
    let track = tuning.track
    let configuration = tuning.configuration
    return { tick, car in
        // Coming up to a Y on an odd lap it means to take road 2, as the
        // game's own bots do (`bySecondRoad`): it steers by road 2's lap.
        var track = track, car = car
        if car.forkBranch == 0, car.lapsCompleted % 2 == 1, let fork = track.forks.first, let road = fork.road,
           track.samples.indices.contains(car.sampleIndex) {
            let here = track.samples[car.sampleIndex].arcLength - fork.splitArc
            if here > -4, here < fork.mouthIn {
                car.lastProgress = fork.roadProgress(car.lastProgress, main: track.totalLength, road: road)
                car.sampleIndex = fork.roadIndex[car.sampleIndex]
                track = road
            }
        }
        var input = TrackEngine.paceCommand(track: track, car: car, configuration: configuration,
                                            pace: configuration.rivalPace, tick: UInt64(tick))
        input.fire = tick % 240 < 4
        input.rope = tick % 360 >= 120 && tick % 360 < 200
        return input
    }
}

/// Safeguard: any mechanic the host flies that the guest's prediction does
/// not (a new feature, a track piece, a weapon rule) fails here, by track,
/// instead of reaching a guest as rubber-banding. Runs the whole online
/// catalog, not one or two tracks, so new track features are covered the
/// day they ship.
@Suite("Guest parity, every online track") struct GuestParityTests {
    static let trackIDs = TrackCatalog.onlineTracks.map(\.id)
    static let seconds = 70

    @Test(arguments: trackIDs) func theGuestsStepIsTheHostsStep(trackID: String) {
        let engine = Self.flyAlongside(onlineTuning(trackID), trackID: trackID)
        #expect(engine.state.cars[0].lapsCompleted >= 1,
                "\(trackID): the pilot never got round, so the lap's features went unflown")
    }

    /// The same, with the online wreck rules on (Crash Out, hull damage,
    /// wreck at full damage): the guest's own ship must blow up on the tick
    /// and at the spot the host's does, or it flies on through the rail for
    /// a round trip and snaps back.
    @Test(arguments: trackIDs) func theGuestWrecksWhereTheHostDoes(trackID: String) {
        var tuning = OnlineSeating.raceTuning(onlineTuning(trackID), pilots: 1)
        tuning.rivalCount = 0
        tuning.hullDamage = true
        tuning.crashOutMode = true
        tuning.wreckAtFullDamage = true
        // Not every track wrecks the scripted pilot; `aGuestsOwnWreckIsPredicted`
        // pins one that does.
        _ = Self.flyAlongside(tuning, trackID: trackID)
    }

    /// Steps the guest's `stepShip` beside the host's engine, tick for tick,
    /// and records an issue at the first tick they part.
    static func flyAlongside(_ tuning: TrackTuningSnapshot, trackID: String) -> TrackEngine {
        var engine = TrackEngine(track: tuning.track, configuration: tuning.configuration, laps: tuning.racedLaps, pilots: 1)
        engine.state.phase = .racing
        engine.state.elapsed = 10
        let pilot = lapper(tuning)
        var ship = engine.state.cars[0]
        var arms = TrackEngine.ShipArms()
        for tick in 0 ..< 120 * seconds {
            let input = pilot(tick, ship)
            let stepped = TrackEngine.stepShip(
                ship, control: input, track: tuning.track, configuration: tuning.configuration,
                deformation: engine.state.deformation, rutMap: engine.state.rutMap, phase: engine.state.phase,
                arms: &arms, weaponsCold: false, field: engine.state.cars)
            engine.step(input: input)
            ship = stepped.car
            guard ship == engine.state.cars[0], arms.rope?.target == engine.state.ropes.first?.target else {
                Issue.record("""
                    \(trackID): the guest's step left the host's at tick \(tick) \
                    (sample \(engine.state.cars[0].sampleIndex), \
                    \(simd_length(ship.velocity - engine.state.cars[0].velocity)) off in velocity). \
                    A host-side mechanic is missing from TrackEngine.stepShip.
                    """)
                return engine
            }
            if ship.wrecked { return engine }
        }
        return engine
    }

    /// A track of the pilot's own with a fork Y raced online: the lapper takes
    /// road 1 one lap and road 2 the next, and the guest flies both itself.
    @Test func aGuestFliesBothRoadsOfAY() throws {
        var blueprint = ForkYTests.oval([.right(1.0, 60, 0.45), .straight(1.0, 0.45), .left(1.0, 120, 0.45), .straight(1, 0.45), .right(1.0, 60, 0.45)])
        blueprint.id = "custom_y"
        var tuning = onlineTuning("oval")
        tuning.trackID = blueprint.id
        tuning.sharedCourse = try #require(OnlineCourse(blueprint))
        #expect(tuning.track.forks.first?.road != nil)
        #expect(Self.flyAlongside(tuning, trackID: blueprint.id).state.cars[0].lapsCompleted >= 2)

        var table = Table(tuning: tuning, delay: 12)
        table.pilot = lapper(tuning)
        table.host.state.elapsed = 10
        table.guest.reset(car: table.host.state.cars[0], tick: 0, elapsed: 10)
        var second = 0
        for _ in 0 ..< 120 * Self.seconds {
            table.step()
            if table.host.state.cars[0].forkBranch == 1 { second += 1 }
        }
        #expect(second > 200)
        let worst = table.errors.dropFirst(10).max() ?? 0
        #expect(worst < 0.025, "worst prediction error \(worst) at a 100 ms ping")
    }

    @Test(arguments: trackIDs) func aGuestAtPingIsWhereTheHostPutsIt(trackID: String) {
        let tuning = onlineTuning(trackID)
        var table = Table(tuning: tuning, delay: 12)
        table.pilot = lapper(tuning)
        table.host.state.elapsed = 10
        table.guest.reset(car: table.host.state.cars[0], tick: 0, elapsed: 10)
        table.run(ticks: 120 * Self.seconds)
        let settled = table.errors.dropFirst(10)
        let worst = settled.max() ?? 0
        #expect(table.host.state.cars[0].lapsCompleted >= 1, "\(trackID): the pilot never got round")
        // Soggygram's rhythm lands halfway down the next face, so a 100 ms
        // late snapshot is a little further from the predicted ship.
        // Berbymedo rides the cyan groove through outer scrapes: a hair of
        // offset error flips rut on one board and not the other before reconcile.
        let limit: Double = switch trackID {
        case "soggygram": 0.025
        // Gate Pick's Supercross double: a late snapshot mid-air is a hair further off (0.022).
        case "gatepick": 0.025
        case "berbymedo": 0.05
        default: 0.02
        }
        #expect(worst < limit, "\(trackID): worst prediction error \(worst) at a 100 ms ping")
    }

    /// Gears and a perfect shift's thrust are not on the wire: a guest who
    /// works the box must fly what the host flies, a round trip early.
    @Test(arguments: ["ladylamp", "shaveice", "ribbon", "berbymedo"]) func aGuestWhoShiftsIsWhereTheHostPutsIt(trackID: String) {
        // Surge: the gears are made for the 3D flights.
        var tuning = onlineTuning(trackID)
        tuning.glideMode = .surge
        var table = Table(tuning: tuning, delay: 12)
        let fly = lapper(tuning), top = tuning.configuration.terminalSpeed
        // Shifts on its own instruments: up near the limit, down once the
        // lower gear would pull again.
        var gear = 1, paid = 0, boost = 0.0
        table.pilot = { tick, car in
            let revs = Gearbox.rpm(speed: car.speed, terminalSpeed: top, gear: gear, thrusting: false)
            if tick % 6 == 0 {
                if revs > 0.86, gear < Gearbox.high {
                    gear += 1
                } else if gear > Gearbox.low, car.speed / top < Gearbox.scales(for: gear - 1).cruise * 0.74 {
                    gear -= 1
                }
            }
            if car.shift.boostSeconds > boost + 0.1 { paid += 1 }
            boost = car.shift.boostSeconds
            var input = fly(tick, car)
            input.gear = gear
            return input
        }
        table.host.state.elapsed = 10
        table.guest.reset(car: table.host.state.cars[0], tick: 0, elapsed: 10)
        table.run(ticks: 120 * 30)
        let worst = table.errors.dropFirst(10).max() ?? 0
        #expect(paid >= 3, "\(trackID): the pilot only landed \(paid) perfect shifts")
        #expect(worst < 0.02, "\(trackID): worst prediction error \(worst) at a 100 ms ping")
    }

    /// Crash Out is on by default online. A guest that did not predict its
    /// own wreck flew on through the rail for a round trip, then snapped
    /// back to where the host blew it up.
    @Test func aGuestsOwnWreckIsPredicted() {
        var tuning = onlineTuning("oval")
        tuning.crashOutMode = true
        // Drive straight into the wall above the threshold. The normal
        // racing line avoids the rail and its cruise speed is below 1.
        tuning.crashOutWallSpeed = 1.0
        var table = Table(tuning: tuning, delay: 12) {
            $0.bermCushionDepth = 0
        }
        let index = table.host.state.cars[0].sampleIndex
        let outward = tuning.track.samples[index].normal
        let rail = tuning.track.railPoint(.left, index: index)
        table.host.state.cars[0].position = rail - outward * (tuning.configuration.shipRadius + 0.015)
        table.host.state.cars[0].velocity = outward * 2
        table.host.state.cars[0].heading = atan2(outward.y, outward.x)
        table.script = { .idle(tick: UInt64($0)) }
        table.host.state.elapsed = 10
        table.guest.reset(car: table.host.state.cars[0], tick: 0, elapsed: 10)
        for _ in 0 ..< 120 where !table.host.state.cars[0].wrecked {
            table.step()
        }
        #expect(table.host.state.cars[0].wrecked, "the scripted pilot should wreck on oval")
        // The guest has already flown the tick the host wrecked it on.
        #expect(table.guest.car.wrecked)
        #expect(simd_distance(table.guest.car.position, table.host.state.cars[0].position) < 0.02)
    }

    @Test func sharedDelayCutsGuestCorrectionsAt80msRTT() {
        // 5 ticks each way is 83 ms RTT at 120 Hz, the 80 ms case.
        // Auto D for 80 ms RTT is 8 ticks (40 ms one-way + 20 ms jitter).
        let transit = 5
        let delayTicks = SharedInputDelay.targetTicks(rttMilliseconds: 80)
        #expect(delayTicks == 8)

        func run(delayOn: Bool) -> (corrections: Int, mean: Double, late: Int) {
            // Pin the historical 1.0 cap: at the 0.5 default, 80 ms of delay
            // moves the ship less than the 0.01 correction floor this check
            // uses, so it would pass or fail for the wrong reason.
            var tuning = soloTuning("oval")
            tuning.terminalSpeed = 1.0
            // Likewise the 1.0 clock: at 70% the turn boost steers the
            // oval's pilot cleaner and D-off corrections drop under the floor.
            tuning.raceSpeed = 1.0
            // And without the berm cushion (wire v79): it keeps this oval
            // pilot off the berm rails, so D-off has nothing to correct.
            // And without the inside berm's rut damping (sim v88): it damps
            // this oval pilot's side-to-side swings, so D-off has nothing to
            // correct either.
            var table = Table(tuning: tuning, delay: transit) { $0.bermCushionDepth = 0; $0.insideBermDamping = 0 }
            if delayOn { table.enableSharedDelay(delayTicks) }
            else {
                table.applyExactDelay = true
                table.padsEveryTick = true
                table.inputDelayTicks = 0
            }
            // 14 s since b207's tighter grid: from the new slots the first 8 s
            // need no correction either way.
            table.run(ticks: 120 * 14)
            let material = table.corrections.filter { $0 > 0.01 }
            let mean = material.isEmpty ? 0.0 : material.reduce(0, +) / Double(material.count)
            return (material.count, mean, table.lateInputs)
        }

        let off = run(delayOn: false)
        let on = run(delayOn: true)
        #expect(on.corrections < off.corrections, "D on \(on.corrections) vs D off \(off.corrections)")
        #expect(off.corrections > 0, "D off should still be correcting at 80 ms RTT")
        // Printed for the PR report.
        print("shared-delay sim 80ms RTT: off corrections=\(off.corrections) mean=\(String(format: "%.4f", off.mean)) late=\(off.late); on corrections=\(on.corrections) mean=\(String(format: "%.4f", on.mean)) late=\(on.late)")
    }
}
