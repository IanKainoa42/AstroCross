import Foundation
import simd

// Client-side prediction for a guest's own ship, and reconciliation against
// the host's word. GameKit-free, like everything in the core, so all of it
// runs under `swift test`.
//
// The problem: a guest's pads take half a round trip to reach the host, and
// the host's snapshot of the result takes the other half to come back. Drawn
// straight from snapshots, the guest's own ship answers the stick a round
// trip late -- 70 to 180 ms in the field, which reads as "laggy".
//
// The shape of the fix is the usual one:
//
//   1. The guest applies its own pads at once, flying its ship through the
//      very same per-ship step the host uses (`TrackEngine.stepShip`), and
//      keeps every input it applied, by tick (`InputHistory`).
//   2. The host, in every snapshot, says which of the guest's input ticks it
//      had flown by then (`RaceSnapshot.inputTicks`, kept by
//      `InputAcknowledger`).
//   3. When a snapshot lands the guest rewinds its ship to the host's
//      authoritative copy, then flies every input the host had not yet seen
//      through the step again (`ShipPredictor.reconcile`). The result is where
//      the host will put the ship once those inputs arrive -- which, barring a
//      knock from another ship or a lost packet, is where the guest already
//      had it.
//   4. Whatever difference is left is not shown as a jump: it is kept as an
//      offset that eases out over a few frames, and snaps only when it is
//      too big to be anything but a real correction.
//
// The track is part of the ship's state here: a ship that hits a rail rides
// the dent it just made, and one that grinds a line rides the groove it is
// wearing. Those are the host's to write, but they reach a guest a rail
// packet (a quarter second) or a rut packet (a second) late, so the
// predictor presses its own ship's dents and wear into its copy of the
// track as it flies, and drops each one once the host's copy shows it.

// MARK: - The host's side

/// Which tick of each pilot's pads the host has flown, as of the last
/// engine step, for the snapshot to carry.
///
/// A guest sends its pads every other tick and the host flies the latest it
/// has until the next arrives, so the acknowledged tick is not just the last
/// packet's: it walks up one per tick held, the way the guest's own count
/// did while it flew those same pads. A newer packet moves it on; a packet
/// that lags the walk (the link hiccupped, the host held longer than the
/// guest's cadence) never moves it back.
public struct InputAcknowledger: Equatable, Sendable {
    /// By car on the host's grid.
    public private(set) var applied: [Int: UInt64] = [:]

    public init() {}

    /// Once per engine tick, with the remote pads that tick flew. A seat
    /// missing from `inputs` (its link went quiet, its car is a bot's) starts
    /// again from its next packet. Acknowledgements never run past `hostTick`:
    /// a pad packet that arrives early must not tell a guest the host has flown
    /// ticks it has not reached yet, which was snapping the guest backwards on
    /// a bursty link.
    public mutating func step(inputs: [Int: PlayerInput], hostTick: UInt64, delay: Int = 0) {
        var next: [Int: UInt64] = [:]
        for (seat, input) in inputs {
            if delay > 0 {
                // The pad is the sample flown at hostTick (sample + D).
                // Walking toward hostTick would ack samples the host has
                // not flown and wipe the guest's replay history.
                next[seat] = min(input.tick, hostTick)
            } else {
                let walked = (applied[seat] ?? 0) + 1
                let uncapped = max(walked, input.tick)
                next[seat] = min(uncapped, hostTick)
            }
        }
        applied = next
    }

    public mutating func reset() {
        applied = [:]
    }
}

// MARK: - The guest's side

/// The pads a guest has flown its own ship by, tick by tick, until the host
/// says it has flown them too.
public struct InputHistory: Equatable, Sendable {
    /// Ticks kept past the newest. Two seconds at 120 Hz is far more than
    /// any playable round trip; past it the oldest go, and a reconciliation
    /// that reaches back further than this replays what is left and lets the
    /// next snapshot correct the rest.
    public let capacity: Int
    private var entries: [PlayerInput] = []

    public init(capacity: Int = 240) {
        self.capacity = max(1, capacity)
    }

