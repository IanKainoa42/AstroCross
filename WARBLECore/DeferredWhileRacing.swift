import Foundation

/// Holds the newest of a stream of events while a race is running and hands
/// it over once the race is not. For callbacks the app cannot stop (Game
/// Center re-calls its sign-in handler whenever it likes) whose handling
/// touches GameKit, the log and the UI: any of that on the main thread
/// mid-race is a dropped frame (build 134: a 244 ms hitch one second after
/// `SIGNED IN` during a race). Only the latest matters, so the rest are
/// counted, not kept.
public struct DeferredWhileRacing<Event> {
    private var pending: Event?
    public private(set) var deferredCount = 0

    public init() {}

    public var hasPending: Bool { pending != nil }

    /// The event if it can be handled now; nil if it was held for later.
    public mutating func offer(_ event: Event, raceActive: Bool) -> Event? {
        guard raceActive else { return event }
        pending = event
        deferredCount += 1
        return nil
    }

    /// The newest held event and how many were held, once; empties the hold.
    public mutating func takePending() -> (event: Event, count: Int)? {
        defer { pending = nil; deferredCount = 0 }
        guard let pending else { return nil }
        return (pending, deferredCount)
    }
}
