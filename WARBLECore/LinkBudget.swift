import Foundation

/// Shared on-wire cadence and the 16 KB/s per-direction ceiling the link
/// meter treats as the budget. A 120 Hz display used to send one guest
/// input every frame (~31 KB/s on build 123), then 60 Hz plist pads at
/// ~14.6 KB/s (builds 124-125); snapshots at 30 Hz plus a
/// ten-car field's wear and strike events pushed the host the other way
/// to ~28 KB/s. Online races now fill to eight cars and never put
/// cosmetic VFX on the wire. These rates are what the budget tests lock in.
public enum LinkBudget {
    /// WearBudget's refill rate, and the per-direction ceiling for racing
    /// traffic (inputs one way, snapshots and wear the other).
    public static let bytesPerSecond = 16_384
    /// Heartbeat rate for compact input packets. Pads themselves are
    /// sampled every physics tick (120 Hz) and a window of them rides
    /// in each packet, so a missed packet is repaired by the next one.
    public static let inputSendHz = 30.0
    public static var inputSendInterval: TimeInterval { 1.0 / inputSendHz }
    /// 200 ms at 120 Hz — more than a 10% loss streak at the heartbeat
    /// rate, and enough slack that a fire press is still in the next packet.
    public static let inputWindowTicks = 24
    /// Physics is 120 Hz; a snapshot every four ticks is 30 Hz. Builds
    /// 124-127 sent every seven ticks (~17 Hz) because a delta was an
    /// LZFSE'd binary plist (~452 B for eight cars, 17.2 KB/s at 30 Hz).
    /// Wire v68 packs deltas as varints (~221 B), so 30 Hz is back at
    /// ~11.0 KB/s for an eight-car host -- what 17 Hz used to cost.
    public static let snapshotEveryTicks: UInt64 = 4
    public static var snapshotHz: Double { 120.0 / Double(snapshotEveryTicks) }
    public static let railInterval: TimeInterval = 0.5
    public static let rutInterval: TimeInterval = 1.0
}
