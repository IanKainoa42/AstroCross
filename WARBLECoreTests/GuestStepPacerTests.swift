import Foundation
import Testing
@testable import WARBLECore

/// The guest's own-ship clock against a host sending 30 snapshots a second
/// over a jittery link. Before build 155 the guest could only step up to the
/// newest snapshot's tick plus the lead, so its ship moved in bursts as
/// packets landed (the cap-gating bug). `legacy: true` replays that rule.
@Suite("Guest step pacer")
struct GuestStepPacerTests {
    struct Run {
        var histogram = [Int](repeating: 0, count: 5)
        var cappedFrames = 0
        var worstOverCeiling = Int.min
        var finalError = 0.0
        var frames: Int { histogram.reduce(0, +) }
        var nonZero: Double { frames == 0 ? 0 : Double(frames - histogram[0]) / Double(frames) }
        func share(_ steps: Int) -> Double { frames == 0 ? 0 : Double(histogram[min(steps, 4)]) / Double(frames) }
    }

    static let step = 1.0 / 120

    /// Host snapshots every 4 ticks, landing `oneWay + jitter·u` later;
    /// frames at `frameRate`. Snapshots sent inside `outage` never land.
    /// Frames before `measureFrom` seconds are not counted.
    static func simulate(
        frameRate: Double,
        oneWay: Double = 0.04,
        jitter: Double = 0.03,
        seconds: Double = 20,
        outage: Range<Double>? = nil,
        measureFrom: Double = 2,
        legacy: Bool = false,
        seed: UInt64 = 7
    ) -> Run {
        var rng = SplitMix64(seed: seed)
        var arrivals: [(at: Double, tick: UInt64)] = []
        var hostTick: UInt64 = 0
        while Double(hostTick) * step < seconds + 1 {
            hostTick += 4
            let sent = Double(hostTick) * step
            if let outage, outage.contains(sent) { continue }
            arrivals.append((sent + oneWay + jitter * rng.uniform(), hostTick))
        }
        arrivals.sort { $0.at < $1.at }
        let roundTripTicks = UInt64((2 * oneWay * 120).rounded(.up))
        let lead = GuestClock.lead(roundTripTicks: roundTripTicks)
        let maximumSteps = OnlineFrameRate.maximumGuestSteps(at: Int(frameRate))
        var pacer = GuestStepPacer()
        var tick: UInt64 = 0
        var authoritative: UInt64?
        var legacyAccumulator = 0.0
        var next = 0
        var run = Run()
        let frameCount = Int(seconds * frameRate)
        for frame in 0 ..< frameCount {
            let now = Double(frame) / frameRate
            var newest: (at: Double, tick: UInt64)?
            while next < arrivals.count, arrivals[next].at <= now {
                if newest == nil || arrivals[next].tick > newest!.tick { newest = arrivals[next] }
                next += 1
            }
            if let newest, newest.tick > (authoritative ?? 0) {
                authoritative = newest.tick
                if legacy {
                    let aligned = GuestClock.target(predicted: tick, authoritative: newest.tick, roundTripTicks: roundTripTicks)
                    let cap = newest.tick + lead
                    tick = aligned >= cap ? cap - 1 : aligned
                } else {
                    tick = GuestStepPacer.aligned(predicted: tick, authoritative: newest.tick, roundTripTicks: roundTripTicks)
                    pacer.noteSnapshot(tick: newest.tick, arrivedAt: newest.at)
                }
            }
            guard let authoritative else { continue }
            var steps = 0
            var capped = false
            if legacy {
                let cap = authoritative + lead
                legacyAccumulator += 1 / frameRate
                while legacyAccumulator >= step, steps < maximumSteps {
                    if tick + UInt64(steps) >= cap { capped = true; break }
                    legacyAccumulator -= step
                    steps += 1
                }
            } else {
                let result = pacer.frame(
                    tick: tick, elapsed: 1 / frameRate, clockScale: 1, now: now,
                    roundTripTicks: roundTripTicks, maximumSteps: maximumSteps, stepDuration: step
                )
                steps = result.steps
                capped = result.capped
            }
            tick += UInt64(steps)
            let bound = authoritative + lead + GuestStepPacer.slack + UInt64(GuestStepPacer.maximumRunOn * 120)
            run.worstOverCeiling = max(run.worstOverCeiling, Int(tick) - Int(bound))
            if now >= measureFrom {
                run.histogram[min(steps, 4)] += 1
                if capped { run.cappedFrames += 1 }
            }
            if !legacy, let desired = pacer.desired(now: now, roundTripTicks: roundTripTicks, ticksPerSecond: 120) {
                run.finalError = Double(tick) - desired
            }
        }
        return run
    }

