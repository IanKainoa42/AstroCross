import Foundation

/// Every reason an online connection can fail, mapped to user-facing copy.
/// Keep this in WARBLECore (GameKit-free) so the failure → message mapping
/// is unit-testable without a simulator.
///
/// ## Adding a new failure reason
/// 1. Add a case to this enum with any associated data needed.
/// 2. Add a `userMessage` case that returns actionable copy.
/// 3. Add a test in `ConnectionFailureTests` verifying the copy.
/// 4. Use the new reason in `OnlineMatchCoordinator` or `GameCenter`.
public enum ConnectionFailureReason: Equatable, Sendable {
    // MARK: - Authentication

    /// Not signed into Game Center; must sign in first.
    case notSignedIn
    /// Authentication failed with an underlying reason.
    case authFailed(detail: String)
    /// Game Center did not respond to an authentication request.
    case authTimeout
    /// Screen Time or parental controls block multiplayer.
    case multiplayerRestricted

    // MARK: - Matchmaking

    /// The player cancelled the search or invite.
    case cancelledByUser
    /// Game Center's matchmaking service is unavailable.
    case matchmakingUnavailable
    /// `findMatch` returned a table with no peers and no seats still expected.
    case emptyMatchFound
    /// The connection to Game Center timed out.
    case connectionTimeout
    /// A communication failure with Game Center.
    case communicationFailure(detail: String?)
    /// Invitations are disabled in the player's Game Center settings.
    case invitationsDisabled
    /// Already in a match; must leave it first.
    case alreadyInMatch

    // MARK: - Invite responses

    /// The invited player declined.
    case inviteDeclined(name: String)
    /// The invitation could not be delivered.
    case inviteDeliveryFailed(name: String)
    /// The invited player does not have the app or has an incompatible version.
    case inviteIncompatible(name: String)
    /// Could not connect to the invited player.
    case inviteUnableToConnect(name: String)
    /// The invited player did not respond.
    case inviteNoAnswer(name: String)
    /// All invited players declined or failed to respond.
    case allInvitesDeclined(lastName: String)
    /// The invite stayed open its full window and nobody came.
    case inviteWindowClosed(names: String)
    /// Every invited pilot said no. Not the same as nobody answering.
    case everyoneDeclined(names: String)

    // MARK: - Wire protocol

    /// Peer is on a different wire protocol version.
    case wireMismatch(peerName: String, peerVersion: UInt16, localVersion: UInt16)
    /// Packet from peer could not be decoded.
    case wireUnreadable(peerName: String)

    // MARK: - Handshake

    /// Timed out waiting for a pilot to connect after matchmaking.
    case connectTimeout
    /// The invite was accepted but the two phones never connected.
    case acceptedNeverConnected(name: String)
    /// Timed out waiting for a peer to complete the handshake.
    case handshakeTimeout
    /// A peer disconnected before the race started.
    case peerLeftBeforeStart(name: String)

    // MARK: - During race

    /// The host left the match; the race is over for guests.
    case hostLeft(name: String)
    /// The host's grid and this guest's disagree.
    case gridMismatch
    /// The host picked a track this guest doesn't have.
    case unknownTrack(hostName: String, trackID: String)
    /// Failed to send data on the network.
    case sendFailed(detail: String)
    /// Everyone else left; now racing bots.
    case everyoneLeft

    // MARK: - General

    /// The match ended unexpectedly.
    case matchEnded(detail: String?)
    /// Could not open the Game Center picker UI.
    case pickerUnavailable
    /// Could not open the invitation.
    case inviteOpenFailed
    /// An unexpected Game Center error.
    case gameCenterError(code: Int, detail: String)
}

// MARK: - User-facing messages

