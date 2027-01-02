import Foundation

/// What an online race costs, counted over a window and read out as one
/// line: frames, bytes, snapshot cadence and how far the guest's own ship
/// had to be corrected. Pure counters, so the HUD and the log can show the
/// same figures and a test can pin the read-out.
public struct LinkMeter: Sendable {
    public struct Report: Equatable, Sendable {
        public var seconds: Double
        public var frames: Int
        /// Frames whose interval ran past 1.5× the window's typical cadence.
        public var slowFrames: Int
        public var longestFrameMilliseconds: Double
        /// The longest a frame's own work (stepping, drawing prep) took.
        public var longestWorkMilliseconds: Double
        /// Where the frames' work went, per phase (average and worst).
        public var phases: FramePhaseStats
        public var bytesIn: Int
        public var bytesOut: Int
        public var packetsIn: Int
        public var packetsOut: Int
        public var reliableBytesOut: Int
        public var snapshots: Int
        /// Largest snapshot payload the host sent this window (unreliable only).
        public var largestSnapshotBytes: Int
        /// Snapshots that still cleared the budget after trimming and were dropped.
        public var snapshotsDropped: Int
        /// Snapshots sent with bolts or ropes stripped to fit the budget.
        public var snapshotsTrimmed: Int
        /// The longest wait between two snapshots.
        public var longestSnapshotGapMilliseconds: Double
        public var corrections: Int
        public var meanCorrection: Double
        public var largestCorrection: Double
        public var snaps: Int
        /// Plist / LZFSE decode times this window (ms), when measured off the main thread.
        public var decodeMillisecondsP50: Double
        public var decodeMillisecondsMax: Double
        public var encodeMillisecondsP50: Double
        public var encodeMillisecondsMax: Double
        public var maxReplayStepsPerFrame: Int
        public var carryoverFrames: Int
        /// Agreed shared input delay at the close of the window.
        public var inputDelayTicks: Int
        /// Guest samples that arrived after their apply tick this window.
        public var lateInputs: Int
        /// The host's snapshots put on the wire this window, and where their bytes went.
        public var snapshotsSent: SnapshotSendStats
        /// What a guest did with the snapshots that reached it.
        public var snapshotsReceived: SnapshotReceiveStats
        /// Frame gaps, bucketed `FrameGapBuckets.labels` (9 17 25 33 50+ ms).
        public var frameGaps: [Int] = []
        /// Guest: own-ship steps per frame, 0 1 2 3 4+ (`GuestStepPacer`).
        public var ownShipSteps: [Int] = []
        /// Guest: frames where the pacer's ceiling stopped a step.
        public var ceilingFrames = 0
        /// Guest: most unflown time carried into a frame, in milliseconds.
        public var backlogMillisecondsMax = 0.0
        /// Guest: leftover time the pacer's clamp threw away this window
        /// (what a hitch costs), and frames that flew the most steps allowed.
        public var droppedMilliseconds = 0.0
        public var stepLimitFrames = 0
        /// Guest: the delay rivals are drawn at, largest this window.
        public var rivalDelayMillisecondsMax = 0.0