    static func describe(_ label: String, _ run: Run) -> String {
        "PACER \(label): steps 0/1/2/3/4+ \(run.histogram) nonzero \(String(format: "%.1f", run.nonZero * 100))% capped \(run.cappedFrames) error \(String(format: "%.1f", run.finalError))"
    }

    @Test("Cap gating (regression): the old rule moved the guest's ship on about half the frames at 60 Hz")
    func legacyRuleGatesOnSnapshots() {
        let old = Self.simulate(frameRate: 60, legacy: true)
        let new = Self.simulate(frameRate: 60)
        print(Self.describe("legacy 60Hz", old))
        print(Self.describe("new 60Hz", new))
        #expect(old.nonZero < 0.6)
        #expect(new.nonZero >= 0.97)
        #expect(new.cappedFrames == 0)
    }

    @Test("30 Hz snapshots, 60 Hz frames, jitter: two steps a frame, every frame", arguments: [0.0, 0.01, 0.03, 0.06])
    func evenAtSixty(jitter: Double) {
        let run = Self.simulate(frameRate: 60, oneWay: 0.04, jitter: jitter)
        print(Self.describe("60Hz jitter \(Int(jitter * 1000))ms", run))
        #expect(run.nonZero >= 0.97)
        #expect(run.share(2) >= 0.9)
        #expect(abs(run.finalError) <= Double(GuestStepPacer.slack))
    }

    @Test("30 Hz snapshots, 120 Hz frames, jitter: one step a frame", arguments: [0.0, 0.03, 0.06])
    func evenAtOneTwenty(jitter: Double) {
        let run = Self.simulate(frameRate: 120, oneWay: 0.04, jitter: jitter)
        print(Self.describe("120Hz jitter \(Int(jitter * 1000))ms", run))
        #expect(run.nonZero >= 0.97)
        #expect(run.share(1) >= 0.9)
    }

    @Test("A snapshot outage stops the guest a short way past the host: the ceiling holds")
    func outageHoldsTheCeiling() {
        let run = Self.simulate(frameRate: 60, seconds: 7, outage: 5 ..< 7, measureFrom: 5)
        print(Self.describe("outage", run))
        #expect(run.worstOverCeiling <= 0)
        // About 1.75 s of the 2 s outage is past the run-on, every frame of it capped.
        #expect(run.cappedFrames >= 90)
    }

    @Test("After a gap the guest jumps back to the lead and steps evenly again")
    func resyncAfterAGap() {
        let run = Self.simulate(frameRate: 60, seconds: 14, outage: 5 ..< 7, measureFrom: 8)
        print(Self.describe("resync", run))
        #expect(run.nonZero >= 0.97)
        #expect(run.cappedFrames == 0)
        #expect(abs(run.finalError) <= Double(GuestStepPacer.slack))
    }

