import Testing
@testable import WARBLECore

@Suite("Connection failure reasons") struct ConnectionFailureTests {
    // MARK: - Authentication

    @Test func notSignedInGivesActionableMessage() {
        let reason = ConnectionFailureReason.notSignedIn
        #expect(reason.userMessage.contains("Sign in"))
        #expect(reason.userMessage.contains("Game Center"))
    }

    @Test func authFailedIncludesDetail() {
        let reason = ConnectionFailureReason.authFailed(detail: "Network unavailable")
        #expect(reason.userMessage.contains("Network unavailable"))
        #expect(reason.userMessage.contains("Game Center"))
    }

    @Test func multiplayerRestrictedMentionsScreenTime() {
        let reason = ConnectionFailureReason.multiplayerRestricted
        #expect(reason.userMessage.contains("Screen Time"))
    }

    // MARK: - Invites that outlive the search

    @Test func inviteWindowClosedSaysTheyCanBeAskedAgain() {
        let reason = ConnectionFailureReason.inviteWindowClosed(names: "Jake, Sam")
        #expect(reason.userMessage.contains("Jake, Sam"))
        #expect(reason.userMessage.contains("again"))
    }

    @Test func everyoneDeclinedReadsDifferentlyFromNobodyAnswering() {
        let declined = ConnectionFailureReason.everyoneDeclined(names: "Jake")
        let unanswered = ConnectionFailureReason.inviteWindowClosed(names: "Jake")
        #expect(declined.userMessage.contains("declined"))
        #expect(!unanswered.userMessage.contains("declined"))
        #expect(declined != unanswered)
    }

    // MARK: - Invite notices for the new, visible actions

    @Test func everyInviteActionSaysSomething() {
        let notices: [InviteNotice] = [
            .inviteSent(name: "Jake"),
            .inviteResent(name: "Jake"),
            .inviteWithdrawn(name: "Jake"),
            .pilotJoining(name: "Jake"),
            .inviteSendFailed(name: "Jake", detail: "GK2 comms"),
            .joinsNextRace(hostName: "Jake"),
            .pilotSeatedLate(name: "Jake", nextRace: true),
            .pilotSeatedLate(name: "Jake", nextRace: false),
            .tableFull(name: "Jake"),
            .askedToJoin(name: "Jake"),
            .joinRefused(name: "Jake"),
            .joinUnanswered(name: "Jake"),
            .lateJoinFailed(name: "Jake"),
        ]
        for notice in notices {
            #expect(notice.message.contains("JAKE"), "\(notice) never named the pilot")
            #expect(!notice.message.isEmpty)
        }
    }

    @Test func inviteSentSaysTheSeatIsHeld() {
        #expect(InviteNotice.inviteSent(name: "Jake").message.contains("SEAT HELD"))
    }

    @Test func inviteSendFailureCarriesTheReason() {
        let notice = InviteNotice.inviteSendFailed(name: "Jake", detail: "GK2 comms failure")
        #expect(notice.message.contains("GK2 COMMS FAILURE"))
    }

    // MARK: - Wire protocol

    @Test func wireMismatchTellsWhoNeedsToUpdate() {
        let olderPeer = ConnectionFailureReason.wireMismatch(peerName: "Alice", peerVersion: 3, localVersion: 4)
        #expect(olderPeer.userMessage.contains("Alice"))
        #expect(olderPeer.userMessage.contains("update"))
        #expect(!olderPeer.userMessage.lowercased().contains("you"))

        let newerPeer = ConnectionFailureReason.wireMismatch(peerName: "Bob", peerVersion: 5, localVersion: 4)
        #expect(newerPeer.userMessage.contains("Bob"))
        #expect(newerPeer.userMessage.lowercased().contains("update"))
        #expect(newerPeer.userMessage.lowercased().contains("you") || newerPeer.userMessage.contains("AstroCross"))
    }

    @Test func wireUnreadableSuggestsBothUpdate() {
        let reason = ConnectionFailureReason.wireUnreadable(peerName: "Charlie")
        #expect(reason.userMessage.contains("Charlie"))
        #expect(reason.userMessage.lowercased().contains("both"))
    }

    // MARK: - Invite responses

    @Test func inviteDeclinedIncludesName() {
        let reason = ConnectionFailureReason.inviteDeclined(name: "Dana")
        #expect(reason.userMessage.contains("Dana"))
        #expect(reason.userMessage.lowercased().contains("decline"))
    }

    @Test func inviteIncompatibleSuggestsInstallOrUpdate() {
        let reason = ConnectionFailureReason.inviteIncompatible(name: "Eve")
        #expect(reason.userMessage.contains("Eve"))
        #expect(reason.userMessage.lowercased().contains("update") || reason.userMessage.lowercased().contains("install"))
    }

    @Test func inviteNoAnswerIncludesName() {
        let reason = ConnectionFailureReason.inviteNoAnswer(name: "Frank")
        #expect(reason.userMessage.contains("Frank"))
        #expect(reason.userMessage.lowercased().contains("respond") || reason.userMessage.lowercased().contains("answer"))
    }

    // MARK: - Handshake and connection

    @Test func connectTimeoutSuggestsRetry() {
        let reason = ConnectionFailureReason.connectTimeout
        #expect(reason.userMessage.lowercased().contains("try again"))
    }