    public var count: Int { entries.count }
    public var isEmpty: Bool { entries.isEmpty }
    public var oldestTick: UInt64? { entries.first?.tick }
    public var newestTick: UInt64? { entries.last?.tick }

    /// Appends. Ticks only ever go up: a repeat or an older tick is dropped.
    @discardableResult
    public mutating func record(_ input: PlayerInput) -> Bool {
        if let newest = entries.last, input.tick <= newest.tick { return false }
        entries.append(input)
        if entries.count > capacity { entries.removeFirst(entries.count - capacity) }
        return true
    }

    /// Forgets every input the host has flown.
    public mutating func acknowledge(through tick: UInt64) {
        let flown = entries.prefix { $0.tick <= tick }.count
        if flown > 0 { entries.removeFirst(flown) }
    }

    /// Everything flown after `tick`, oldest first.
    public func unacknowledged(after tick: UInt64) -> ArraySlice<PlayerInput> {
        entries.drop { $0.tick <= tick }
    }

    /// The pad sampled at `tick`, or the last one at or before it (held).
    public func sample(at tick: UInt64) -> PlayerInput? {
        if let exact = entries.last(where: { $0.tick == tick }) { return exact }
        return entries.last(where: { $0.tick <= tick })
    }

    public mutating func removeAll() {
        entries.removeAll()
    }

    public mutating func removeAll(where shouldRemove: (PlayerInput) throws -> Bool) rethrows {
        try entries.removeAll(where: shouldRemove)
    }
}

/// A guest's own ship, flown at once by its own pads and corrected by the
/// host's snapshots as they land.
public struct ShipPredictor: Sendable {
    /// How many unacknowledged inputs may be replayed per display frame. A
    /// bursty backlog finishes over subsequent frames instead of stalling one.
    /// Sized to cover a typical lead (`GuestClock.lead` is ~26, max 90) in one
    /// or two frames so a 30 Hz snapshot cannot keep restarting a trickle.
    public static let maximumReplayStepsPerFrame = 64
    /// A backlog or clock gap past this is snapped to the host instead of
    /// trickled: at GO a hitch can leave hundreds of unacked pads, and
    /// carrying them froze the ship and blocked sendInput (build 119).
    public static let snapReplayThreshold: UInt64 = 240
    public let track: TrackGeometry
    public let configuration: TrackConfiguration
    /// How fast what is left of a correction eases out, per second.
    public var decayRate: Double
    /// A correction past this is not eased but snapped: the ship was knocked
    /// somewhere else entirely, and easing it there would look like a slide.
    public var snapDistance: Double
    /// Shared input delay, in physics ticks. 0 is pre-delay behaviour:
    /// a sample is flown the tick it is stamped. When D > 0, history still
    /// records the sample tick (what the host will acknowledge) but the
    /// ship is flown with the sample from `tick - D`, matching the host.
    public var inputDelayTicks = 0

    /// The ship as the guest's own flying has it, at `tick`, before any
    /// easing. Read `displayed` to draw it.
    public private(set) var car: CarState
    /// The tick of the last pads flown into `car`.
    public private(set) var tick: UInt64
    /// The last tick of the guest's pads the host has said it flew.
    public private(set) var acknowledgedTick: UInt64 = 0
    /// How far the last reconciliation moved the ship, in track units: the
    /// prediction error, for the HUD or the log.
    public private(set) var lastCorrection = 0.0
    /// How many reconciliations snapped rather than eased.
    public private(set) var snapCount = 0

    /// The rails and ruts the ship is flown against: the host's, as last
    /// heard, plus every dent and groove this ship's own ticks have made
    /// since the tick those copies reflect. The host presses the very same
    /// ones in as it flies those ticks, so the prediction rides the rail it
    /// just bent instead of the one it will have bent a rail packet from
    /// now. Drawn as the guest's rails, a dent lands with its sparks.
    public private(set) var deformation: RailDeformation
    public private(set) var rutMap: TrackRutMap
    /// The last of this ship's ticks the host's copies already contain: its
    /// acknowledged tick when the host sent them.
    private var railsTick: UInt64 = 0
    private var rutsTick: UInt64 = 0
    /// What this ship's ticks did to the track, by tick, kept until the
    /// host's copy shows it. Bends come only from strikes; wear comes every
    /// tick on the tarmac, so it is bounded like the input history.
    private var ownBends: [(tick: UInt64, bend: TrackEngine.RailBend)] = []
    private var ownWear: [(tick: UInt64, wear: TrackEngine.RutWear)] = []