public extension ConnectionFailureReason {
    /// Human-readable message for the player, always actionable where possible.
    var userMessage: String {
        switch self {
        // Auth
        case .notSignedIn:
            return "Sign in to Game Center to race online"
        case let .authFailed(detail):
            return "Game Center unavailable · \(detail)"
        case .authTimeout:
            return "Game Center did not respond · try again"
        case .multiplayerRestricted:
            return "Multiplayer is restricted by Screen Time settings"

        // Matchmaking
        case .cancelledByUser:
            return "Search cancelled"
        case .matchmakingUnavailable:
            return "Game Center matchmaking unavailable · try again later"
        case .emptyMatchFound:
            return "Match was empty · back to the lobby · try again"
        case .connectionTimeout:
            return "Connection timed out · check your internet"
        case let .communicationFailure(detail):
            if let detail {
                return "Game Center error · \(detail)"
            }
            return "Game Center communication failed · try again"
        case .invitationsDisabled:
            return "Enable invitations in your Game Center settings"
        case .alreadyInMatch:
            return "Already in a match · leave it first"

        // Invite responses
        case let .inviteDeclined(name):
            return "\(name) declined the invitation"
        case let .inviteDeliveryFailed(name):
            return "Couldn't deliver invitation to \(name)"
        case let .inviteIncompatible(name):
            return "\(name) needs to install or update AstroCross"
        case let .inviteUnableToConnect(name):
            return "Couldn't connect to \(name) · they may be offline"
        case let .inviteNoAnswer(name):
            return "\(name) didn't respond · try again later"
        case let .allInvitesDeclined(lastName):
            return "\(lastName) declined · no one to race"
        case let .inviteWindowClosed(names):
            return "\(names) never joined · invite again when they're ready"
        case let .everyoneDeclined(names):
            return "\(names) declined · invite someone else"

        // Wire protocol
        case let .wireMismatch(peerName, peerVersion, localVersion):
            if peerVersion > localVersion {
                return "\(peerName) has a newer version · update AstroCross"
            } else {
                return "\(peerName) needs to update AstroCross"
            }
        case let .wireUnreadable(peerName):
            return "Can't read \(peerName)'s data · both update AstroCross"

        // Handshake
        case .connectTimeout:
            return "Pilot never connected · try again"
        case let .acceptedNeverConnected(name):
            return "Accepted, but couldn't connect to \(name) · turn off any VPN, restart both phones, try again"
        case .handshakeTimeout:
            return "Pilot never answered · try again"
        case let .peerLeftBeforeStart(name):
            return "\(name) left before the race started"

        // During race
        case let .hostLeft(name):
            return "\(name) left · race over"
        case .gridMismatch:
            return "Grid mismatch · both update AstroCross"
        case let .unknownTrack(hostName, _):
            return "\(hostName) picked a track you don't have · both update AstroCross"
        case let .sendFailed(detail):
            return "Network send failed · \(detail)"
        case .everyoneLeft:
            return "Everyone left · racing bots"

        // General
        case let .matchEnded(detail):
            if let detail {
                return "Match ended · \(detail)"
            }
            return "Match ended unexpectedly"
        case .pickerUnavailable:
            return "Couldn't open Game Center picker"
        case .inviteOpenFailed:
            return "Couldn't open the invitation"
        case let .gameCenterError(code, detail):
            return "Game Center error \(code) · \(detail)"
        }
    }

    /// Short status label for the UI (uppercased, terse).
    var statusLabel: String {
        userMessage.uppercased()
    }
}

// MARK: - Invite notice messages (transient, not failures)

public enum InviteNotice: Equatable, Sendable {
    case signingIn
    case joining(hostName: String)
    /// Accepted; waiting for the link to the other phone to come up.
    case connecting(name: String)
    case accepted(name: String)
    case declined(name: String)
    case failedToDeliver(name: String)
    case incompatible(name: String)
    case unableToConnect(name: String)
    case noAnswer(name: String)
    /// A pilot on another build. `theyNeedUpdate` when theirs is the older
    /// one; otherwise this phone is behind.
    case wireMismatch(name: String, theyNeedUpdate: Bool)
    case unreadablePacket(name: String)
    case pilotDropped(name: String)
    case pilotBack(name: String)
    case inviteWhileRacing(name: String)
    case alreadyInMatch
    /// Apple's invite picker went away without GameKit saying why — no
    /// friend picked, no cancel. Nothing was sent.
    case pickerClosed
    /// The invite is out and the table is holding a seat for them.
    case inviteSent(name: String)
    /// Asked again, from this end.
    case inviteResent(name: String)
    /// Withdrawn from this end.
    case inviteWithdrawn(name: String)
    /// A pilot took a late invite and is joining now.
    case pilotJoining(name: String)
    /// Game Center refused to carry the invite.
    case inviteSendFailed(name: String, detail: String)
    /// The host's garage track is a custom, which stays solo. `racing` is the
    /// built-in flown instead, once the lights go with no vote.
    case soloTrack(name: String, racing: String?)
    /// Joined a table mid-race: the host seats them at the next vote.
    case joinsNextRace(hostName: String)
    /// A pilot came onto a table already racing.
    case pilotSeatedLate(name: String, nextRace: Bool)
    /// Every seat on the table is flown by a pilot.
    case tableFull(name: String)
    /// Asked a racing pilot to be let in; they pull this phone in.
    case askedToJoin(name: String)
    /// The racing pilot's board turned the JOIN ask down (full grid, or by hand).
    case joinRefused(name: String)
    /// The JOIN ask ran out with no live invite arriving.
    case joinUnanswered(name: String)
    /// A late arrival never finished shaking hands; their car is a bot.
    case lateJoinFailed(name: String)