    @Test func acceptedNeverConnectedNamesPilotAndSaysWhatToDo() {
        let message = ConnectionFailureReason.acceptedNeverConnected(name: "Wren").userMessage
        #expect(message.contains("Wren"))
        #expect(message.contains("VPN"))
        #expect(message.contains("restart both phones"))
        #expect(OnlineTimeouts.acceptedConnectSeconds < OnlineTimeouts.connectSeconds)
    }

    @Test func handshakeTimeoutSuggestsRetry() {
        let reason = ConnectionFailureReason.handshakeTimeout
        #expect(reason.userMessage.lowercased().contains("try again"))
    }

    @Test func peerLeftBeforeStartIncludesName() {
        let reason = ConnectionFailureReason.peerLeftBeforeStart(name: "Grace")
        #expect(reason.userMessage.contains("Grace"))
        #expect(reason.userMessage.lowercased().contains("left"))
    }

    // MARK: - During race

    @Test func hostLeftIncludesNameAndEndsRace() {
        let reason = ConnectionFailureReason.hostLeft(name: "Heidi")
        #expect(reason.userMessage.contains("Heidi"))
        #expect(reason.userMessage.lowercased().contains("race over") || reason.userMessage.lowercased().contains("left"))
    }

    @Test func gridMismatchSuggestsUpdate() {
        let reason = ConnectionFailureReason.gridMismatch
        #expect(reason.userMessage.lowercased().contains("update"))
    }

    @Test func sendFailedIncludesDetail() {
        let reason = ConnectionFailureReason.sendFailed(detail: "Socket closed")
        #expect(reason.userMessage.contains("Socket closed"))
    }

    // MARK: - Status label

    @Test func statusLabelIsUppercased() {
        let reason = ConnectionFailureReason.notSignedIn
        #expect(reason.statusLabel == reason.userMessage.uppercased())
    }

    // MARK: - InviteNotice

    @Test func inviteNoticeMessages() {
        #expect(InviteNotice.signingIn.message.contains("SIGNING IN"))
        #expect(InviteNotice.joining(hostName: "Ivan").message.contains("IVAN"))
        #expect(InviteNotice.connecting(name: "Ivan").message == "CONNECTING TO IVAN…")
        #expect(InviteNotice.accepted(name: "judy").message.contains("JUDY"))
        #expect(InviteNotice.declined(name: "Kim").message.contains("KIM"))
        #expect(InviteNotice.wireMismatch(name: "Leo", theyNeedUpdate: true).message == "LEO NEEDS THE UPDATE · CAN'T JOIN")
        #expect(InviteNotice.wireMismatch(name: "Leo", theyNeedUpdate: false).message.contains("UPDATE ASTROCROSS"))
        #expect(InviteNotice.pilotDropped(name: "Mia").message.contains("BOT"))
        #expect(InviteNotice.pilotBack(name: "Nate").message.contains("BACK"))
        #expect(InviteNotice.inviteWhileRacing(name: "Olivia").message.contains("LEAVE"))
        #expect(InviteNotice.alreadyInMatch.message.contains("CANCEL"))
        #expect(InviteNotice.pickerClosed.message.contains("TRY AGAIN"))
    }

    // MARK: - Equatable

    @Test func reasonsAreEquatable() {
        let a = ConnectionFailureReason.wireMismatch(peerName: "A", peerVersion: 3, localVersion: 4)
        let b = ConnectionFailureReason.wireMismatch(peerName: "A", peerVersion: 3, localVersion: 4)
        let c = ConnectionFailureReason.wireMismatch(peerName: "B", peerVersion: 3, localVersion: 4)
        #expect(a == b)
        #expect(a != c)
    }

    // MARK: - Every reason has a non-empty message

    @Test func everyReasonHasNonEmptyMessage() {
        let allReasons: [ConnectionFailureReason] = [
            .notSignedIn,
            .authFailed(detail: "test"),
            .authTimeout,
            .multiplayerRestricted,
            .cancelledByUser,
            .matchmakingUnavailable,
            .emptyMatchFound,
            .connectionTimeout,
            .communicationFailure(detail: "test"),
            .communicationFailure(detail: nil),
            .invitationsDisabled,
            .alreadyInMatch,
            .inviteDeclined(name: "X"),
            .inviteDeliveryFailed(name: "X"),
            .inviteIncompatible(name: "X"),
            .inviteUnableToConnect(name: "X"),
            .inviteNoAnswer(name: "X"),
            .allInvitesDeclined(lastName: "X"),
            .wireMismatch(peerName: "X", peerVersion: 1, localVersion: 2),
            .wireUnreadable(peerName: "X"),
            .connectTimeout,
            .acceptedNeverConnected(name: "X"),
            .handshakeTimeout,
            .peerLeftBeforeStart(name: "X"),
            .hostLeft(name: "X"),
            .gridMismatch,
            .sendFailed(detail: "X"),
            .everyoneLeft,
            .matchEnded(detail: "test"),
            .matchEnded(detail: nil),
            .pickerUnavailable,
            .inviteOpenFailed,
            .gameCenterError(code: 1, detail: "test"),
        ]
        for reason in allReasons {
            #expect(!reason.userMessage.isEmpty, "Reason \(reason) should have a message")
            #expect(!reason.statusLabel.isEmpty, "Reason \(reason) should have a status label")
        }
    }
}