        /// `HOST 60 FPS · 2 SLOW 41 MS · WORK 9 MS · IN 4.1 KB/S OUT 0.3 KB/S · SNAP 29/S GAP 71 MS · FIX 0.02 MAX 0.11 SNAPS 0 · REPLAY 8 CARRY 2`
        public func line(role: String) -> String {
            guard seconds > 0 else { return role }
            let fps = Double(frames) / seconds
            var parts = [
                "\(role) \(Int(fps.rounded())) FPS",
                "\(slowFrames) SLOW \(Int(longestFrameMilliseconds.rounded())) MS",
                "WORK \(Int(longestWorkMilliseconds.rounded())) MS",
                "IN \(Self.kilobytes(bytesIn, per: seconds)) OUT \(Self.kilobytes(bytesOut, per: seconds))"
                    + (reliableBytesOut > 0 ? " (\(Self.kilobytes(reliableBytesOut, per: seconds)) REL)" : ""),
            ]
            if !phases.isEmpty { parts.append(phases.line) }
            if snapshots > 0 {
                parts.append("SNAP \(Int((Double(snapshots) / seconds).rounded()))/S GAP \(Int(longestSnapshotGapMilliseconds.rounded())) MS")
                if largestSnapshotBytes > 0 || snapshotsDropped > 0 || snapshotsTrimmed > 0 {
                    var snap = "SNAP MAX \(largestSnapshotBytes)B"
                    if snapshotsTrimmed > 0 { snap += " TRIM \(snapshotsTrimmed)" }
                    if snapshotsDropped > 0 { snap += " DROP \(snapshotsDropped)" }
                    parts.append(snap)
                }
            }
            if snapshotsReceived.isEmpty == false {
                var incoming = "SNAP IN KEY \(snapshotsReceived.keyframes) DELTA \(snapshotsReceived.deltas)"
                if snapshotsReceived.stale > 0 { incoming += " STALE \(snapshotsReceived.stale)" }
                if snapshotsReceived.noBase > 0 { incoming += " NOBASE \(snapshotsReceived.noBase)" }
                parts.append(incoming)
            }
            if snapshotsSent.count > 0 {
                let sent = snapshotsSent
                var outgoing = "SNAP OUT \(Int((Double(sent.count) / seconds).rounded()))/S"
                    + " KEY \(sent.keyframes) DELTA \(sent.deltas)"
                    + " AVG \(sent.average(sent.wireBytes))B MAX \(sent.largestWireBytes)B"
                if sent.keyframes > 0 {
                    outgoing += " KEY AVG \(sent.keyframeWireBytes / sent.keyframes)B MAX \(sent.largestKeyframeBytes)B"
                }
                if sent.deltas > 0 {
                    outgoing += " DELTA AVG \(sent.deltaWireBytes / sent.deltas)B MAX \(sent.largestDeltaBytes)B"
                }
                if snapshotsTrimmed > 0 { outgoing += " TRIM \(snapshotsTrimmed)" }
                if snapshotsDropped > 0 { outgoing += " DROP \(snapshotsDropped)" }
                parts.append(outgoing)
                parts.append(
                    "PER SNAP HDR \(sent.average(sent.headerBytes)) CARS \(sent.average(sent.carBytes))"
                        + " TICKS \(sent.average(sent.tickBytes)) BOLT \(sent.average(sent.boltBytes))"
                        + " ROPE \(sent.average(sent.ropeBytes)) OTHER \(sent.average(sent.otherBytes))"
                        + " RAW \(sent.average(sent.rawBytes)) PACKED \(sent.compressed)/\(sent.count)"
                )
            }
            if corrections > 0 {
                parts.append("FIX \(Self.short(meanCorrection)) MAX \(Self.short(largestCorrection)) SNAPS \(snaps)")
            }
            if decodeMillisecondsMax > 0 || encodeMillisecondsMax > 0 {
                var wire = "WIRE"
                if decodeMillisecondsMax > 0 {
                    wire += " DEC \(Int(decodeMillisecondsP50.rounded()))/\(Int(decodeMillisecondsMax.rounded())) MS"
                }
                if encodeMillisecondsMax > 0 {
                    wire += " ENC \(Int(encodeMillisecondsP50.rounded()))/\(Int(encodeMillisecondsMax.rounded())) MS"
                }
                parts.append(wire)
            }
            if maxReplayStepsPerFrame > 0 || carryoverFrames > 0 {
                parts.append("REPLAY \(maxReplayStepsPerFrame) CARRY \(carryoverFrames)")
            }
            if frameGaps.contains(where: { $0 > 0 }) {
                parts.append("GAPS " + zip(FrameGapBuckets.labels, frameGaps).map { "\($0):\($1)" }.joined(separator: " "))
            }
            if ownShipSteps.contains(where: { $0 > 0 }) {
                let labels = ["0", "1", "2", "3", "4+"]
                parts.append(
                    "STEPS " + zip(labels, ownShipSteps).map { "\($0):\($1)" }.joined(separator: " ")
                        + " CEIL \(ceilingFrames) BACKLOG \(Int(backlogMillisecondsMax.rounded())) MS DROPPED \(Int(droppedMilliseconds.rounded())) MS MAXED \(stepLimitFrames)"
                )
            }
            if rivalDelayMillisecondsMax > 0 {
                parts.append("RIVAL DELAY \(Int(rivalDelayMillisecondsMax.rounded())) MS BEHIND HOST")
            }
            parts.append(
                "SHARED \(inputDelayTicks)T \(SharedInputDelay.milliseconds(forTicks: inputDelayTicks))MS LATE \(lateInputs)"
            )
            return parts.joined(separator: " · ")
        }

        private static func kilobytes(_ bytes: Int, per seconds: Double) -> String {
            String(format: "%.1f KB/S", Double(bytes) / seconds / 1024)
        }

