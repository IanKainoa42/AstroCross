import Testing
@testable import WARBLECore

@Suite("Invite roster") struct InviteRosterTests {
    // MARK: - The conflation that used to tear the search down

    @Test func noAnswerIsNotTerminal() {
        // A friend who has not looked at their phone is still coming.
        #expect(!InviteState.noAnswer.isTerminal)
        #expect(InviteState.noAnswer.isWaiting)
        #expect(!InviteState.unableToConnect.isTerminal)
        #expect(InviteState.unableToConnect.isWaiting)
    }

    @Test func declineIsTerminal() {
        #expect(InviteState.declined.isTerminal)
        #expect(!InviteState.declined.isWaiting)
        #expect(InviteState.incompatible.isTerminal)
        #expect(InviteState.failedToDeliver.isTerminal)
        #expect(InviteState.cancelled.isTerminal)
    }

    @Test func oneNoAnswerKeepsTheDoorOpen() {
        var roster = InviteRoster()
        roster.invite(id: "jake", name: "Jake", at: 0)
        roster.answer(id: "jake", with: .noAnswer)
        #expect(roster.isAnyoneComing)
        #expect(!roster.isSpent)
        #expect(roster.absentCount == 0)
    }

    @Test func everyoneDecliningSpendsTheSearch() {
        var roster = InviteRoster()
        roster.invite(id: "jake", name: "Jake", at: 0)
        roster.invite(id: "sam", name: "Sam", at: 0)
        roster.answer(id: "jake", with: .declined)
        #expect(!roster.isSpent, "One decline while the other is still thinking is not the end")
        roster.answer(id: "sam", with: .declined)
        #expect(roster.isSpent)
        #expect(roster.absentCount == 2)
    }

    @Test func anAcceptKeepsTheSearchAliveEvenWithADecline() {
        var roster = InviteRoster()
        roster.invite(id: "jake", name: "Jake", at: 0)
        roster.invite(id: "sam", name: "Sam", at: 0)
        roster.answer(id: "jake", with: .accepted)
        roster.answer(id: "sam", with: .declined)
        #expect(!roster.isSpent)
        #expect(roster.acceptedCount == 1)
    }

    // MARK: - Seating

    @Test func absentCountCountsOnlyPilotsWhoWillNotCome() {
        var roster = InviteRoster()
        roster.invite(id: "jake", name: "Jake", at: 0)
        roster.invite(id: "sam", name: "Sam", at: 0)
        roster.invite(id: "kim", name: "Kim", at: 0)
        roster.answer(id: "jake", with: .declined)
        roster.answer(id: "sam", with: .noAnswer)
        roster.answer(id: "kim", with: .accepted)
        #expect(roster.absentCount == 1)
    }

    // MARK: - Per-pilot state survives another pilot's answer

    @Test func oneAnswerDoesNotEraseAnother() {
        var roster = InviteRoster()
        roster.invite(id: "jake", name: "Jake", at: 0)
        roster.invite(id: "sam", name: "Sam", at: 0)
        roster.answer(id: "sam", with: .declined)
        #expect(roster.ticket(id: "jake")?.state == .pending)
        #expect(roster.ticket(id: "sam")?.state == .declined)
    }

    @Test func answeringAnUnknownPilotIsIgnored() {
        var roster = InviteRoster()
        roster.invite(id: "jake", name: "Jake", at: 0)
        roster.answer(id: "ghost", with: .declined)
        #expect(roster.tickets.count == 1)
        #expect(roster.ticket(id: "jake")?.state == .pending)
    }

    // MARK: - Resending

    @Test func resendingRearmsTheSamePilotWithoutDuplicating() {
        var roster = InviteRoster()
        roster.invite(id: "jake", name: "Jake", at: 0)
        roster.answer(id: "jake", with: .declined)
        roster.invite(id: "jake", name: "Jake", at: 90)
        #expect(roster.tickets.count == 1)
        let ticket = try! #require(roster.ticket(id: "jake"))
        #expect(ticket.state == .pending)
        #expect(ticket.sendCount == 2)
        #expect(ticket.elapsedSeconds(at: 90) == 0)
    }