    private var history: InputHistory
    /// The ship's own trigger and rope, as flown here, and the race clock
    /// that says when weapons warm up. Kept per tick so a reconciliation
    /// can rewind them to the tick the host acknowledged: neither the
    /// trigger nor a rope's time left is on the wire.
    private var arms = TrackEngine.ShipArms()
    private var elapsed = 0.0
    private var armsLog: [(tick: UInt64, arms: TrackEngine.ShipArms, elapsed: Double, car: CarState)] = []
    /// Every ship as the host last told it, by car on this board, for a
    /// cast to catch and a rope to haul towards.
    private var field: [CarState] = []
    /// The field as this guest flies it on from the snapshot: each rival
    /// carried along its velocity, and pushed when this ship leans on it,
    /// so a contact is predicted, and paid once, as the host will. Reset to
    /// the snapshot's field at every reconciliation and flown again with
    /// the replay. `rivalsTick` is the tick it stands at.
    private var rivals: [CarState] = []
    private var rivalsTick: UInt64 = 0
    /// The race length as the host last told it: weapons stay cold until
    /// someone starts lap two of a longer race (`TrackEngine.firstLapCold`).
    private var lapsToWin = 1
    /// What is left of the last correction: added to `car` when drawn, and
    /// decaying towards zero.
    private var positionOffset = SIMD2<Double>.zero
    private var headingOffset = 0.0
    /// The tick through which the current reconciliation has replayed
    /// unacknowledged pads (at or below `acknowledgedTick` when idle).
    private var replayCursor: UInt64 = 0
    /// While more replay steps remain for the last snapshot, the ship on
    /// screen is held at this pose until replay catches up.
    private struct ReplayCarryover: Equatable {
        var phase: RacePhase
        var anchorPosition: SIMD2<Double>
        var anchorHeading: Double
    }
    private var replayCarryover: ReplayCarryover?

    /// True while unacknowledged inputs from the latest reconciliation are
    /// still being replayed across frames.
    public var isReplaying: Bool { replayCarryover != nil }

    public init(
        track: TrackGeometry,
        configuration: TrackConfiguration,
        car: CarState,
        tick: UInt64 = 0,
        deformation: RailDeformation? = nil,
        rutMap: TrackRutMap? = nil,
        historyCapacity: Int = 240,
        decayRate: Double = 12,
        snapDistance: Double = 0.3
    ) {
        self.track = track
        self.configuration = configuration
        self.car = car
        self.tick = tick
        self.decayRate = decayRate
        self.snapDistance = snapDistance
        self.deformation = deformation ?? RailDeformation(sampleCount: track.samples.count)
        self.rutMap = rutMap ?? TrackRutMap(sampleCount: track.samples.count)
        history = InputHistory(capacity: historyCapacity)
    }

    /// How many of the guest's inputs the host has yet to fly.
    public var unacknowledgedCount: Int { history.count }

    /// The rope this ship has out, as flown here: drawn before the host's
    /// snapshot says so.
    public var rope: Rope? { arms.rope }

    /// The pilot's pads for one tick, applied at once: the ship moves now,
    /// not a round trip from now. `input.tick` becomes the predictor's tick;
    /// a tick that is not newer than the last is ignored. Returns the tick's
    /// rail strikes, shots, casts and released ropes (in the guest's own
    /// numbering, car zero) so they fire the moment they happen here, not
    /// when the host says so.
    @discardableResult
    public mutating func advance(_ input: PlayerInput, phase: RacePhase) -> [TrackEvent] {
        // Stale pads are ignored, not recorded: after the host pulls the
        // clock forward, an older tick must not sit in history and inflate
        // unacknowledgedCount.
        guard input.tick > tick, input.tick > acknowledgedTick else { return [] }
        guard history.record(input) else { return [] }
        if replayCarryover != nil { return [] }
        tick = input.tick
        return fly(delayedControl(forApplyTick: input.tick, fallback: input), phase: phase)
    }