        private static func short(_ value: Double) -> String { String(format: "%.2f", value) }

        fileprivate static func percentile50(_ sorted: [Double]) -> Double {
            guard !sorted.isEmpty else { return 0 }
            return sorted[sorted.count / 2]
        }
    }

    /// A frame is slow when its interval exceeds this times the window's
    /// typical cadence (the median interval). Fixed 13 ms treated every 60 Hz
    /// frame as a hitch (build 119's HUD: 298 SLOW at 60 FPS).
    public var slowFrameMultiplier = 1.5
    public var windowSeconds = 5.0

    private var windowStart: TimeInterval?
    private var lastFrame: TimeInterval?
    private var lastSnapshot: TimeInterval?
    private var frames = 0
    private var longestFrame = 0.0
    private var longestWork = 0.0
    private var phaseTally = FramePhaseTally()
    private var bytesIn = 0
    private var bytesOut = 0
    private var packetsIn = 0
    private var packetsOut = 0
    private var reliableBytesOut = 0
    private var snapshots = 0
    private var largestSnapshotBytes = 0
    private var snapshotsDropped = 0
    private var snapshotsTrimmed = 0
    private var longestSnapshotGap = 0.0
    private var corrections = 0
    private var correctionSum = 0.0
    private var largestCorrection = 0.0
    private var snaps = 0
    private var decodeSamples: [Double] = []
    private var encodeSamples: [Double] = []
    private var maxReplaySteps = 0
    private var carryoverFrames = 0
    private var intervals: [Double] = []
    private var inputDelayTicks = 0
    private var lateInputs = 0
    private var snapshotsSent = SnapshotSendStats()
    private var snapshotsReceived = SnapshotReceiveStats()
    private var ownSteps = [Int](repeating: 0, count: 5)
    private var ceilingFrames = 0
    private var backlogMax = 0.0
    private var rivalDelayMax = 0.0
    private var dropped = 0.0
    private var stepLimitFrames = 0
    /// Late samples in the still-open window, plus the last closed report.
    public var lateInputsInWindow: Int { lateInputs }
    public var lastReportedLateInputs: Int { latest?.lateInputs ?? 0 }

    /// The last whole window's figures, kept until the next window closes.
    public private(set) var latest: Report?

    public init() {}

    /// The app was away (an edge swipe, Control Center) and the display
    /// link with it: the next frame's interval is the time away, not a
    /// hitch, so it is not measured. A host's 2 s "slow frame" on build 82
    /// was Ian swiping out of the app.
    public mutating func resumed() {
        lastFrame = nil
    }

    /// The app was away for `seconds`: that time is not racing, so it comes
    /// out of the open window's length and the snapshot-gap clock. The next
    /// frame's interval is not measured either.
    public mutating func resumed(afterInactive seconds: TimeInterval) {
        lastFrame = nil
        let away = max(0, seconds)
        if let start = windowStart { windowStart = start + away }
        if let snap = lastSnapshot { lastSnapshot = snap + away }
    }

