import Foundation

/// Smash-style shared input delay: every car, the host's included, is
/// applied at `sampleTick + D` so the host has no timing advantage and a
/// guest's prediction matches the host's race.
///
/// Offline is untouched: callers pass a delay of 0, which is a no-op.
public enum SharedInputDelay {
    /// Physics rate the delay is expressed in (the online engine's 120 Hz).
    public static let tickDuration: TimeInterval = 1.0 / 120
    /// Auto floor: about 67 ms at 120 Hz. Build 127's 50 ms floor (6T)
    /// undershot guest frame work of 34–65 ms plus path delay and produced
    /// sustained LATE at 7T; 9T in that race was clearly cleaner.
    public static let minimumAutoTicks = 8
    /// Auto ceiling: about 100 ms at 120 Hz.
    public static let maximumAutoTicks = 12
    /// Manual override range, where 0 is pre-delay (build 126) behaviour.
    public static let maximumManualTicks = 8
    /// Added to one-way transit so a little jitter still lands on time.
    public static let jitterMargin: TimeInterval = 0.020
    /// Multiplier on measured RTT jitter, added to one-way with the margin.
    public static let jitterCoefficient = 1.0
    /// Mid-race: do not move D unless the target differs by more than this.
    public static let hysteresisTicks = 1
    /// Mid-race: at most one tick of D up per this many seconds.
    public static let adjustInterval: TimeInterval = 1.0
    /// Mid-race: wait this long before walking D down, even when the target is lower.
    public static let stepDownInterval: TimeInterval = 3.0
    /// Late samples in the last meter window that keep D from stepping down
    /// and, when two ticks above the current D, allow a step up.
    public static let lateHoldCount = 20

    /// Renamed from `sharedInputDelay` (build 127, default auto) so a saved
    /// auto from that build cannot keep it on: the default is now off.
    public static let policyDefaultsKey = "sharedInputDelay2"
    /// Off, as builds 21-126 flew: the host applies every pad on arrival.
    /// Auto is still a choice in Player Settings.
    public static let defaultPolicyStorage = "0"

    /// Auto (from RTT) or a fixed 0...8 tick override; 0 is off.
    public enum Policy: Equatable, Sendable {
        case auto
        case fixed(Int)

        /// No shared delay: the pre-#47 immediate-apply feel and the default.
        public static let off = Policy.fixed(0)

        public var storage: String {
            switch self {
            case .auto: "auto"
            case .fixed(let ticks): "\(ticks)"
            }
        }

        public init(storage: String) {
            if storage == "auto" {
                self = .auto
            } else if let ticks = Int(storage) {
                self = .fixed(min(SharedInputDelay.maximumManualTicks, max(0, ticks)))
            } else {
                self = .off
            }
        }

        public static func load(from defaults: UserDefaults = .standard) -> Policy {
            Policy(storage: defaults.string(forKey: SharedInputDelay.policyDefaultsKey) ?? SharedInputDelay.defaultPolicyStorage)
        }
    }

    /// `ceil((RTT/2 + k·jitter + margin) / tick)`, clamped to the auto range.
    /// `rttMilliseconds` should be a smoothed RTT, not the last raw ping.
    public static func targetTicks(rttMilliseconds: Double, jitterMilliseconds: Double = 0) -> Int {
        let jitter = max(0, jitterMilliseconds) / 1000 * jitterCoefficient
        let oneWay = max(0, rttMilliseconds) / 1000 / 2 + jitter + jitterMargin
        let ticks = Int(ceil(oneWay / tickDuration - 1e-12))
        return min(maximumAutoTicks, max(minimumAutoTicks, ticks))
    }

    /// The D the host should advertise: auto from RTT, or a manual 0...8.
    public static func resolvedTicks(
        policy: Policy,
        rttMilliseconds: Double,
        jitterMilliseconds: Double = 0
    ) -> Int {
        switch policy {
        case .auto:
            return targetTicks(rttMilliseconds: rttMilliseconds, jitterMilliseconds: jitterMilliseconds)
        case .fixed(let ticks):
            return min(maximumManualTicks, max(0, ticks))
        }
    }

    /// Whether mid-race auto should refuse to walk D down.
    public static func shouldHoldDelay(lateInputs: Int) -> Bool {
        lateInputs >= lateHoldCount
    }

    /// Newly arrived samples whose apply tick has already passed. Overlapping
    /// window ticks already in the host buffer are skipped so LATE is unique
    /// arrivals, not packet-recounted.
    public static func lateCount(
        in samples: [PlayerInput],
        skipping heldTicks: Set<UInt64>,
        hostApplyTick: UInt64,
        delay: Int
    ) -> Int {
        var count = 0
        for sample in samples where !heldTicks.contains(sample.tick) {
            if isLate(sampleTick: sample.tick, hostApplyTick: hostApplyTick, delay: delay) {
                count += 1
            }
        }
        return count
    }

    public static func milliseconds(forTicks ticks: Int) -> Int {
        Int((Double(max(0, ticks)) * tickDuration * 1000).rounded())
    }

    /// The sample the engine should fly when it is at `applyTick`.
    public static func sampleTick(forApplyTick apply: UInt64, delay: Int) -> UInt64 {
        let steps = UInt64(max(0, delay))
        return apply > steps ? apply - steps : 0
    }

    /// When a pad stamped `sample` should be flown.
    public static func applyTick(forSampleTick sample: UInt64, delay: Int) -> UInt64 {
        sample &+ UInt64(max(0, delay))
    }

    /// The sample arrived after the host had already passed its apply tick.
    public static func isLate(sampleTick: UInt64, hostApplyTick: UInt64, delay: Int) -> Bool {
        applyTick(forSampleTick: sampleTick, delay: delay) <= hostApplyTick
    }

    /// Next mid-race D, or `nil` when hysteresis says stay put, or when a
    /// down step is held because LATE is high or the down-dwell has not elapsed.
    public static func stepped(from current: Int, toward target: Int, allowDown: Bool = true) -> Int? {
        let current = max(0, current)
        if target < current, !allowDown { return nil }
        guard abs(target - current) > hysteresisTicks else { return nil }
        return current + (target > current ? 1 : -1)
    }
}