    /// The host's word on the ship, as it stood once the host had flown the
    /// guest's pads through `acknowledgedTick`: take it, then fly every input
    /// since through the same rules again, so the ship lands where the host
    /// will put it once those pads arrive. The difference from what was on
    /// screen is kept as an easing offset, or snapped past `snapDistance`.
    ///
    /// `rails` and `ruts` are the host's copies as last heard, and
    /// `railsTick` / `rutsTick` the guest's acknowledged tick when each was
    /// sent (`RailSnapshot.inputTick(forCar:)`, `RutSnapshot`'s likewise):
    /// this ship's own dents and wear from later ticks are pressed back in
    /// before the replay, as the host will have done by the time it flies
    /// those ticks.
    ///
    /// The wire's Float32 rounding means the replay is never bit-exact
    /// against the host; the offset absorbs the sliver.
    ///
    /// `- Returns:` how many replay steps ran against `replayBudget`. A newer
    /// snapshot cancels any in-flight carryover and starts again.
    @discardableResult
    public mutating func reconcile(
        authoritative: CarState,
        acknowledgedTick: UInt64,
        phase: RacePhase,
        rails: RailDeformation,
        railsTick: UInt64,
        ruts: TrackRutMap,
        rutsTick: UInt64,
        field: TrackState? = nil,
        replayBudget: inout Int
    ) -> Int {
        replayCarryover = nil
        let shownBefore = displayed
        self.acknowledgedTick = acknowledgedTick
        history.acknowledge(through: acknowledgedTick)
        // History is stamped with sample ticks; arms, dents and wear are
        // stamped with the apply tick the host actually flew (sample + D).
        let appliedAck: UInt64
        if inputDelayTicks > 0 {
            appliedAck = field?.tick ?? SharedInputDelay.applyTick(
                forSampleTick: acknowledgedTick,
                delay: inputDelayTicks
            )
        } else {
            appliedAck = acknowledgedTick
        }

        // The trigger and rope as they stood once this ship had flown the
        // acknowledged tick here; the host's snapshot has the last word on
        // whether a rope is out at all.
        // The unstick count and the gearbox are not on the wire: carry this
        // board's own, as they stood at the acknowledged tick, or the guest
        // never sees the host's hop coming, nor its own shift paid.
        var own: CarState?
        if let flown = armsLog.last(where: { $0.tick == appliedAck }) {
            arms = flown.arms
            elapsed = flown.elapsed
            own = flown.car
        }
        armsLog.removeAll { $0.tick < appliedAck }
        if let field {
            self.field = field.cars
            // The rivals stand where the snapshot has them, at the tick the
            // replay starts from (the host's apply tick under a shared delay).
            rivals = field.cars
            rivalsTick = inputDelayTicks > 0 ? appliedAck : acknowledgedTick
            lapsToWin = field.lapsToWin
            // From the wire: a non-finite clock would trap the tick maths.
            elapsed = field.elapsed.isFinite ? min(max(field.elapsed, 0), 86_400) : elapsed
            if let held = field.ropes.first(where: { $0.owner == 0 }) {
                if arms.rope?.target.isCar != held.target.isCar {
                    arms.rope = Rope(owner: 0, target: held.target, ticksLeft: TrackEngine.ropeTicks(configuration, target: held.target))
                }
            } else {
                arms.rope = nil
            }
            // Held is the host's say: a counter pressed since is flown again
            // below, and breaks it again there.
            arms.held = field.ropes.contains { $0.target == .car(0) }
        }

        // The track as the host has it, plus what this ship did to it that
        // the host's copies do not show yet. What the host has flown is
        // final; what it has not is about to be flown again below.
        deformation = rails
        rutMap = ruts
        self.railsTick = railsTick
        self.rutsTick = rutsTick
        let railsApply = inputDelayTicks > 0
            ? SharedInputDelay.applyTick(forSampleTick: railsTick, delay: inputDelayTicks)
            : railsTick
        let rutsApply = inputDelayTicks > 0
            ? SharedInputDelay.applyTick(forSampleTick: rutsTick, delay: inputDelayTicks)
            : rutsTick
        ownBends.removeAll { $0.tick <= railsApply || $0.tick > appliedAck }
        ownWear.removeAll { $0.tick <= rutsApply || $0.tick > appliedAck }
        for own in ownBends { press(own.bend) }
        for own in ownWear { carve(own.wear) }

        var base = authoritative
        // The two things the wire leaves out, rebuilt from the position the
        // host gave: where along the lap it was, and how far off the rail.
        let placement = track.placement(of: base.position, near: base.sampleIndex, forkBranch: base.forkBranch)
        base.lastProgress = placement.progress
        base.railOffset = placement.offset
        if let own {
            base.stuckSeconds = own.stuckSeconds
            base.stuckFrom = own.stuckFrom
            if !base.wrecked {
                base.gear = own.gear
                base.shift = own.shift
            }
        }
        car = base

        // The live prediction clock (`tick`, and any pads still in history)
        // must not be confused with the replay cursor. Mid-replay `tick` used
        // to sit at the last flown pad, so a later snapshot whose ack had
        // merely walked a few steps looked like "the host is ahead" and
        // wiped history (`newerSnapshotCancelsReplayCarryover`).
        let newest = history.newestTick ?? tick
        var replayed = 0
        if acknowledgedTick > newest {
            // The host has flown further than we have ticked (a long stall on
            // this end): nothing to replay, and our clock catches up.
            tick = acknowledgedTick
            history.removeAll()
            armsLog.removeAll()
            replayCursor = acknowledgedTick
        } else if shouldHardSnap(hostTick: field?.tick, newest: newest) {
            // Race-start hitches and stalled clocks leave a backlog that
            // cannot finish before the next snapshot restarts it. Snap to
            // the host and realign the live clock so pads can go out again.
            history.removeAll()
            armsLog.removeAll()
            replayCursor = acknowledgedTick
            tick = field?.tick ?? max(acknowledgedTick, tick)
            replayCarryover = nil
            let jump = shownBefore.position - car.position
            lastCorrection = simd_length(jump)
            if lastCorrection <= snapDistance * Self.recoveryReach {
                positionOffset = jump
                headingOffset = remainder(shownBefore.heading - car.heading, 2 * .pi)
            } else {
                positionOffset = .zero
                headingOffset = 0
            }
            snapCount += 1
            return 0
        } else {
            armsLog.removeAll { $0.tick > appliedAck }
            // With a shared delay the authoritative car is at the host's
            // apply tick (sample ack plus D). D = 0 keeps the old cursor
            // so existing prediction tests stay bit-identical.
            if inputDelayTicks > 0 {
                replayCursor = appliedAck
            } else {
                replayCursor = acknowledgedTick
            }
            replayed = replayPending(phase: phase, budget: &replayBudget)
        }

        if hasPendingReplay {
            replayCarryover = ReplayCarryover(
                phase: phase,
                anchorPosition: shownBefore.position,
                anchorHeading: shownBefore.heading
            )
            blendToCarryoverAnchor()
        } else {
            applyCorrection(anchorPosition: shownBefore.position, anchorHeading: shownBefore.heading)
        }
        return replayed
    }

