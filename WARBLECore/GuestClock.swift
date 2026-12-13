import Foundation

/// A steadied round-trip time. A ping is one sample a second and a single
/// slow one is noise; steering the guest's clock by every sample made the
/// lead jump about with it.
public struct RoundTripEstimator: Equatable, Sendable {
    /// How much of each new sample is taken in.
    public static let weight = 0.2
    /// Until the first ping lands, assume a typical Game Center cellular RTT
    /// so the guest does not fly with only `GuestClock.margin` of lead.
    public static let bootstrapMilliseconds: Double = 180
    /// Recent raw pings kept for a jitter estimate.
    public static let jitterSampleLimit = 8

    public private(set) var milliseconds: Double?
    public private(set) var samples: [Double] = []

    public init() {}

    /// Spread of recent raw pings, in milliseconds. Zero until two samples.
    public var jitterMilliseconds: Double {
        guard samples.count >= 2 else { return 0 }
        let mean = samples.reduce(0, +) / Double(samples.count)
        let variance = samples.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(samples.count)
        return variance.squareRoot()
    }

    /// A single ping may pull the estimate up by no more than this much of
    /// what it already is, plus a floor, so one stalled packet (800 ms on a
    /// 50 ms link) is a blip in the lead and the playout and not a ten-second
    /// swing. A real, lasting rise still gets through, a sample at a time.
    /// The raw sample still goes to the jitter window, which is the part
    /// that should see the spike.
    public static let spikeFactor = 3.0
    public static let spikeFloorMilliseconds = 80.0
    /// Samples taken in before the cap applies: the first few set the baseline.
    public static let spikeGuardSamples = 3

    public mutating func record(_ sample: Double) {
        guard sample >= 0 else { return }
        var weighed = sample
        if let current = milliseconds, samples.count >= Self.spikeGuardSamples {
            weighed = min(sample, current * Self.spikeFactor + Self.spikeFloorMilliseconds)
        }
        milliseconds = milliseconds.map { $0 + (weighed - $0) * Self.weight } ?? sample
        samples.append(sample)
        if samples.count > Self.jitterSampleLimit {
            samples.removeFirst(samples.count - Self.jitterSampleLimit)
        }
    }

    /// The round trip in simulation ticks, rounded up. Before the first ping
    /// the bootstrap RTT is used, not zero.
    public func ticks(stepsPerSecond: Double = 120) -> UInt64 {
        let sample = milliseconds ?? Self.bootstrapMilliseconds
        let ticks = (sample * stepsPerSecond / 1000).rounded(.up)
        // Saturate: a NaN or huge clock must never trap the conversion.
        guard ticks.isFinite, ticks > 0 else { return 0 }
        return UInt64(min(ticks, 1e9))
    }

    public mutating func reset() {
        milliseconds = nil
        samples = []
    }
}

/// How far ahead of the host's snapshot a guest may run its own prediction
/// clock before corrections pull it back.
public enum GuestClock {
    /// Ticks of headroom on top of the round trip so a slightly late pad
    /// packet still matches what the host will fly.
    public static let margin: UInt64 = 4
    /// How far past its target the guest may drift before it is eased back.
    public static let slack: UInt64 = 6
    /// The longest lead ever asked for, whatever the round trip claims.
    public static let maximumLead: UInt64 = 90

    public static func lead(roundTripTicks: UInt64) -> UInt64 {
        min(roundTripTicks + margin, maximumLead)
    }

    /// The tick the guest should carry after a snapshot lands: jump forward
    /// if it has fallen behind, creep back one tick if it has run too far
    /// ahead, else leave it alone so the clock does not stutter.
    public static func target(predicted: UInt64, authoritative: UInt64, roundTripTicks: UInt64) -> UInt64 {
        let desired = authoritative + lead(roundTripTicks: roundTripTicks)
        if predicted + slack < desired { return desired }
        if predicted > desired + slack { return predicted - 1 }
        return predicted
    }
}

/// Counters a guest board uses to see how the link is behaving on-device.
public struct GuestIngressStats: Equatable, Sendable {
    public private(set) var snapshotsReceived: UInt64 = 0
    public private(set) var lastSnapshotTick: UInt64?
    /// Smoothed snapshots per second from recent arrivals.
    public private(set) var snapshotRateHz: Double = 0
    /// How far the guest's clock has run past the latest authoritative tick.
    public private(set) var bufferDepthTicks: UInt64 = 0
    public private(set) var lastCorrection: Double = 0
    private var recentArrivals: [TimeInterval] = []

    public init() {}

    public mutating func recordSnapshot(authoritativeTick: UInt64, guestTick: UInt64, at time: TimeInterval, correction: Double = 0) {
        snapshotsReceived &+= 1
        lastSnapshotTick = authoritativeTick
        bufferDepthTicks = guestTick > authoritativeTick ? guestTick - authoritativeTick : 0
        if correction > 0 { lastCorrection = correction }
        recentArrivals.append(time)
        if recentArrivals.count > 8 { recentArrivals.removeFirst(recentArrivals.count - 8) }
        guard recentArrivals.count >= 2,
              let first = recentArrivals.first,
              let last = recentArrivals.last,
              last > first else { return }
        let span = last - first
        let arrivals = Double(recentArrivals.count - 1)
        snapshotRateHz = span > 0 ? arrivals / span : 0
    }

