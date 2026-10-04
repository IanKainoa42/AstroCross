import Foundation

/// How long the online link waits before it gives up, in seconds. One place,
/// because each number measures a different thing and they must not drift
/// together: a handshake that stalls is a fault worth surfacing quickly, but
/// a friend who has not looked at their phone yet is not.
public enum OnlineTimeouts {
    /// Game Center never answered the sign-in request.
    public static let signInSeconds = 20
    /// A pilot connected but never said `.ready`. A real fault: say it soon.
    public static let handshakeSeconds = 30
    /// Automatch found a table but nobody connected. No invite is out, so
    /// there is nothing to keep the door open for.
    public static let connectSeconds = 45
    /// An invite is out and unanswered. The door stays open this long, so a
    /// friend who picks their phone up minutes later still lands on the grid
    /// without being asked again.
    public static let inviteWaitSeconds = 300
    /// A pilot has connected, so the grid seats with whoever is here rather
    /// than waiting on someone who may never answer.
    public static let seatWithWhoIsHereSeconds = 30
    /// A pilot said yes but the link never came up. GameKit connects an
    /// accepted invite in seconds; past this it is the network (a VPN, or
    /// Game Center holding a dead match), and waiting longer fixes nothing.
    public static let acceptedConnectSeconds = 30
}

/// What an invited pilot has said, if anything.
public enum InviteState: Equatable, Sendable {
    /// Sent, nothing back yet.
    case pending
    /// They said yes; they are on their way in.
    case accepted
    /// They said no.
    case declined
    /// Game Center stopped waiting, but the invite is still on their phone:
    /// accepting it later still works while the door is open.
    case noAnswer
    /// Game Center could not reach them right now.
    case unableToConnect
    /// The invite could not be delivered at all.
    case failedToDeliver
    /// No app, or a build that cannot race this one.
    case incompatible
    /// Withdrawn from this end.
    case cancelled

    /// A final answer: nothing more will come from this pilot without a new
    /// invite. `noAnswer` and `unableToConnect` are deliberately *not*
    /// terminal — that conflation is what used to tear the whole search down
    /// the moment one friend was slow to look at their phone.
    public var isTerminal: Bool {
        switch self {
        case .declined, .failedToDeliver, .incompatible, .cancelled: true
        case .pending, .accepted, .noAnswer, .unableToConnect: false
        }
    }

    /// Still worth holding the door open for.
    public var isWaiting: Bool {
        switch self {
        case .pending, .noAnswer, .unableToConnect: true
        case .accepted, .declined, .failedToDeliver, .incompatible, .cancelled: false
        }
    }

    /// Terse status for the invite row.
    public var label: String {
        switch self {
        case .pending: "INVITED"
        case .accepted: "ACCEPTED"
        case .declined: "DECLINED"
        case .noAnswer: "NO ANSWER YET"
        case .unableToConnect: "OFFLINE · STILL INVITED"
        case .failedToDeliver: "NOT DELIVERED"
        case .incompatible: "NEEDS THE APP"
        case .cancelled: "WITHDRAWN"
        }
    }

    /// A pilot who can still be re-asked from this end.
    public var canResend: Bool {
        switch self {
        case .declined, .noAnswer, .unableToConnect, .failedToDeliver, .cancelled: true
        case .pending, .accepted, .incompatible: false
        }
    }
}

