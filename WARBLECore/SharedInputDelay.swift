import Foundation

/// Smash-style shared input delay: every car, the host's included, is
/// applied at `sampleTick + D` so the host has no timing advantage and a
/// guest's prediction matches the host's race.
///
/// Offline is untouched: callers pass a delay of 0, which is a no-op.
public enum SharedInputDelay {
    /// Physics rate the delay is expressed in (the online engine's 120 Hz).
    public static let tickDuration: TimeInterval = 1.0 / 120
    /// Auto floor: about 50 ms at 120 Hz.
    public static let minimumAutoTicks = 6
    /// Auto ceiling: about 100 ms at 120 Hz.
    public static let maximumAutoTicks = 12
    /// Manual override range, where 0 is pre-delay (build 126) behaviour.
    public static let maximumManualTicks = 8
    /// Added to one-way transit so a little jitter still lands on time.
    public static let jitterMargin: TimeInterval = 0.020
    /// Mid-race: do not move D unless the target differs by more than this.
    public static let hysteresisTicks = 1
    /// Mid-race: at most one tick of D per this many seconds.
    public static let adjustInterval: TimeInterval = 1.0

    public static let policyDefaultsKey = "sharedInputDelay"

    /// Auto (from RTT) or a fixed 0...8 tick override.
    public enum Policy: Equatable, Sendable {
        case auto
        case fixed(Int)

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
                self = .auto
            }
        }

        public static func load(from defaults: UserDefaults = .standard) -> Policy {
            Policy(storage: defaults.string(forKey: SharedInputDelay.policyDefaultsKey) ?? "auto")
        }
    }

    /// `ceil((RTT/2 + jitter) / tick)`, clamped to 50–100 ms.
    public static func targetTicks(rttMilliseconds: Double) -> Int {
        let oneWay = max(0, rttMilliseconds) / 1000 / 2 + jitterMargin
        let ticks = Int(ceil(oneWay / tickDuration - 1e-12))
        return min(maximumAutoTicks, max(minimumAutoTicks, ticks))
    }

    /// The D the host should advertise: auto from RTT, or a manual 0...8.
    public static func resolvedTicks(policy: Policy, rttMilliseconds: Double) -> Int {
        switch policy {
        case .auto:
            return targetTicks(rttMilliseconds: rttMilliseconds)
        case .fixed(let ticks):
            return min(maximumManualTicks, max(0, ticks))
        }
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

    /// Next mid-race D, or `nil` when hysteresis says stay put.
    public static func stepped(from current: Int, toward target: Int) -> Int? {
        let current = max(0, current)
        guard abs(target - current) > hysteresisTicks else { return nil }
        return current + (target > current ? 1 : -1)
    }
}