    public var message: String {
        switch self {
        case .signingIn:
            return "SIGNING IN TO GAME CENTER…"
        case let .joining(hostName):
            return "JOINING \(hostName.uppercased())"
        case let .connecting(name):
            return "CONNECTING TO \(name.uppercased())…"
        case let .accepted(name):
            return "\(name.uppercased()) · ACCEPTED"
        case let .declined(name):
            return "\(name.uppercased()) · DECLINED"
        case let .failedToDeliver(name):
            return "\(name.uppercased()) · FAILED TO DELIVER"
        case let .incompatible(name):
            return "\(name.uppercased()) · NEEDS TO UPDATE"
        case let .unableToConnect(name):
            return "\(name.uppercased()) · COULDN'T CONNECT"
        case let .noAnswer(name):
            return "\(name.uppercased()) · NO ANSWER"
        case let .wireMismatch(name, theyNeedUpdate):
            return theyNeedUpdate
                ? "\(name.uppercased()) NEEDS THE UPDATE · CAN'T JOIN"
                : "\(name.uppercased()) HAS A NEWER BUILD · UPDATE ASTROCROSS"
        case let .unreadablePacket(name):
            return "CAN'T READ \(name.uppercased()) · UPDATE BOTH"
        case let .pilotDropped(name):
            return "\(name.uppercased()) DROPPED · BOT FLYING"
        case let .pilotBack(name):
            return "\(name.uppercased()) IS BACK"
        case let .inviteWhileRacing(name):
            return "\(name.uppercased()) INVITED YOU · LEAVE THIS RACE FIRST"
        case .alreadyInMatch:
            return "ALREADY IN A MATCH · CANCEL IT FIRST"
        case .pickerClosed:
            return "INVITE CLOSED · NOBODY ASKED · TRY AGAIN"
        case let .inviteSent(name):
            return "INVITE SENT TO \(name.uppercased()) · SEAT HELD"
        case let .inviteResent(name):
            return "ASKED \(name.uppercased()) AGAIN"
        case let .inviteWithdrawn(name):
            return "WITHDREW \(name.uppercased())'S INVITE"
        case let .pilotJoining(name):
            return "\(name.uppercased()) IS JOINING"
        case let .inviteSendFailed(name, detail):
            return "COULDN'T INVITE \(name.uppercased()) · \(detail.uppercased())"
        case let .soloTrack(name, racing):
            return "\(name.uppercased()) IS SOLO ONLY · " + (racing.map { "RACING \($0.uppercased())" } ?? "VOTE A TRACK")
        case let .joinsNextRace(hostName):
            return "\(hostName.uppercased())'S RACE IS ON · YOU'RE IN AT THE NEXT VOTE"
        case let .pilotSeatedLate(name, nextRace):
            return nextRace ? "\(name.uppercased()) JOINS AT THE NEXT VOTE" : "\(name.uppercased()) JOINED"
        case let .tableFull(name):
            return "TABLE FULL · \(name.uppercased()) CAN'T BE SEATED"
        case let .askedToJoin(name):
            return "ASKED \(name.uppercased()) TO LET YOU IN · WATCH FOR THE GAME CENTER INVITE"
        case let .joinRefused(name):
            return "\(name.uppercased()) DIDN'T LET YOU IN · TABLE FULL OR DECLINED"
        case let .joinUnanswered(name):
            return "\(name.uppercased()) DIDN'T PULL YOU IN · ASK AGAIN"
        case let .lateJoinFailed(name):
            return "\(name.uppercased()) COULDN'T JOIN · BOT FLYING"
        }
    }
}
