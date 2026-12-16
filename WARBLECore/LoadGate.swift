import Foundation

/// The online start waits for the whole track on every board (Ian,
/// 2026-12-16: "I don't know why we would ever start the race before the
/// entire map is loaded for everybody"). Each guest says `.loaded(race:)` once its
/// track has painted in; the host holds tick 0 (dark staging, no lights)
/// until it has painted too and every seated pilot has said so, or until
/// `timeoutSeconds` has gone by. The lights then run in real time with the
/// usual random hold. Solo never uses it.
public struct LoadGate: Sendable, Equatable {
    /// How long the host waits on a board that never says it is loaded.
    public static let timeoutSeconds: TimeInterval = 9

    public enum Release: Sendable, Equatable {
        /// The host is painted and every pilot it waited on has said so.
        case allLoaded(seconds: TimeInterval)
        /// Gave up waiting: who never said so, and whether the host itself
        /// had painted.
        case timedOut(missing: [String], hostPainted: Bool, seconds: TimeInterval)
    }

    public let startedAt: TimeInterval
    public let timeout: TimeInterval
    public private(set) var release: Release?

    public init(startedAt: TimeInterval, timeout: TimeInterval = LoadGate.timeoutSeconds) {
        self.startedAt = startedAt
        self.timeout = timeout
    }

    /// The lights may go.
    public var isOpen: Bool { release != nil }

    /// One look a frame. `waitingOn` is every seated, still-flying pilot other
    /// than the host (a pilot who drops leaves it, so nobody waits on a bot);
    /// `loaded` is who has said `.loaded`. Returns the release on the look that
    /// opens the gate, nil otherwise (and on every look after).
    public mutating func check(now: TimeInterval, hostPainted: Bool, waitingOn: Set<String>, loaded: Set<String>) -> Release? {
        guard release == nil else { return nil }
        let seconds = max(0, now - startedAt)
        let missing = waitingOn.subtracting(loaded)
        if hostPainted, missing.isEmpty {
            release = .allLoaded(seconds: seconds)
        } else if seconds >= timeout {
            release = .timedOut(missing: missing.sorted(), hostPainted: hostPainted, seconds: seconds)
        }
        return release
    }
}

/// A guest's `.loaded` reports: the first a frame after its track has painted
/// (so it has been drawn), then about once a second until the lights start,
/// since a reliable send can still land before the host's race is up.
public struct LoadedReport: Sendable, Equatable {
    public static let repeatSeconds: TimeInterval = 1
    public private(set) var paintedAt: TimeInterval?
    public private(set) var lastSentAt: TimeInterval?
    public private(set) var sent = 0

    public init() {}

    /// Once a frame. True when `.loaded` should go out now.
    public mutating func due(now: TimeInterval, painted: Bool, lightsStarted: Bool) -> Bool {
        guard painted, !lightsStarted else { return false }
        guard paintedAt != nil else {
            paintedAt = now
            return false
        }
        if let lastSentAt, now - lastSentAt < Self.repeatSeconds { return false }
        lastSentAt = now
        sent += 1
        return true
    }
}

/// When the race scene shows its track, ships and effects.
public enum TrackReveal {
    /// While the loading cover is up, aim to queue the initial track in
    /// 120 frames even on long courses. Bound the work per frame and keep
    /// the smaller redraw budget during play.
    public static func paintBudget(initialLayers: Int, coverUp: Bool) -> Int {
        guard coverUp else { return 3 }
        return min(18, max(3, (initialLayers + 119) / 120))
    }

    /// Hide the layers as a build begins: a race's first build always,
    /// whatever the phase (a scene built after the green used to show ships
    /// and smoke over a blank track), and any rebuild during the lights.
    public static func hidesOnBuild(firstBuildOfRace: Bool, countdown: Bool) -> Bool {
        firstBuildOfRace || countdown
    }

    /// Show them again: only once every chunk has painted, and never under
    /// the online loading cover.
    public static func reveals(hidden: Bool, paintReady: Bool, coverUp: Bool) -> Bool {
        hidden && paintReady && !coverUp
    }

    /// The online loading cover stays up until the start has been called
    /// (the host's gate opened, or a guest saw the host's clock run) and this
    /// board's own track has painted.
    public static func coverUp(online: Bool, started: Bool, paintReady: Bool) -> Bool {
        online && !(started && paintReady)
    }
}