    public mutating func reset() {
        snapshotsReceived = 0
        lastSnapshotTick = nil
        snapshotRateHz = 0
        bufferDepthTicks = 0
        lastCorrection = 0
        recentArrivals = []
    }
}
/// Each other board's round trip, measured by this board's own pings. The
/// host broadcasts one ping a second and every guest answers, so the pongs
/// are told apart by who sent them: one pending slot, as before, could only
/// ever score whichever guest answered first.
public struct PeerLatency: Equatable, Sendable {
    public private(set) var estimators: [String: RoundTripEstimator] = [:]

    public init() {}

    public mutating func record(_ milliseconds: Double, from peer: String) {
        estimators[peer, default: RoundTripEstimator()].record(milliseconds)
    }

    public mutating func reset() { estimators = [:] }

    /// The link the shared input delay must cover: the slowest measured
    /// guest's smoothed round trip and that guest's jitter. Nil until some
    /// guest has answered a ping. `seated` limits it to boards in the race.
    public func slowest(among seated: Set<String>? = nil) -> (milliseconds: Double, jitterMilliseconds: Double)? {
        var worst: (milliseconds: Double, jitterMilliseconds: Double)?
        for (peer, estimator) in estimators where seated?.contains(peer) ?? true {
            guard let milliseconds = estimator.milliseconds, milliseconds.isFinite, milliseconds >= 0 else { continue }
            // The delay covers one way plus jitter, so the worst is the
            // largest sum, not only the longest average.
            let jitter = estimator.jitterMilliseconds
            if worst.map({ milliseconds / 2 + jitter > $0.milliseconds / 2 + $0.jitterMilliseconds }) ?? true {
                worst = (milliseconds, jitter)
            }
        }
        return worst
    }

    /// Real seconds of one-way lag per car, index = car. Cars with no
    /// measured peer (the host's own, bots, a guest who has not answered a
    /// ping yet) read zero: no guess is better than the bootstrap's.
    public func leads(seating: [String: Int], excluding local: String, cars: Int) -> [Double] {
        var leads = Array(repeating: 0.0, count: max(0, cars))
        for (peer, car) in seating where peer != local && leads.indices.contains(car) {
            guard let milliseconds = estimators[peer]?.milliseconds, milliseconds.isFinite, milliseconds > 0 else { continue }
            leads[car] = milliseconds / 2 / 1000
        }
        return leads
    }
}

/// When the guest flies its own ship, frame by frame (build 155).
///
/// Before this, a guest could step only up to `authoritative + lead`, the
/// newest snapshot's tick plus the lead, and every snapshot set its clock to
/// one tick under that. The ceiling only moved when a snapshot landed, so
/// the guest's own ship -- and the camera on it -- moved in bursts as 30 Hz
/// packets arrived: at 60 Hz half the frames flew 4 ticks and half flew
/// none, more with jitter, and the leftover time piled up in the
/// accumulator (lag deep dive, Dec 2026; `GuestStepPacerTests`).
///
/// Now the ceiling runs on in real time from the newest snapshot's arrival,
/// with `slack` ticks of room and at most `maximumRunOn` of run-on, so a
/// snapshot outage still stops the guest a short way past the host. The
/// clock is held near the desired lead by trimming the rate a few percent,
/// not by stopping it, and the leftover time is clamped to one step.
public struct GuestStepPacer: Sendable {
    /// Room above the desired tick before the ceiling stops a step.
    public static let slack: UInt64 = GuestClock.slack
    /// Longest the ceiling runs on past the newest snapshot's arrival.
    public static let maximumRunOn: TimeInterval = 0.25
    /// Most leftover time carried into the next frame, in steps.
    public static let maximumBacklogSteps = 1.0
    /// Rate trim per tick of error from the desired tick, and its bound.
    public static let trimPerTick = 0.01
    public static let maximumTrim = 0.05
    /// Error, in ticks, the trim leaves alone: inside it the rate is exact,
    /// so a 60 Hz frame flies exactly two steps and does not dither 1-3.
    public static let trimDeadband = 2.0
    /// A snapshot this many ticks older than the newest is a new race.
    public static let restartTicks: UInt64 = 240

    /// Game seconds not yet flown: what the display nudge draws ahead by.
    public private(set) var accumulator = 0.0
    public private(set) var authoritativeTick: UInt64?
    public private(set) var arrivedAt: TimeInterval = 0

    public init() {}

    public mutating func reset() {
        accumulator = 0
        authoritativeTick = nil
        arrivedAt = 0
    }

    public enum SnapshotNote: Equatable, Sendable {
        /// The newest tick so far: the ceiling now runs on from it.
        case accepted
        /// An older tick, landed late: ignored, and the guest clock is not aligned to it.
        case stale
        /// Far older than the newest (or the first): a new race.
        case restart
    }

