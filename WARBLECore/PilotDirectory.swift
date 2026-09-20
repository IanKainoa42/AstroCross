import Foundation
import Observation

/// Where a pilot in the invite list came from, which is the whole reason the
/// list fills up with strangers: Game Center's "recent players" is everyone
/// the account has played *any* game with, not everyone who has raced here.
public enum PilotGroup: Int, CaseIterable, Comparable, Sendable {
    /// Has actually been on an AstroCross grid with this player.
    case raced
    /// A Game Center friend who has not raced here yet.
    case friend
    /// Game Center handed them over as a recent player of some other game.
    case elsewhere

    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }

    public var heading: String {
        switch self {
        case .raced: "RACED IN ASTROCROSS"
        case .friend: "GAME CENTER FRIENDS"
        case .elsewhere: "PLAYED OTHER GAMES"
        }
    }
}

/// One row of the invite list, with `GKPlayer` left in the app layer.
public struct PilotCandidate: Equatable, Sendable, Identifiable {
    public let id: String
    public let name: String
    public let isFriend: Bool
    public let lastRacedAt: Date?

    public init(id: String, name: String, isFriend: Bool, lastRacedAt: Date? = nil) {
        self.id = id
        self.name = name
        self.isFriend = isFriend
        self.lastRacedAt = lastRacedAt
    }

    public var group: PilotGroup {
        if lastRacedAt != nil { return .raced }
        return isFriend ? .friend : .elsewhere
    }
}

/// Who has actually raced here, and who Ian never wants to see offered again.
///
/// Game Center owns its recent-players list — nothing here can delete anyone
/// from it, and it hands the same strangers back on the next launch. Hiding is
/// therefore a filter this device keeps, applied on every load.
@Observable
@MainActor
public final class PilotDirectory {
    public static let shared = PilotDirectory()

    private let racedKey = "AstroCross.RacedPilots"
    private let hiddenKey = "AstroCross.HiddenPilots"
    @ObservationIgnored private let defaults: UserDefaults

    /// `gamePlayerID` → when they were last on a grid here.
    public private(set) var raced: [String: Date] = [:]
    public private(set) var hidden: Set<String> = []

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let stored = defaults.dictionary(forKey: racedKey) as? [String: Double] {
            raced = stored.mapValues(Date.init(timeIntervalSince1970:))
        }
        hidden = Set(defaults.stringArray(forKey: hiddenKey) ?? [])
    }

    /// Called when a pilot is actually on the link, not when a match merely
    /// forms: a table that collapses before anyone connects has raced nobody.
    public func recordRaced(id: String, at date: Date = Date()) {
        guard !id.isEmpty else { return }
        raced[id] = date
        defaults.set(raced.mapValues(\.timeIntervalSince1970), forKey: racedKey)
    }

    /// Takes one pilot off the list for good. A hidden pilot who later turns
    /// up on a grid is welcome back — racing someone is a clearer answer than
    /// a tap months ago.
    public func hide(_ id: String) {
        guard hidden.insert(id).inserted else { return }
        defaults.set(Array(hidden), forKey: hiddenKey)
    }

    public func unhide(_ id: String) {
        guard hidden.remove(id) != nil else { return }
        defaults.set(Array(hidden), forKey: hiddenKey)
    }

    public func isHidden(_ id: String) -> Bool { hidden.contains(id) }

    /// The invite list as it should read: nobody hidden, everyone who has
    /// raced here first and most recent of those at the top, then friends,
    /// then whoever Game Center threw in from another game.
    public func listing(for candidates: [PilotCandidate]) -> [PilotCandidate] {
        PilotDirectory.ordered(
            candidates.map {
                PilotCandidate(id: $0.id, name: $0.name, isFriend: $0.isFriend, lastRacedAt: raced[$0.id])
            },
            hiding: hidden
        )
    }

    /// Pure, so the ordering is a test rather than something to eyeball on a
    /// phone with two Game Center accounts.
    public static func ordered(_ candidates: [PilotCandidate], hiding hidden: Set<String> = []) -> [PilotCandidate] {
        candidates
            .filter { !hidden.contains($0.id) }
            .sorted { lhs, rhs in
                if lhs.group != rhs.group { return lhs.group < rhs.group }
                if let left = lhs.lastRacedAt, let right = rhs.lastRacedAt, left != right {
                    return left > right
                }
                return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
            }
    }
}
