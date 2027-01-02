import Foundation
import Testing
@testable import WARBLECore

@Suite("Online link hold")
struct OnlineLinkHoldTests {
    @Test func theLobbyWaitsWhileASeatedLinkIsStalled() {
        #expect(OnlineLinkHold.lobbyMayStart(stalledSeatedPeers: 0))
        #expect(!OnlineLinkHold.lobbyMayStart(stalledSeatedPeers: 1))
    }

    @Test func aLoadTimeoutStartsOnlyWhileTheMissingPilotIsConnectedAndSending() {
        // Slow but sending: start, as before.
        #expect(OnlineLinkHold.loadTimeoutMayStart(missing: ["guest"], stalled: [], onLink: ["guest"]))
        // Build 245, 16:05: stalled and still listed by GameKit.
        #expect(!OnlineLinkHold.loadTimeoutMayStart(missing: ["guest"], stalled: ["guest"], onLink: ["guest"]))
        // Gone from GameKit's list.
        #expect(!OnlineLinkHold.loadTimeoutMayStart(missing: ["guest"], stalled: [], onLink: []))
        // No match at all: only the stall flag can speak.
        #expect(OnlineLinkHold.loadTimeoutMayStart(missing: ["guest"], stalled: [], onLink: nil))
        // One of two missing pilots stalled.
        #expect(!OnlineLinkHold.loadTimeoutMayStart(missing: ["a", "b"], stalled: ["b"], onLink: ["a", "b"]))
        // Nobody missing (the host's own paint timed out).
        #expect(OnlineLinkHold.loadTimeoutMayStart(missing: [], stalled: ["guest"], onLink: []))
    }

    @Test func onlyANewPlayerCountsAsASignInChange() {
        var change = SignInChange()
        let first = change.noteSignedIn(playerID: "nokaoi42")
        #expect(first)
        for _ in 0 ..< 7 {
            let again = change.noteSignedIn(playerID: "nokaoi42")
            #expect(!again)
        }
        let other = change.noteSignedIn(playerID: "someone-else")
        #expect(other)
        change.noteSignedOut()
        let back = change.noteSignedIn(playerID: "someone-else")
        #expect(back)
    }
}

@Suite("Online render rate")
struct OnlineRenderRateTests {
    @Test func aHundredHertzDisplayDrawsOneHundredForAnAgreedSixty() {
        #expect(OnlineFrameRate.renderRate(agreed: 60, displayMaximum: 100) == 100)
        #expect(OnlineFrameRate.renderRate(agreed: 30, displayMaximum: 100) == 100)
    }

    @Test func displaysThatDivideTheAgreedRateKeepIt() {
        #expect(OnlineFrameRate.renderRate(agreed: 60, displayMaximum: 120) == 60)
        #expect(OnlineFrameRate.renderRate(agreed: 120, displayMaximum: 120) == 120)
        #expect(OnlineFrameRate.renderRate(agreed: 60, displayMaximum: 60) == 60)
        #expect(OnlineFrameRate.renderRate(agreed: 30, displayMaximum: 60) == 30)
        #expect(OnlineFrameRate.renderRate(agreed: 30, displayMaximum: 120) == 30)
        #expect(OnlineFrameRate.renderRate(agreed: 60, displayMaximum: 0) == 60)
    }

    @Test func theSlowWarningIsJudgedAgainstTheAskedRate() {
        #expect(!OnlineFrameRate.isBelowRate(measured: 98, asked: 100))
        #expect(OnlineFrameRate.isBelowRate(measured: 47, asked: 60))
        #expect(!OnlineFrameRate.isBelowRate(measured: 50, asked: 60))
    }
}