    @Test func onlySomeStatesCanBeResent() {
        #expect(InviteState.declined.canResend)
        #expect(InviteState.noAnswer.canResend)
        #expect(InviteState.cancelled.canResend)
        #expect(!InviteState.pending.canResend, "Already out; asking again would just spam them")
        #expect(!InviteState.accepted.canResend)
        #expect(!InviteState.incompatible.canResend, "They have no app to accept with")
    }

    // MARK: - What the screen says

    @Test func waitingRowShowsAnElapsedClock() {
        var roster = InviteRoster()
        roster.invite(id: "jake", name: "Jake", at: 0)
        let ticket = try! #require(roster.ticket(id: "jake"))
        #expect(ticket.line(at: 134) == "JAKE · INVITED 2:14")
    }

    @Test func answeredRowDropsTheClock() {
        var roster = InviteRoster()
        roster.invite(id: "jake", name: "Jake", at: 0)
        roster.answer(id: "jake", with: .declined)
        let ticket = try! #require(roster.ticket(id: "jake"))
        #expect(ticket.line(at: 134) == "JAKE · DECLINED")
    }

    @Test func summaryNamesEveryonePendingAndClocksTheOldest() {
        var roster = InviteRoster()
        roster.invite(id: "jake", name: "Jake", at: 0)
        roster.invite(id: "sam", name: "Sam", at: 40)
        let summary = try! #require(roster.waitingSummary(at: 65))
        #expect(summary.contains("JAKE"))
        #expect(summary.contains("SAM"))
        #expect(summary.hasSuffix("1:05"), "Clocks the longest-outstanding invite, got \(summary)")
    }

    @Test func summaryGoesQuietOnceNobodyIsComing() {
        var roster = InviteRoster()
        roster.invite(id: "jake", name: "Jake", at: 0)
        roster.answer(id: "jake", with: .declined)
        #expect(roster.waitingSummary(at: 10) == nil)
        #expect(roster.secondsUntilDoorCloses(at: 10) == nil)
    }

    @Test func doorCountsDownAndStopsAtZero() {
        var roster = InviteRoster()
        roster.invite(id: "jake", name: "Jake", at: 0)
        #expect(roster.secondsUntilDoorCloses(at: 60, limit: 300) == 240)
        #expect(roster.secondsUntilDoorCloses(at: 900, limit: 300) == 0)
    }

    @Test func aNoAnswerPilotStillHoldsTheDoorOpen() {
        var roster = InviteRoster()
        roster.invite(id: "jake", name: "Jake", at: 0)
        roster.answer(id: "jake", with: .noAnswer)
        #expect(roster.secondsUntilDoorCloses(at: 60, limit: 300) == 240)
        #expect(roster.waitingSummary(at: 60)?.contains("NO ANSWER YET") == true)
    }

    // MARK: - Withdrawing

    @Test func cancellingOnePilotLeavesTheOthersWaiting() {
        var roster = InviteRoster()
        roster.invite(id: "jake", name: "Jake", at: 0)
        roster.invite(id: "sam", name: "Sam", at: 0)
        roster.answer(id: "jake", with: .cancelled)
        #expect(roster.isAnyoneComing)
        #expect(roster.waiting.map(\.id) == ["sam"])
    }

    // MARK: - Timeouts

    @Test func theDoorOutlivesEveryOtherWait() {
        // The whole point: a friend gets minutes, a stalled handshake seconds.
        #expect(OnlineTimeouts.inviteWaitSeconds > OnlineTimeouts.connectSeconds)
        #expect(OnlineTimeouts.connectSeconds > OnlineTimeouts.handshakeSeconds)
        #expect(OnlineTimeouts.seatWithWhoIsHereSeconds < OnlineTimeouts.connectSeconds)
    }
}