    @Test("The ceiling runs on with real time from the snapshot's arrival, up to the run-on")
    func ceilingRunsOn() {
        var pacer = GuestStepPacer()
        #expect(pacer.ceiling(now: 0, roundTripTicks: 20, ticksPerSecond: 120) == 24)
        pacer.noteSnapshot(tick: 100, arrivedAt: 10)
        let base = UInt64(100 + 24) + GuestStepPacer.slack
        #expect(pacer.ceiling(now: 10, roundTripTicks: 20, ticksPerSecond: 120) == base)
        #expect(pacer.ceiling(now: 10.125, roundTripTicks: 20, ticksPerSecond: 120) == base + 15)
        #expect(pacer.ceiling(now: 30, roundTripTicks: 20, ticksPerSecond: 120) == base + 30)
        // An older snapshot does not move it back; a new race (far older tick) does.
        pacer.noteSnapshot(tick: 96, arrivedAt: 11)
        #expect(pacer.authoritativeTick == 100)
        pacer.noteSnapshot(tick: 1000, arrivedAt: 12)
        pacer.noteSnapshot(tick: 4, arrivedAt: 13)
        #expect(pacer.authoritativeTick == 4)
    }

    @Test("A landed snapshot never moves the guest clock back")
    func alignedIsForwardOnly() {
        // In step with the lead, or within slack behind: left where it is.
        #expect(GuestStepPacer.aligned(predicted: 124, authoritative: 100, roundTripTicks: 20) == 124)
        #expect(GuestStepPacer.aligned(predicted: 118, authoritative: 100, roundTripTicks: 20) == 118)
        // Far behind: jump to the lead.
        #expect(GuestStepPacer.aligned(predicted: 50, authoritative: 100, roundTripTicks: 20) == 124)
        // Ahead, even far ahead: stays. The trim and ceiling bring it back.
        #expect(GuestStepPacer.aligned(predicted: 127, authoritative: 100, roundTripTicks: 20) == 127)
        #expect(GuestStepPacer.aligned(predicted: 200, authoritative: 100, roundTripTicks: 20) == 200)
    }

    /// Ticks the clock was moved back by landed snapshots, summed, and the
    /// worst |tick - desired| over the run, with the new forward-only rule or
    /// the rule this PR first shipped (creep back, capped at auth+lead+slack).
    static func rewindRun(jitter: Double, oldRule: Bool, seconds: Double = 30, seed: UInt64 = 11) -> (rewound: UInt64, count: Int, worstError: Double) {
        var rng = SplitMix64(seed: seed)
        let step = Self.step, frameRate = 60.0, oneWay = 0.04
        var arrivals: [(at: Double, tick: UInt64)] = []
        var hostTick: UInt64 = 0
        while Double(hostTick) * step < seconds + 1 {
            hostTick += 4
            arrivals.append((Double(hostTick) * step + oneWay + jitter * rng.uniform(), hostTick))
        }
        arrivals.sort { $0.at < $1.at }
        let rtt = UInt64((2 * oneWay * 120).rounded(.up))
        let lead = GuestClock.lead(roundTripTicks: rtt)
        var pacer = GuestStepPacer()
        var tick: UInt64 = 0
        var newestSeen: UInt64 = 0
        var next = 0
        var rewound: UInt64 = 0
        var count = 0
        var worst = 0.0
        for frame in 0 ..< Int(seconds * frameRate) {
            let now = Double(frame) / frameRate
            var newest: (at: Double, tick: UInt64)?
            while next < arrivals.count, arrivals[next].at <= now {
                if newest == nil || arrivals[next].tick > newest!.tick { newest = arrivals[next] }
                next += 1
            }
            if let newest, newest.tick > newestSeen {
                newestSeen = newest.tick
                pacer.noteSnapshot(tick: newest.tick, arrivedAt: newest.at)
                let live: UInt64
                if oldRule {
                    let target = GuestClock.target(predicted: tick, authoritative: newest.tick, roundTripTicks: rtt)
                    live = min(target, newest.tick + lead + GuestStepPacer.slack)
                } else {
                    live = GuestStepPacer.aligned(predicted: tick, authoritative: newest.tick, roundTripTicks: rtt)
                }
                if live < tick { rewound += tick - live; count += 1 }
                tick = live
            }
            guard newestSeen > 0 else { continue }
            let result = pacer.frame(tick: tick, elapsed: 1 / frameRate, clockScale: 1, now: now, roundTripTicks: rtt, maximumSteps: 6, stepDuration: step)
            tick += UInt64(result.steps)
            if now > 2, let desired = pacer.desired(now: now, roundTripTicks: rtt, ticksPerSecond: 120) {
                worst = max(worst, abs(Double(tick) - desired))
            }
        }
        return (rewound, count, worst)
    }

