import Foundation

/// Sanitizes the guest's outgoing pad window before it is packed as AC28.
///
/// Compact input encoding requires a contiguous, unique tick range. A host
/// snapshot can jump the guest clock (`tick = live`), and an app inactive
/// gap can leave the buffer empty or gapped. Build 126 threw `malformed` on
/// those windows, Game Center never saw the bytes, and guest OUT fell to
/// ack/ping traffic (~0.1 KB/s) for the rest of the race.
public enum GuestInputWindow {
    /// Last write wins per tick, then the trailing contiguous run, capped
    /// to `LinkBudget.inputWindowTicks`.
    public static func sanitized(_ values: [PlayerInput]) -> [PlayerInput] {
        guard !values.isEmpty else { return [] }
        var latest: [UInt64: PlayerInput] = [:]
        latest.reserveCapacity(values.count)
        for value in values {
            latest[value.tick] = value
        }
        let ticks = latest.keys.sorted()
        guard !ticks.isEmpty else { return [] }
        var start = ticks.count - 1
        while start > 0, ticks[start] == ticks[start - 1] &+ 1 {
            start -= 1
        }
        var run = ticks[start...].compactMap { latest[$0] }
        if run.count > LinkBudget.inputWindowTicks {
            run.removeFirst(run.count - LinkBudget.inputWindowTicks)
        }
        return run
    }

    /// A heartbeat still needs a pad when the step loop could not append
    /// (tick already at cap after a resume, or the window was cleared).
    public static func seeded(_ values: [PlayerInput], held: PlayerInput, tick: UInt64) -> [PlayerInput] {
        let window = sanitized(values)
        if !window.isEmpty { return window }
        var pad = held.quantized()
        pad.tick = tick
        return [pad]
    }

    /// 30 Hz heartbeat, an immediate button edge, a resume flush, or the
    /// first packet of a race (`lastSentAt == 0`).
    public static func shouldSend(
        now: TimeInterval,
        lastSentAt: TimeInterval,
        interval: TimeInterval = LinkBudget.inputSendInterval,
        edge: Bool,
        flush: Bool
    ) -> Bool {
        flush || edge || lastSentAt == 0 || now - lastSentAt >= interval
    }
}
