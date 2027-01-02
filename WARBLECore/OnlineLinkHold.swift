import Foundation

/// When an online table must not start racing because the link is dead or
/// quiet. Build 245 link log: the host's link to its only guest stalled in
/// the race 6 vote ("LINK STALLED · STILL CONNECTED"), the vote ran out and
/// said GO anyway, the match then failed with Game Center error 4, and the
/// load gate gave up after 9 s and started the lights for the host alone.
public enum OnlineLinkHold: Sendable {
    /// The host's vote may end in GO only while no seated pilot's link is
    /// stalled. A stalled pilot is still listed by GameKit, so nobody else
    /// notices; starting would race without them.
    public static func lobbyMayStart(stalledSeatedPeers: Int) -> Bool {
        stalledSeatedPeers == 0
    }

    /// The host's load gate gave up on a pilot who never said `.loaded`.
    /// Starting anyway is only fair while that pilot is still connected and
    /// still sending: a pilot whose link is stalled, or who GameKit no
    /// longer lists, is not loading slowly, they are gone.
    public static func loadTimeoutMayStart(missing: [String], stalled: Set<String>, onLink: Set<String>?) -> Bool {
        for id in missing {
            if stalled.contains(id) { return false }
            if let onLink, !onLink.contains(id) { return false }
        }
        return true
    }
}

/// Whether a Game Center sign-in is news. GameKit calls the authenticate
/// handler again on its own (every return to the foreground, and after a
/// match ends), and each call reloaded the invitees and rematch opponents
/// (build 245: "SIGNED IN" seven times in a minute in the menus). Only a
/// different player, or the first sign-in since signing out, is a change.
public struct SignInChange: Sendable, Equatable {
    public private(set) var signedInPlayerID: String?

    public init() {}

    /// Records a sign-in by `playerID`; true when it differs from the last.
    public mutating func noteSignedIn(playerID: String) -> Bool {
        defer { signedInPlayerID = playerID }
        return signedInPlayerID != playerID
    }

    public mutating func noteSignedOut() {
        signedInPlayerID = nil
    }
}
