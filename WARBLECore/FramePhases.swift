import Foundation

/// Where a frame's main-thread work went. A frame's WORK in the link log is
/// one number; this splits it so a long frame says which part ran long.
public enum FramePhase: Int, CaseIterable, Sendable {
    /// Snapshots drained and applied: state built, smoothing fed.
    case receive
    /// The ship flown for the frame: a guest's predictor, or a host's engine.
    case sim
    /// A reconcile and its replay of pads the host has not seen.
    case replay
    /// Rival smoothing and the playout clock.
    case smooth
    /// HUD state, name tags and hulls pushed to the view.
    case view
    /// The track under the ship: chunk culling, rails, ruts, painting.
    case track
    /// LED trails under ships riding berms and slopes.
    case led
    /// Ship nodes: flames, tags, heat, arcs.
    case ships
    /// Bolts, ropes and the aim cone.
    case weapons
    /// Sound and haptics called from the frame: engine starts, cues, thrusters.
    case audio
    /// The rest of the scene's render (slow motion, camera).
    case scene
    /// Whatever the frame did that is not named above.
    case other

    /// Short tag for the log line.
    public var tag: String {
        switch self {
        case .receive: "RCV"
        case .sim: "SIM"
        case .replay: "RPL"
        case .smooth: "SMO"
        case .view: "VIEW"
        case .track: "TRK"
        case .led: "LED"
        case .ships: "SHP"
        case .weapons: "WPN"
        case .audio: "AUD"
        case .scene: "SCN"
        case .other: "OTH"
        }
    }
}

/// One frame's time per phase, in seconds, exclusive: a phase measured inside
/// another is taken out of the outer one, so the parts add up to the frame.
public struct FramePhaseSample: Equatable, Sendable {
    public var seconds: [Double]

    public init(seconds: [Double] = Array(repeating: 0, count: FramePhase.allCases.count)) {
        self.seconds = seconds
    }

    public subscript(phase: FramePhase) -> Double {
        get { seconds[phase.rawValue] }
        set { seconds[phase.rawValue] = newValue }
    }

    public var total: Double { seconds.reduce(0, +) }

    /// `RCV 2 SIM 0 ...` of the phases that took at least a millisecond.
    public func summary(minimumMilliseconds: Double = 1) -> String {
        FramePhase.allCases
            .filter { self[$0] * 1000 >= minimumMilliseconds }
            .map { "\($0.tag) \(Int((self[$0] * 1000).rounded()))" }
            .joined(separator: " ")
    }
}

/// Times the phases of one frame. Phases may nest (the scene's LED pass runs
/// inside the push to the scene); each is charged only for its own time.
/// Main-thread only, like the frame it times.
public final class FramePhaseClock {
    /// The clock of the session on screen, so code with no handle on the
    /// session (the sound bank) can charge its time to a phase. One session
    /// runs at a time and it is main-thread only, like the clock.
    nonisolated(unsafe) public static var current: FramePhaseClock?

    private let now: () -> TimeInterval
    private var sample = FramePhaseSample()
    private var open: [(phase: FramePhase, resumed: TimeInterval)] = []

    public init(now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.now = now
    }

    @discardableResult
    public func measure<T>(_ phase: FramePhase, _ body: () -> T) -> T {
        begin(phase)
        defer { end() }
        return body()
    }

    public func begin(_ phase: FramePhase) {
        let t = now()
        if let outer = open.last {
            sample[outer.phase] += t - outer.resumed
        }
        open.append((phase, t))
    }

    public func end() {
        guard let inner = open.popLast() else { return }
        let t = now()
        sample[inner.phase] += t - inner.resumed
        if !open.isEmpty { open[open.count - 1].resumed = t }
    }

    /// The frame's phases, with `other` made up to `work`; starts the next frame.
    public func finishFrame(work: TimeInterval) -> FramePhaseSample {
        var done = sample
        let named = done.total
        done[.other] += max(0, work - named)
        sample = FramePhaseSample()
        open.removeAll()
        return done
    }
}