    /// Replays any carryover steps left from the last reconciliation.
    @discardableResult
    public mutating func continueReplay(phase: RacePhase, budget: inout Int) -> Int {
        guard replayCarryover != nil, budget > 0 else { return 0 }
        let replayed = replayPending(phase: phase, budget: &budget)
        if hasPendingReplay {
            blendToCarryoverAnchor()
        } else if let carryover = replayCarryover {
            replayCarryover = nil
            applyCorrection(anchorPosition: carryover.anchorPosition, anchorHeading: carryover.anchorHeading)
        }
        return replayed
    }

    /// A ship this close to the host's copy after a hard snap (stalled clock,
    /// race-start hitch) is eased onto it like any correction instead of
    /// popping; farther than `snapDistance` times this is a real jump.
    static let recoveryReach = 3.0

    /// A rival's lean or knock the guest could not see coming (it steered
    /// differently from its dead-reckoned path) puts the ship up to about
    /// half a ship off. Those are eased like any correction; snapping them
    /// is the guest's "playback skips". Past this, a ship-length off, is a
    /// real jump and still snaps.
    static let knockReach = 2.0

    /// Correction feel for a link: the easing time stretches and the snap
    /// distance widens with the round trip, from the base at 100 ms and under
    /// to twice as gentle at 200 ms and over. A far-away host is wrong by
    /// more, more often, and every one of those errors drawn at full
    /// strength reads as shake.
    public static func correctionTuning(roundTripMilliseconds: Double) -> (decayRate: Double, snapDistance: Double) {
        let rtt = roundTripMilliseconds.isFinite ? max(0, roundTripMilliseconds) : 0
        let stretch = min(2, max(1, rtt / 100))
        return (12 / stretch, 0.3 * stretch)
    }

