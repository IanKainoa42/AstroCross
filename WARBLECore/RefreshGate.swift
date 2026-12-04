import Foundation

/// Lets a once-a-frame refresh run once every `interval` seconds instead.
/// For things that only change with a roster or a profile (name tags, the hull
/// each pilot flies) but cost a GameKit read and a few allocations every frame.
public struct RefreshGate: Sendable {
    public var interval: TimeInterval
    private var last: TimeInterval?

    public init(interval: TimeInterval) { self.interval = interval }

    /// True on the first call, then once `interval` after each time it said so.
    public mutating func due(at now: TimeInterval) -> Bool {
        if let last, now - last < interval, now >= last { return false }
        last = now
        return true
    }

    /// The next call is due, whatever the time.
    public mutating func reset() { last = nil }
}