/// Average and worst milliseconds per phase over a window of frames.
public struct FramePhaseStats: Equatable, Sendable {
    public var averageMilliseconds: [Double]
    public var worstMilliseconds: [Double]
    public var frames: Int

    public init(
        averageMilliseconds: [Double] = Array(repeating: 0, count: FramePhase.allCases.count),
        worstMilliseconds: [Double] = Array(repeating: 0, count: FramePhase.allCases.count),
        frames: Int = 0
    ) {
        self.averageMilliseconds = averageMilliseconds
        self.worstMilliseconds = worstMilliseconds
        self.frames = frames
    }

    public var isEmpty: Bool { frames == 0 }

    /// `PHASE AVG 4 · RCV 0.3/4 SHP 2.1/19 ...`: average/worst ms, only for
    /// the phases that reached a millisecond somewhere in the window.
    public var line: String {
        guard !isEmpty else { return "" }
        let average = averageMilliseconds.reduce(0, +)
        let parts = FramePhase.allCases.compactMap { phase -> String? in
            let worst = worstMilliseconds[phase.rawValue]
            guard worst >= 1 else { return nil }
            return "\(phase.tag) \(Self.short(averageMilliseconds[phase.rawValue]))/\(Int(worst.rounded()))"
        }
        let head = "PHASE AVG \(Self.short(average))"
        return parts.isEmpty ? head : head + " · " + parts.joined(separator: " ")
    }

    private static func short(_ value: Double) -> String {
        value < 10 ? String(format: "%.1f", value) : String(Int(value.rounded()))
    }
}

/// Folds frames into `FramePhaseStats`.
public struct FramePhaseTally: Sendable {
    private var sums = Array(repeating: 0.0, count: FramePhase.allCases.count)
    private var worst = Array(repeating: 0.0, count: FramePhase.allCases.count)
    private var frames = 0

    public init() {}

    public mutating func add(_ sample: FramePhaseSample) {
        frames += 1
        for index in sums.indices {
            sums[index] += sample.seconds[index]
            worst[index] = max(worst[index], sample.seconds[index])
        }
    }

    public var stats: FramePhaseStats {
        guard frames > 0 else { return FramePhaseStats() }
        return FramePhaseStats(
            averageMilliseconds: sums.map { $0 * 1000 / Double(frames) },
            worstMilliseconds: worst.map { $0 * 1000 },
            frames: frames
        )
    }

    public mutating func reset() { self = FramePhaseTally() }
}

/// The worst frame among the first ones after a session starts, with where
/// its time went: the race-load frame the START watch (which begins at the
/// green) never sees.
public struct LoadFrameWatch: Sendable {
    public let frames: Int
    private var seen = 0
    private var worstWork = 0.0
    private var worstFrame = 0
    private var worstSample = FramePhaseSample()
    private var reported = false

    public init(frames: Int = 240) { self.frames = frames }

    public var isDone: Bool { reported }

    public mutating func record(work: TimeInterval, phases: FramePhaseSample) -> String? {
        guard !reported else { return nil }
        seen += 1
        if work > worstWork {
            worstWork = work
            worstFrame = seen
            worstSample = phases
        }
        guard seen >= frames else { return nil }
        reported = true
        let split = worstSample.summary()
        return "LOAD: FIRST \(frames) FRAMES · WORST WORK \(Int((worstWork * 1000).rounded())) MS (#\(worstFrame))"
            + (split.isEmpty ? "" : " · " + split)
    }
}

/// A call into the system that can block the main thread (audio engine start,
/// session activation). Charged to a phase of the frame it ran in, and any
/// that runs long is named in the log: a frame that stalls for seconds says
/// which call it was in, not just that it stalled.
public enum SlowCall {
    /// Seconds a call may take before it is worth a line in the log.
    /// 16 ms: a once-a-window audio hitch of 20–95 ms (build 139) was
    /// invisible at 100 ms, which only named the multi-second stalls.
    public static let threshold: TimeInterval = 0.016
    nonisolated(unsafe) private static var pending: [String] = []