    @Test("No rewound ticks under jitter, up to 100 ms", arguments: [0.0, 0.03, 0.06, 0.1])
    func noRewindsUnderJitter(jitter: Double) {
        let old = Self.rewindRun(jitter: jitter, oldRule: true)
        let new = Self.rewindRun(jitter: jitter, oldRule: false)
        print("REWIND jitter \(Int(jitter * 1000))ms: old rule \(old.rewound) ticks in \(old.count) rewinds, worst error \(String(format: "%.1f", old.worstError)); new \(new.rewound) ticks in \(new.count), worst error \(String(format: "%.1f", new.worstError))")
        #expect(new.rewound == 0)
        #expect(new.worstError <= Double(GuestStepPacer.slack) + 3)
    }

    @Test("Stale and restart snapshots are told apart")
    func staleAndRestartNotes() {
        var pacer = GuestStepPacer()
        #expect(pacer.noteSnapshot(tick: 100, arrivedAt: 1) == .restart)
        #expect(pacer.noteSnapshot(tick: 104, arrivedAt: 1.03) == .accepted)
        #expect(pacer.noteSnapshot(tick: 102, arrivedAt: 1.05) == .stale)
        #expect(pacer.noteSnapshot(tick: 104, arrivedAt: 1.06) == .stale)
        #expect(pacer.authoritativeTick == 104)
        #expect(pacer.arrivedAt == 1.03)
        #expect(pacer.noteSnapshot(tick: 3000, arrivedAt: 30) == .accepted)
        #expect(pacer.noteSnapshot(tick: 4, arrivedAt: 31) == .restart)
        #expect(pacer.authoritativeTick == 4)
    }

    @Test("A hitch throws leftover time away, and the pacer reports it")
    func droppedTimeIsReported() {
        var pacer = GuestStepPacer()
        pacer.noteSnapshot(tick: 0, arrivedAt: 0)
        let hitch = pacer.frame(tick: 0, elapsed: 0.12, clockScale: 1, now: 0.12, roundTripTicks: 0, maximumSteps: 6, stepDuration: Self.step)
        #expect(hitch.steps == 6)
        // 120 ms in, sped up 5% because the clock starts behind the lead, 6 steps flown, one step kept: about 72 ms.
        #expect(hitch.dropped > 0.06 && hitch.dropped < 0.08)
        let calm = pacer.frame(tick: 6, elapsed: 1.0 / 60, clockScale: 1, now: 0.137, roundTripTicks: 0, maximumSteps: 6, stepDuration: Self.step)
        #expect(calm.dropped == 0)
    }

