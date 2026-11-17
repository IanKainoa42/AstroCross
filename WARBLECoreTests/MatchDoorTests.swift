import Testing
@testable import WARBLECore

@Suite("Match door")
struct MatchDoorTests {
    @Test func anEmptyAutomatchWithNoSeatsExpectedIsRejected() {
        #expect(!MatchDoor.shouldConfigure(players: 0, expected: 0))
        #expect(!MatchDoor.shouldConfigure(players: 0, expected: 0, holdingForPlayers: false))
        #expect(!MatchDoor.isHoldingForPlayers(role: .automatch, outstandingInvites: false))
    }

    @Test func anInviteTableWithNoOneHereYetIsKept() {
        // Build 120: findMatch returned [] · EXPECTING 0 two seconds after
        // INVITING, and the host tore the match down before the friend joined.
        #expect(MatchDoor.isHoldingForPlayers(role: .inviter, outstandingInvites: true))
        #expect(MatchDoor.isHoldingForPlayers(role: .invitee, outstandingInvites: false))
        #expect(MatchDoor.isHoldingForPlayers(role: .automatch, outstandingInvites: true))
        #expect(MatchDoor.shouldConfigure(players: 0, expected: 0, holdingForPlayers: true))
        #expect(MatchDoor.shouldConfigure(
            players: 0,
            expected: 0,
            holdingForPlayers: MatchDoor.isHoldingForPlayers(role: .inviter, outstandingInvites: true)
        ))
    }

    @Test func aTableWithPeersOrExpectedSeatsIsKept() {
        #expect(MatchDoor.shouldConfigure(players: 1, expected: 0))
        #expect(MatchDoor.shouldConfigure(players: 0, expected: 1))
        #expect(MatchDoor.shouldConfigure(players: 2, expected: 1))
    }

    @Test func aMidRaceInviteOnAnOpenTableIsSeatedAtTheNextVote() {
        #expect(MatchDoor.seatMidRaceInviteAtNextVote(hasOpenTable: true))
        #expect(!MatchDoor.seatMidRaceInviteAtNextVote(hasOpenTable: false))
    }

    @Test func emptyMatchFoundSendsThePilotBackToTheLobby() {
        let message = ConnectionFailureReason.emptyMatchFound.userMessage
        #expect(message.lowercased().contains("empty"))
        #expect(message.lowercased().contains("lobby"))
    }
}