    public mutating func tuneCorrection(roundTripMilliseconds: Double) {
        let tuning = Self.correctionTuning(roundTripMilliseconds: roundTripMilliseconds)
        decayRate = tuning.decayRate
        snapDistance = tuning.snapDistance
    }

    /// Eases what is left of the last correction, once a frame.
    public mutating func decay(dt: Double) {
        guard replayCarryover == nil else { return }
        let factor = exp(-decayRate * max(0, dt))
        positionOffset *= factor
        headingOffset *= factor
    }

    /// Nudges the guest clock after a snapshot without throwing away the ship.
    public mutating func alignClock(to newTick: UInt64) {
        guard newTick != tick else { return }
        if newTick < tick {
            history.removeAll { $0.tick > newTick }
            armsLog.removeAll { $0.tick > newTick }
        }
        tick = newTick
    }

    /// The ship to draw: the prediction, plus what is left of the last
    /// correction.
    public var displayed: CarState {
        var shown = car
        shown.position += positionOffset
        shown.heading += headingOffset
        return shown
    }

    /// Forgets the correction, every unflown input and every unconfirmed
    /// dent, and takes `car` as the ship: for a fresh grid.
    public mutating func reset(car: CarState, tick: UInt64, elapsed: Double = 0) {
        self.car = car
        self.tick = tick
        self.elapsed = elapsed
        acknowledgedTick = 0
        lastCorrection = 0
        history.removeAll()
        arms = TrackEngine.ShipArms()
        armsLog.removeAll()
        field = []
        rivals = []
        rivalsTick = 0
        ownBends.removeAll()
        ownWear.removeAll()
        positionOffset = .zero
        headingOffset = 0
        replayCursor = 0
        replayCarryover = nil
    }

    private var hasPendingReplay: Bool {
        if inputDelayTicks > 0 { return replayCursor < tick }
        return history.unacknowledged(after: replayCursor).first != nil
    }

    private func shouldHardSnap(hostTick: UInt64?, newest: UInt64) -> Bool {
        let threshold = Self.snapReplayThreshold
        if history.count >= Int(threshold) { return true }
        if let hostTick, newest + threshold < hostTick { return true }
        if let hostTick, tick + threshold < hostTick { return true }
        return false
    }

    private mutating func replayPending(phase: RacePhase, budget: inout Int) -> Int {
        var replayed = 0
        if inputDelayTicks > 0 {
            while replayCursor < tick, replayed < budget {
                let apply = replayCursor &+ 1
                let fallback = history.sample(at: apply) ?? PlayerInput.idle(tick: apply)
                _ = fly(delayedControl(forApplyTick: apply, fallback: fallback), phase: phase)
                replayCursor = apply
                replayed += 1
            }
        } else {
            for input in history.unacknowledged(after: replayCursor) {
                guard replayed < budget else { break }
                _ = fly(input, phase: phase)
                replayCursor = input.tick
                replayed += 1
            }
        }
        budget -= replayed
        return replayed
    }

    /// Control the host will fly at `applyTick`: the sample from D ticks
    /// ago, stamped with the apply tick so arms and wear line up with the
    /// engine clock.
    private func delayedControl(forApplyTick apply: UInt64, fallback: PlayerInput) -> PlayerInput {
        let sampleAt = SharedInputDelay.sampleTick(forApplyTick: apply, delay: inputDelayTicks)
        if let found = history.sample(at: sampleAt) {
            var control = found
            control.tick = apply
            return control
        }
        // No sample yet at T-D (the first D ticks of a race): fly idle,
        // matching an empty host buffer, not the live pad.
        if inputDelayTicks > 0 {
            return PlayerInput.idle(tick: apply)
        }
        var control = fallback
        control.tick = apply
        return control
    }