    @discardableResult
    public static func measure<T>(
        _ label: String,
        phase: FramePhase = .audio,
        now: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        _ body: () -> T
    ) -> T {
        let started = now()
        let result: T
        if let clock = FramePhaseClock.current {
            result = clock.measure(phase, body)
        } else {
            result = body()
        }
        let took = now() - started
        if took >= threshold {
            pending.append(FrameHitch.message(milliseconds: Int((took * 1000).rounded()), location: label))
            if pending.count > 8 { pending.removeFirst() }
        }
        return result
    }

    /// The slow calls since the last drain, oldest first.
    public static func drain() -> [String] {
        defer { pending.removeAll() }
        return pending
    }
}

/// Runs work that may block on a background queue, one at a time, and never
/// holds the caller: the frame asks and gets an answer at once. Starting the
/// audio engine took the main thread for seconds when the route or session
/// was busy; asked for through this, the frame skips the cue and goes on.
public final class BackgroundStarter: @unchecked Sendable {
    private let queue: DispatchQueue
    private let lock = NSLock()
    private var inFlight = false

    public init(label: String) {
        queue = DispatchQueue(label: label, qos: .userInitiated)
    }

    public var isBusy: Bool {
        lock.lock(); defer { lock.unlock() }
        return inFlight
    }

    /// True if `work` was queued; false if an earlier one is still running.
    @discardableResult
    public func request(_ work: @escaping @Sendable () -> Void) -> Bool {
        lock.lock()
        if inFlight { lock.unlock(); return false }
        inFlight = true
        lock.unlock()
        queue.async { [self] in
            work()
            lock.lock(); inFlight = false; lock.unlock()
        }
        return true
    }
}


/// Where every sound start goes: one serial queue, fire and forget. Device
/// logs (host build 144, guest build 148) showed `player.play`, `tone` and
/// `sfx` each holding the main thread 17-21 ms, in bursts of about seven at
/// the green. The main thread now only asks: `submit` returns at once, never
/// waits on the audio system, and the work runs here in order.
///
/// A cue is not worth a pile-up: `submit` drops the call when
/// `maximumPending` are already waiting (a blocked engine), and says so by
/// returning false. State changes (`submitAlways`: stops, the engine's
/// teardown) are never dropped, and run in the order they were asked, so a
/// stop is never overtaken by the cue asked for before it.
///
/// `close()` is the background gate: a cue still waiting when the app resigns
/// finds it shut and does nothing, because `AVAudioPlayerNode.play()` raises
/// an NSException under `.ambient` in the background (builds 18 and 126).
public final class AudioQueue: @unchecked Sendable {
    public static let maximumPending = 24

    private let queue: DispatchQueue
    private let lock = NSLock()
    private var pending = 0
    private var open = true
    private var dropped = 0

    public init(label: String) {
        queue = DispatchQueue(label: label, qos: .userInitiated)
    }

    public var isOpen: Bool {
        lock.lock(); defer { lock.unlock() }
        return open
    }

    public func setOpen(_ value: Bool) {
        lock.lock(); open = value; lock.unlock()
    }

    public var pendingCount: Int {
        lock.lock(); defer { lock.unlock() }
        return pending
    }

    public var droppedCount: Int {
        lock.lock(); defer { lock.unlock() }
        return dropped
    }

    /// Queues `work`; false if the queue is full and it was dropped.
    @discardableResult
    public func submit(_ work: @escaping @Sendable () -> Void) -> Bool {
        lock.lock()
        if pending >= Self.maximumPending {
            dropped += 1
            lock.unlock()
            return false
        }
        pending += 1
        lock.unlock()
        run(work)
        return true
    }

    /// Queues `work` whatever is waiting: for stops and teardown.
    public func submitAlways(_ work: @escaping @Sendable () -> Void) {
        lock.lock(); pending += 1; lock.unlock()
        run(work)
    }

    private func run(_ work: @escaping @Sendable () -> Void) {
        queue.async { [self] in
            work()
            lock.lock(); pending -= 1; lock.unlock()
        }
    }

    /// Blocks until everything queued so far has run. For tests and
    /// shutdown, never for a frame.
    public func waitUntilIdle() {
        queue.sync {}
    }
}
