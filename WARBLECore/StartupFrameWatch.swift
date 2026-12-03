import Foundation

/// The slowest of the first frames after the green light, written to the
/// link log once, so a start hitch says which frame it was and how long the
/// frame's own work ran against the gap before it. A gap far past the work
/// is the system stalling the app (audio, haptics, a sheet); work far past
/// the usual is ours.
public struct StartupFrameWatch: Sendable {
    public let frames: Int
    public let slowThreshold: TimeInterval
    private var seen = 0
    private var slowestWork = 0.0
    private var slowestWorkFrame = 0
    private var slowestGap = 0.0
    private var slowestGapFrame = 0
    private var slow = 0
    private var reported = false

    public init(frames: Int = 120, slowThreshold: TimeInterval = 0.05) {
        self.frames = frames
        self.slowThreshold = slowThreshold
    }

    public var isDone: Bool { reported }

    /// One frame's work and the gap since the frame before. Returns the
    /// summary line on the frame that completes the window, nil otherwise.
    public mutating func record(work: TimeInterval, gap: TimeInterval) -> String? {
        guard !reported else { return nil }
        seen += 1
        if work > slowestWork { slowestWork = work; slowestWorkFrame = seen }
        if gap > slowestGap { slowestGap = gap; slowestGapFrame = seen }
        if max(work, gap) >= slowThreshold { slow += 1 }
        guard seen >= frames else { return nil }
        reported = true
        func ms(_ value: TimeInterval) -> Int { Int((value * 1000).rounded()) }
        return "START: \(frames) FRAMES AFTER GO · WORST WORK \(ms(slowestWork)) MS (#\(slowestWorkFrame)) · "
            + "WORST GAP \(ms(slowestGap)) MS (#\(slowestGapFrame)) · \(slow) OVER \(ms(slowThreshold)) MS"
    }
}