    @Test("Slow-mo entry: the shrinking lead caps about two frames, and nothing rewinds")
    func slowMotionEntry() {
        var pacer = GuestStepPacer()
        let frameRate = 60.0
        var arrivals: [(at: Double, tick: UInt64)] = (1 ... 240).map { i -> (at: Double, tick: UInt64) in (Double(i * 4) / 120 + 0.04, UInt64(i * 4)) }
        var tick: UInt64 = 0
        var next = 0
        var capped = 0
        var rewound: UInt64 = 0
        for frame in 0 ..< Int(8 * frameRate) {
            let now = Double(frame) / frameRate
            let scale = (now >= 4 && now < 5) ? 0.4 : 1.0
            let rtt = UInt64((0.08 * 120 * scale).rounded(.up))
            var newest: (Double, UInt64)?
            while next < arrivals.count, arrivals[next].0 <= now { newest = arrivals[next]; next += 1 }
            if let newest, newest.1 > (pacer.authoritativeTick ?? 0) || pacer.authoritativeTick == nil {
                pacer.noteSnapshot(tick: newest.1, arrivedAt: newest.0)
                let live = GuestStepPacer.aligned(predicted: tick, authoritative: newest.1, roundTripTicks: rtt)
                if live < tick { rewound += tick - live }
                tick = live
            }
            guard pacer.authoritativeTick != nil else { continue }
            let result = pacer.frame(tick: tick, elapsed: 1 / frameRate, clockScale: scale, now: now, roundTripTicks: rtt, maximumSteps: 6, stepDuration: Self.step)
            if result.capped { capped += 1 }
            tick += UInt64(result.steps)
        }
        print("SLOWMO ENTRY: capped frames \(capped), rewound \(rewound)")
        #expect(rewound == 0)
        #expect(capped <= 4)
    }

    @Test("Leftover time is clamped to one step, and slow motion flies fewer steps")
    func backlogClampAndSlowMotion() {
        var pacer = GuestStepPacer()
        pacer.noteSnapshot(tick: 0, arrivedAt: 0)
        let hitch = pacer.frame(tick: 0, elapsed: 0.1, clockScale: 1, now: 0.1, roundTripTicks: 0, maximumSteps: 6, stepDuration: Self.step)
        #expect(hitch.steps == 6)
        #expect(pacer.accumulator <= Self.step + 1e-12)
        var slow = GuestStepPacer()
        slow.noteSnapshot(tick: 0, arrivedAt: 0)
        var tick: UInt64 = GuestClock.lead(roundTripTicks: 0)
        var total = 0
        // A fifth of a second at half speed is 12 ticks.
        for frame in 1 ... 12 {
            let result = slow.frame(tick: tick, elapsed: 1.0 / 60, clockScale: 0.5, now: Double(frame) / 60, roundTripTicks: 0, maximumSteps: 6, stepDuration: Self.step)
            tick += UInt64(result.steps)
            total += result.steps
            #expect(!result.capped)
        }
        #expect(abs(total - 12) <= 2)
    }
}

@Suite("Link log: frame gaps and own-ship steps")
struct LinkMeterPacingFieldsTests {
    @Test("Frame gaps land in the nearest display bucket")
    func gapBuckets() {
        #expect(FrameGapBuckets.count([0.0083, 0.0167, 0.0168, 0.025, 0.0333, 0.05, 0.2]) == [1, 2, 1, 1, 2])
    }

    @Test("The 5 s line carries GAPS, STEPS with CEIL and BACKLOG, and RIVALS")
    func lineFields() {
        var meter = LinkMeter()
        var now = 0.0
        var report: LinkMeter.Report?
        meter.frame(at: now, work: 0.001)
        for index in 0 ..< 330 {
            meter.ownShipSteps(index == 0 ? 0 : 2, capped: index == 0, backlogSeconds: 0.004)
            meter.rivalDelay(seconds: 0.062)
            now += index == 100 ? 1.0 / 30 : 1.0 / 60
            if let closed = meter.frame(at: now, work: 0.001) { report = closed; break }
        }
        let line = report?.line(role: "GUEST") ?? ""
        print(line)
        #expect(line.contains("GAPS 9:0 17:"))
        #expect(line.contains("33:1"))
        #expect(line.contains("STEPS 0:1 1:0 2:"))
        #expect(line.contains("CEIL 1 BACKLOG 4 MS DROPPED 0 MS MAXED 0"))
        #expect(line.contains("RIVAL DELAY 62 MS BEHIND HOST"))
    }
}