/// One invited pilot and everything the screen needs to say about them.
public struct InviteTicket: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public private(set) var state: InviteState
    /// Uptime when the invite last went out, for the elapsed clock.
    public private(set) var sentAt: TimeInterval
    /// How many times this pilot has been asked, counting the first.
    public private(set) var sendCount: Int

    public init(id: String, name: String, state: InviteState = .pending, sentAt: TimeInterval, sendCount: Int = 1) {
        self.id = id
        self.name = name
        self.state = state
        self.sentAt = sentAt
        self.sendCount = sendCount
    }

    public mutating func answer(_ state: InviteState) {
        self.state = state
    }

    public mutating func resend(at now: TimeInterval) {
        state = .pending
        sentAt = now
        sendCount += 1
    }

    /// Whole seconds since the invite went out.
    public func elapsedSeconds(at now: TimeInterval) -> Int {
        max(0, Int(now - sentAt))
    }

    /// `JAKE · INVITED 2:14`
    public func line(at now: TimeInterval) -> String {
        let seconds = elapsedSeconds(at: now)
        guard state.isWaiting else { return "\(name.uppercased()) · \(state.label)" }
        return "\(name.uppercased()) · \(state.label) \(seconds / 60):\(String(format: "%02d", seconds % 60))"
    }
}

/// Every pilot asked to this table, and what each of them said. Replaces the
/// single `inviteNotice` slot for per-pilot state: with two friends invited,
/// one declining no longer erases the fact that the other is still thinking.
public struct InviteRoster: Equatable, Sendable {
    public private(set) var tickets: [InviteTicket] = []

    public init(tickets: [InviteTicket] = []) {
        self.tickets = tickets
    }

    public var isEmpty: Bool { tickets.isEmpty }

    /// Adds a pilot, or re-arms one already on the list.
    public mutating func invite(id: String, name: String, at now: TimeInterval) {
        if let index = tickets.firstIndex(where: { $0.id == id }) {
            tickets[index].resend(at: now)
        } else {
            tickets.append(InviteTicket(id: id, name: name, sentAt: now))
        }
    }

    public mutating func answer(id: String, with state: InviteState) {
        guard let index = tickets.firstIndex(where: { $0.id == id }) else { return }
        tickets[index].answer(state)
    }

    public mutating func remove(id: String) {
        tickets.removeAll { $0.id == id }
    }

    public mutating func removeAll() {
        tickets.removeAll()
    }

    public func ticket(id: String) -> InviteTicket? {
        tickets.first { $0.id == id }
    }

    /// Pilots still worth holding the door open for.
    public var waiting: [InviteTicket] { tickets.filter(\.state.isWaiting) }

    /// True while any invited pilot might still turn up.
    public var isAnyoneComing: Bool { !waiting.isEmpty }

    /// Pilots who will not be coming without a fresh invite. This is what the
    /// seating gate counts, so a slow friend does not hold the grid.
    public var absentCount: Int { tickets.filter(\.state.isTerminal).count }

    public var acceptedCount: Int { tickets.filter { $0.state == .accepted }.count }

    /// Nobody is coming and at least one pilot was asked: the search is over.
    public var isSpent: Bool { !tickets.isEmpty && !isAnyoneComing && acceptedCount == 0 }

    /// One line for the banner: `WAITING ON JAKE, SAM · 1:20`, and a pilot
    /// Game Center has stopped chasing says so — `JAKE (NO ANSWER YET)` —
    /// so the wait never looks the same as a fresh invite.
    public func waitingSummary(at now: TimeInterval) -> String? {
        let waiting = waiting
        guard let longest = waiting.min(by: { $0.sentAt < $1.sentAt }) else { return nil }
        let names = waiting.map { ticket in
            ticket.state == .pending
                ? ticket.name.uppercased()
                : "\(ticket.name.uppercased()) (\(ticket.state.label))"
        }.joined(separator: ", ")
        let seconds = longest.elapsedSeconds(at: now)
        return "WAITING ON \(names) · \(seconds / 60):\(String(format: "%02d", seconds % 60))"
    }

    /// Seconds left before the door closes on the longest-outstanding invite.
    /// Nil once nobody is coming.
    public func secondsUntilDoorCloses(at now: TimeInterval, limit: Int = OnlineTimeouts.inviteWaitSeconds) -> Int? {
        guard let longest = waiting.min(by: { $0.sentAt < $1.sentAt }) else { return nil }
        return max(0, limit - longest.elapsedSeconds(at: now))
    }
}
