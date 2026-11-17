import Testing
@testable import WARBLECore

@Suite("Match door")
struct MatchDoorTests {
    @Test func anEmptyMatchWithNoSeatsExpectedIsRejected() {
        #expect(!MatchDoor.shouldConfigure(players: 0, expected: 0))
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