    private mutating func blendToCarryoverAnchor() {
        guard let carryover = replayCarryover else { return }
        positionOffset = carryover.anchorPosition - car.position
        headingOffset = remainder(carryover.anchorHeading - car.heading, 2 * .pi)
    }

    private mutating func applyCorrection(anchorPosition: SIMD2<Double>, anchorHeading: Double) {
        let jump = anchorPosition - car.position
        lastCorrection = simd_length(jump)
        if lastCorrection <= snapDistance * Self.knockReach {
            positionOffset = jump
            headingOffset = remainder(anchorHeading - car.heading, 2 * .pi)
        } else {
            positionOffset = .zero
            headingOffset = 0
            snapCount += 1
        }
    }

    /// One tick through the host's per-ship step. Its dent and its wear go
    /// into this ship's copy of the track unless the host's copy already
    /// has that tick, and are kept so a reconciliation can put them back.
    private mutating func fly(_ input: PlayerInput, phase: RacePhase) -> [TrackEvent] {
        // The host's clock and cold start, counted the same way: a racing
        // tick adds a step, and weapons stay cold for its first
        // `weaponsColdSeconds` of steps.
        let step = configuration.stepDuration
        if phase != .countdown { elapsed += step }
        let firstLap = phase == .racing && lapsToWin > 1
            && car.lapsCompleted < 1 && !field.contains { $0.lapsCompleted >= 1 }
        let cold = firstLap || Int((elapsed / step).rounded()) < Int((configuration.weaponsColdSeconds / step).rounded())
        let settled = TrackEngine.stepShip(
            car,
            control: input,
            track: track,
            configuration: configuration,
            deformation: deformation,
            rutMap: rutMap,
            phase: phase,
            arms: &arms,
            weaponsCold: cold,
            field: rivalsAhead(at: input.tick),
            contacts: true
        )
        car = settled.car
        if !settled.field.isEmpty { rivals = settled.field }
        armsLog.append((input.tick, arms, elapsed, car))
        if armsLog.count > history.capacity { armsLog.removeFirst(armsLog.count - history.capacity) }
        if input.tick > railsTick, let bend = settled.bend {
            press(bend)
            ownBends.append((input.tick, bend))
        }
        if input.tick > rutsTick, let wear = settled.wear {
            carve(wear)
            ownWear.append((input.tick, wear))
        }
        let horizon = tick > UInt64(history.capacity) ? tick - UInt64(history.capacity) : 0
        ownBends.removeFirst(ownBends.prefix { $0.tick <= horizon }.count)
        ownWear.removeFirst(ownWear.prefix { $0.tick <= horizon }.count)
        return settled.events
    }

    /// The rivals carried on to `tick` along their velocity, from where
    /// they last stood here (pushed or not): a cast aims at where a rival is
    /// now, a rope hauls toward it, and a lean meets it there. Car zero is
    /// this ship's slot and is never moved.
    private mutating func rivalsAhead(at tick: UInt64) -> [CarState] {
        guard rivals.count > 1 else { return rivals }
        if tick > rivalsTick {
            let ahead = Double(tick - rivalsTick) * configuration.stepDuration
            for index in rivals.indices.dropFirst() where !rivals[index].wrecked {
                rivals[index].position += rivals[index].velocity * ahead
            }
            rivalsTick = tick
        }
        return rivals
    }

    private mutating func press(_ bend: TrackEngine.RailBend) {
        deformation.bend(
            bend.side,
            around: bend.sampleIndex,
            by: bend.amount,
            radius: configuration.bendRadius,
            cap: configuration.bendCap,
            track: track
        )
    }

    private mutating func carve(_ wear: TrackEngine.RutWear) {
        rutMap.deposit(around: wear.sampleIndex, normalizedOffset: wear.normalizedOffset, amount: wear.amount, radius: wear.radius)
    }
}