    /// Once a frame, with the frame's timestamp and how long its own work
    /// took. Returns a report when a window has just closed.
    @discardableResult
    public mutating func frame(at now: TimeInterval, work: TimeInterval, phases: FramePhaseSample? = nil) -> Report? {
        if windowStart == nil { windowStart = now }
        if let lastFrame {
            let interval = now - lastFrame
            frames += 1
            intervals.append(interval)
            longestFrame = max(longestFrame, interval)
        }
        lastFrame = now
        longestWork = max(longestWork, work)
        if let phases { phaseTally.add(phases) }
        guard let windowStart, now - windowStart >= windowSeconds else { return nil }
        let cadence = Report.percentile50(intervals.sorted())
        let slowLimit = cadence * slowFrameMultiplier
        let slowFrames = intervals.reduce(0) { $0 + ($1 > slowLimit ? 1 : 0) }
        let report = Report(
            seconds: now - windowStart,
            frames: frames,
            slowFrames: slowFrames,
            longestFrameMilliseconds: longestFrame * 1000,
            longestWorkMilliseconds: longestWork * 1000,
            phases: phaseTally.stats,
            bytesIn: bytesIn,
            bytesOut: bytesOut,
            packetsIn: packetsIn,
            packetsOut: packetsOut,
            reliableBytesOut: reliableBytesOut,
            snapshots: snapshots,
            largestSnapshotBytes: largestSnapshotBytes,
            snapshotsDropped: snapshotsDropped,
            snapshotsTrimmed: snapshotsTrimmed,
            longestSnapshotGapMilliseconds: longestSnapshotGap * 1000,
            corrections: corrections,
            meanCorrection: corrections > 0 ? correctionSum / Double(corrections) : 0,
            largestCorrection: largestCorrection,
            snaps: snaps,
            decodeMillisecondsP50: Report.percentile50(decodeSamples.sorted()),
            decodeMillisecondsMax: decodeSamples.max() ?? 0,
            encodeMillisecondsP50: Report.percentile50(encodeSamples.sorted()),
            encodeMillisecondsMax: encodeSamples.max() ?? 0,
            maxReplayStepsPerFrame: maxReplaySteps,
            carryoverFrames: carryoverFrames,
            inputDelayTicks: inputDelayTicks,
            lateInputs: lateInputs,
            snapshotsSent: snapshotsSent,
            snapshotsReceived: snapshotsReceived,
            frameGaps: FrameGapBuckets.count(intervals),
            ownShipSteps: ownSteps,
            ceilingFrames: ceilingFrames,
            backlogMillisecondsMax: backlogMax * 1000,
            droppedMilliseconds: dropped * 1000,
            stepLimitFrames: stepLimitFrames,
            rivalDelayMillisecondsMax: rivalDelayMax * 1000
        )
        latest = report
        self.windowStart = now
        frames = 0
        longestFrame = 0
        longestWork = 0
        phaseTally.reset()
        bytesIn = 0
        bytesOut = 0
        packetsIn = 0
        packetsOut = 0
        reliableBytesOut = 0
        snapshots = 0
        largestSnapshotBytes = 0
        snapshotsDropped = 0
        snapshotsTrimmed = 0
        longestSnapshotGap = 0
        corrections = 0
        correctionSum = 0
        largestCorrection = 0
        snaps = 0
        decodeSamples = []
        encodeSamples = []
        maxReplaySteps = 0
        carryoverFrames = 0
        intervals = []
        lateInputs = 0
        snapshotsSent = SnapshotSendStats()
        snapshotsReceived = SnapshotReceiveStats()
        ownSteps = [Int](repeating: 0, count: 5)
        ceilingFrames = 0
        backlogMax = 0
        rivalDelayMax = 0
        dropped = 0
        stepLimitFrames = 0
        return report
    }

    public mutating func received(bytes: Int) {
        bytesIn += bytes
        packetsIn += 1
    }

    public mutating func sent(bytes: Int, reliable: Bool) {
        bytesOut += bytes
        packetsOut += 1
        if reliable { reliableBytesOut += bytes }
    }

    public mutating func snapshot(at now: TimeInterval) {
        snapshots += 1
        if let lastSnapshot { longestSnapshotGap = max(longestSnapshotGap, now - lastSnapshot) }
        lastSnapshot = now
    }

    public mutating func recordSnapshotOutbound(bytes: Int, trimmed: Bool) {
        largestSnapshotBytes = max(largestSnapshotBytes, bytes)
        if trimmed { snapshotsTrimmed += 1 }
    }

    /// One host snapshot actually handed to the link: keyframe or delta,
    /// with where its bytes went. Log-only.
    public mutating func recordSnapshotSent(_ packet: SnapshotWireAccounting) {
        snapshotsSent.add(packet)
        largestSnapshotBytes = max(largestSnapshotBytes, packet.wireBytes)
    }

    /// A guest applied a keyframe or a delta.
    public mutating func recordSnapshotApplied(keyframe: Bool) {
        if keyframe { snapshotsReceived.keyframes += 1 } else { snapshotsReceived.deltas += 1 }
    }

    /// A guest refused a snapshot as older than one it already applied.
    public mutating func recordSnapshotStale() {
        snapshotsReceived.stale += 1
    }

    /// A guest could not apply a delta: it names a keyframe the guest lacks.
    public mutating func recordDeltaWithoutBase() {
        snapshotsReceived.noBase += 1
    }

    public mutating func recordSnapshotDropped() {
        snapshotsDropped += 1
    }

    /// A reconciliation of the guest's own ship: how far it moved, and
    /// whether it was a snap rather than an easing.
    public mutating func corrected(by distance: Double, snapped: Bool) {
        corrections += 1
        correctionSum += distance
        largestCorrection = max(largestCorrection, distance)
        if snapped { snaps += 1 }
    }

    public mutating func noteInputDelay(_ ticks: Int) {
        inputDelayTicks = max(0, ticks)
    }

