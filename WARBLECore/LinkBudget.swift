import Foundation

/// Shared on-wire cadence and the 16 KB/s per-direction ceiling the link
/// meter treats as the budget. A 120 Hz display used to send one guest
/// input every frame (~31 KB/s on build 123); snapshots at 30 Hz plus a
/// ten-car field's wear and strike events pushed the host the other way
/// to ~28 KB/s. These rates are what the budget tests lock in.
public enum LinkBudget {
    /// WearBudget's refill rate, and the per-direction ceiling for racing
    /// traffic (inputs one way, snapshots and wear the other).
    public static let bytesPerSecond = 16_384
    /// Guest pads go out at this rate, not at the display rate.
    public static let inputSendHz = 60.0
    public static var inputSendInterval: TimeInterval { 1.0 / inputSendHz }
    /// Physics is 120 Hz; a snapshot every seven ticks is about 17 Hz.
    public static let snapshotEveryTicks: UInt64 = 7
    public static let railInterval: TimeInterval = 0.5
    public static let rutInterval: TimeInterval = 1.0
    /// Cosmetic hits (scrapes, glances) batch to this interval on the
    /// unreliable channel. Laps, wrecks and the flag stay reliable.
    public static let cosmeticEventInterval: TimeInterval = 0.25
}