    /// The newest snapshot this frame, and when it landed (local clock).
    /// The frame drains pending snapshots in arrival order, and the last to
    /// arrive need not carry the newest tick, so an older one is stale.
    @discardableResult
    public mutating func noteSnapshot(tick: UInt64, arrivedAt: TimeInterval) -> SnapshotNote {
        var note = SnapshotNote.accepted
        if let current = authoritativeTick, tick <= current {
            if current - tick < Self.restartTicks { return .stale }
            note = .restart
        } else if authoritativeTick == nil {
            note = .restart
        }
        // The first snapshot of a race starts the clock half a step in, so
        // a display frame that lands a little early or late still flies the
        // same number of steps instead of dithering about a step boundary.
        if authoritativeTick == nil || tick < authoritativeTick! { accumulator = 0.5 * Self.nominalStep }
        authoritativeTick = tick
        self.arrivedAt = arrivedAt
        return note
    }

    /// The 120 Hz step, for the half-step phase.
    static let nominalStep = 1.0 / 120

    /// Game ticks since the newest snapshot landed, held to `maximumRunOn`.
    public func runOnTicks(now: TimeInterval, ticksPerSecond: Double) -> Double {
        min(max(0, now - arrivedAt), Self.maximumRunOn) * max(0, ticksPerSecond)
    }

    /// Where the guest's clock should be now: the newest snapshot plus the
    /// lead plus the time since it landed. Nil before the first snapshot.
    public func desired(now: TimeInterval, roundTripTicks: UInt64, ticksPerSecond: Double) -> Double? {
        guard let authoritativeTick else { return nil }
        return Double(authoritativeTick + GuestClock.lead(roundTripTicks: roundTripTicks))
            + runOnTicks(now: now, ticksPerSecond: ticksPerSecond)
    }

    /// The highest tick the guest may fly to now. Before the first snapshot
    /// it is the lead alone, as it always was.
    public func ceiling(now: TimeInterval, roundTripTicks: UInt64, ticksPerSecond: Double) -> UInt64 {
        let lead = GuestClock.lead(roundTripTicks: roundTripTicks)
        guard let authoritativeTick else { return lead }
        let runOn = runOnTicks(now: now, ticksPerSecond: ticksPerSecond).rounded(.down)
        return authoritativeTick + lead + Self.slack + UInt64(runOn)
    }

    /// The clock a guest takes when a snapshot lands, forward only: it
    /// jumps to the desired lead when it is more than `slack` behind, and
    /// otherwise stays where it is. It never steps back: a clock that has
    /// run ahead (a late snapshot) is brought back by the pacer's rate trim
    /// and ceiling, without moving the tick label.
    public static func aligned(predicted: UInt64, authoritative: UInt64, roundTripTicks: UInt64) -> UInt64 {
        let desired = authoritative + GuestClock.lead(roundTripTicks: roundTripTicks)
        if predicted + slack < desired { return desired }
        return predicted
    }

    public struct Frame: Equatable, Sendable {
        public var steps: Int
        /// The ceiling stopped a step this frame.
        public var capped: Bool
        /// Game seconds of leftover time the clamp threw away this frame.
        public var dropped: Double

        public init(steps: Int, capped: Bool, dropped: Double = 0) {
            self.steps = steps
            self.capped = capped
            self.dropped = dropped
        }
    }

    /// One display frame: how many 120 Hz steps to fly from `tick`.
    /// `elapsed` is real seconds, `clockScale` the race clock (slow motion).
    public mutating func frame(
        tick: UInt64,
        elapsed: Double,
        clockScale: Double,
        now: TimeInterval,
        roundTripTicks: UInt64,
        maximumSteps: Int,
        stepDuration: Double
    ) -> Frame {
        let ticksPerSecond = clockScale / stepDuration
        var trim = 0.0
        if let desired = desired(now: now, roundTripTicks: roundTripTicks, ticksPerSecond: ticksPerSecond) {
            let error = Double(tick) - desired
            let outside = abs(error) > Self.trimDeadband ? error - Self.trimDeadband * (error > 0 ? 1 : -1) : 0
            trim = min(max(-outside * Self.trimPerTick, -Self.maximumTrim), Self.maximumTrim)
        }
        accumulator += max(0, elapsed) * clockScale * (1 + trim)
        let ceiling = ceiling(now: now, roundTripTicks: roundTripTicks, ticksPerSecond: ticksPerSecond)
        var steps = 0
        var capped = false
        var at = tick
        while accumulator >= stepDuration, steps < maximumSteps {
            if at >= ceiling {
                capped = true
                break
            }
            accumulator -= stepDuration
            at += 1
            steps += 1
        }
        let limit = stepDuration * Self.maximumBacklogSteps
        let dropped = max(0, accumulator - limit)
        accumulator = min(accumulator, limit)
        return Frame(steps: steps, capped: capped, dropped: dropped)
    }
}
