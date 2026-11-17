import Foundation

/// Walks a one-time setup (track chunks, a wire backlog) a few units a
/// frame so a long job cannot stall the display link.
///
/// The GO hitch on build 119 was the first `TrackScene.build()` after the
/// 0.3 s layout-quiet window: every chunk was drawn inside one
/// `pushSceneSnapshot` / `render` call and showed up as 150–280 ms WORK.
public struct IncrementalBuild: Equatable, Sendable {
    /// Chunks (or other units) taken in one turn when the caller does not
    /// pass a tighter limit.
    public static let defaultLimit = 4

    public private(set) var prepared = false
    public private(set) var nextIndex = 0
    public private(set) var total = 0

    public var isComplete: Bool { prepared && nextIndex >= total }

    public init() {}

    public mutating func prepare(total: Int) {
        prepared = true
        nextIndex = 0
        self.total = max(0, total)
    }

    public mutating func reset() {
        self = IncrementalBuild()
    }

    /// The next indices to process, at most `limit`. An empty range means
    /// nothing is pending (not prepared, already complete, or a non-positive
    /// limit).
    public mutating func take(_ limit: Int = defaultLimit) -> Range<Int> {
        guard prepared, nextIndex < total, limit > 0 else {
            return nextIndex ..< nextIndex
        }
        let end = min(nextIndex + limit, total)
        let slice = nextIndex ..< end
        nextIndex = end
        return slice
    }

    /// How many full turns `take(limit:)` needs to finish `total` units.
    public static func framesToFinish(total: Int, limit: Int = defaultLimit) -> Int {
        guard total > 0, limit > 0 else { return 0 }
        return (total + limit - 1) / limit
    }
}