    public mutating func noteLateInputs(_ count: Int) {
        lateInputs += max(0, count)
    }

    public mutating func recordDecode(milliseconds: Double) {
        guard milliseconds > 0 else { return }
        decodeSamples.append(milliseconds)
    }

    public mutating func recordEncode(milliseconds: Double) {
        guard milliseconds > 0 else { return }
        encodeSamples.append(milliseconds)
    }

    /// Guest reconcile replay work in one display frame, and whether carryover
    /// was still active after it.
    public mutating func replayed(steps: Int, inCarryover: Bool) {
        maxReplaySteps = max(maxReplaySteps, steps)
        if inCarryover { carryoverFrames += 1 }
    }

    /// Guest: one frame of the own ship's steps, whether the ceiling stopped
    /// one, and the unflown time carried on (real seconds).
    public mutating func ownShipSteps(_ steps: Int, capped: Bool, backlogSeconds: Double, droppedSeconds: Double = 0, atStepLimit: Bool = false) {
        if atStepLimit { stepLimitFrames += 1 }
        if droppedSeconds.isFinite { dropped += max(0, droppedSeconds) }
        ownSteps[min(max(0, steps), 4)] += 1
        if capped { ceilingFrames += 1 }
        if backlogSeconds.isFinite { backlogMax = max(backlogMax, backlogSeconds) }
    }

    /// Guest: the delay the rivals are drawn at this frame.
    public mutating func rivalDelay(seconds: Double) {
        if seconds.isFinite { rivalDelayMax = max(rivalDelayMax, seconds) }
    }
}

/// Frame gaps by the display intervals they are nearest: 120 Hz (8.3 ms),
/// 60 Hz (16.7), a 40 Hz stutter (25), one dropped 60 Hz frame (33), and
/// worse. Uneven gaps read as lag even at a steady average.
public enum FrameGapBuckets {
    /// The last bucket starts at 41.7 ms: anything past 42.
    public static let labels = ["9", "17", "25", "33", "42+"]
    /// Upper bounds in seconds, midway between the bucket centres.
    static let bounds = [0.0125, 0.0208, 0.0292, 0.0417]

    public static func bucket(_ interval: Double) -> Int {
        bounds.firstIndex { interval <= $0 } ?? bounds.count
    }

    public static func count(_ intervals: [Double]) -> [Int] {
        var counts = [Int](repeating: 0, count: labels.count)
        for interval in intervals { counts[bucket(interval)] += 1 }
        return counts
    }
}

/// The reliable bytes a second the host may spend on dents and wear
/// (build 109). Rails and ruts go reliably and in order, so a burst of
/// them queues behind itself and the guest's pads wait in the same queue;
/// capping the packets (wire v36) bounded each one, not the stream. A
/// token bucket: every send spends what it cost, a send is allowed while
/// the bucket is above empty (so one packet may overshoot), and a delta
/// that has to wait is not lost -- the next packet carries it.
public struct WearBudget: Sendable {
    public var bytesPerSecond: Double
    /// How much may go at once after a quiet spell.
    public var burstBytes: Double
    private var tokens: Double
    private var refilledAt: TimeInterval?

    public init(bytesPerSecond: Double = 16_384, burstBytes: Double = 24_576) {
        self.bytesPerSecond = bytesPerSecond
        self.burstBytes = burstBytes
        tokens = burstBytes
    }

    public mutating func allows(at now: TimeInterval) -> Bool {
        refill(at: now)
        return tokens > 0
    }

    public mutating func spent(_ bytes: Int, at now: TimeInterval) {
        refill(at: now)
        tokens -= Double(bytes)
    }

    /// Debits an estimate when a packet is enqueued, so `allows` cannot
    /// pass another send while the first is still encoding (#25's deferred
    /// `spent` let a second packet through).
    @discardableResult
    public mutating func reserve(_ bytes: Int, at now: TimeInterval) -> Int {
        let reserved = max(0, bytes)
        spent(reserved, at: now)
        return reserved
    }

    /// After encode, credit or debit the difference between the reservation
    /// and the bytes that actually went on the wire (0 if the send failed).
    public mutating func reconcile(reserved: Int, actual: Int, at now: TimeInterval) {
        spent(actual - reserved, at: now)
    }

    private mutating func refill(at now: TimeInterval) {
        if let refilledAt, now > refilledAt {
            tokens = min(burstBytes, tokens + (now - refilledAt) * bytesPerSecond)
        }
        refilledAt = now
    }
}