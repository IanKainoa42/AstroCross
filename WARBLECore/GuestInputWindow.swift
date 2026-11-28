import Foundation

/// Sanitizes the guest's outgoing pad window before it is packed as AC28.
///
/// Compact input encoding requires a contiguous, unique tick range. A host
/// snapshot can jump the guest clock (`tick = live`), and an app inactive
/// gap can leave the buffer empty or gapped. Build 126 threw `malformed` on
/// those windows, Game Center never saw the bytes, and guest OUT fell to
/// ack/ping traffic (~0.1 KB/s) for the rest of the race.
public enum GuestInputWindow {
    /// First few send failures are logged immediately; after that, at most
    /// one line per `failureLogInterval` so a stuck 30 Hz path cannot wash
    /// out the three-session link log.
    public static let failureLogBurst = 3
    public static let failureLogInterval: TimeInterval = 5

    /// Last write wins per tick, then the trailing contiguous run, capped
    /// to `LinkBudget.inputWindowTicks`. Does not seed or latch; used by
    /// the encoder to turn any raw window into a legal AC28 body.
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

    /// Window the guest should put on the wire: drop ticks the host has
    /// already applied and ticks past the live clock, take the trailing
    /// contiguous run, discard a stale run left behind by a clock jump,
    /// seed a held pad if nothing remains, and latch unacked fire / rope /
    /// launch-reaction from discarded ticks onto the first kept sample so
    /// a press is not lost when the trailing run is only the new clock.
    public static func prepared(
        _ values: [PlayerInput],
        held: PlayerInput,
        tick: UInt64,
        acknowledgedTick: UInt64? = nil
    ) -> [PlayerInput] {
        var latest: [UInt64: PlayerInput] = [:]
        latest.reserveCapacity(values.count)
        for value in values where value.tick <= tick {
            if let acknowledgedTick, value.tick <= acknowledgedTick { continue }
            latest[value.tick] = value
        }
        var run = trailingRun(in: latest)
        if let last = run.last, tick > last.tick, tick - last.tick > 1 {
            // The run is from the old clock; the host is already past it.
            run = []
        }
        if run.isEmpty {
            var pad = held.quantized()
            pad.tick = tick
            run = [pad]
        }
        return latchOneShots(from: values, acknowledgedTick: acknowledgedTick, onto: run)
    }

    /// A heartbeat still needs a pad when the step loop could not append
    /// (tick already at cap after a resume, or the window was cleared).
    public static func seeded(_ values: [PlayerInput], held: PlayerInput, tick: UInt64) -> [PlayerInput] {
        prepared(values, held: held, tick: tick)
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
        // 10% slack: at a 30 Hz display each frame is one interval apart,
        // and a timestamp a hair early must not halve the heartbeat to 15 Hz.
        flush || edge || lastSentAt == 0 || now - lastSentAt >= interval * heartbeatSlack
    }

    static let heartbeatSlack = 0.9

    public static func shouldLogFailure(
        count: Int,
        now: TimeInterval,
        lastLoggedAt: TimeInterval?
    ) -> Bool {
        if count <= failureLogBurst { return true }
        guard let lastLoggedAt else { return true }
        return now - lastLoggedAt >= failureLogInterval
    }

    private static func trailingRun(in latest: [UInt64: PlayerInput]) -> [PlayerInput] {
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

    /// One-shot buttons on ticks the trailing run dropped (a clock jump,
    /// or a gap) still need to reach the host. Already-acked ticks were
    /// applied and must not be replayed as a fresh press.
    private static func latchOneShots(
        from raw: [PlayerInput],
        acknowledgedTick: UInt64?,
        onto run: [PlayerInput]
    ) -> [PlayerInput] {
        guard !run.isEmpty else { return run }
        let kept = Set(run.map(\.tick))
        var fire = false
        var rope = false
        var reaction: Double?
        for pad in raw where !kept.contains(pad.tick) {
            if let acknowledgedTick, pad.tick <= acknowledgedTick { continue }
            if pad.fire { fire = true }
            if pad.rope { rope = true }
            if reaction == nil, let value = pad.launchReaction { reaction = value }
        }
        guard fire || rope || reaction != nil else { return run }
        var run = run
        if fire { run[0].fire = true }
        if rope { run[0].rope = true }
        if let reaction, run.allSatisfy({ $0.launchReaction == nil }) {
            run[0].launchReaction = reaction
        }
        return run
    }
}
