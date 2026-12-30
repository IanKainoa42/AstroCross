import Testing
@testable import WARBLECore

@Suite struct GuestRaceLinkTests {
    @Test func framesStopWhenLinkFailedOrLifecycleEnded() {
        var life = OnlineMatchLifecycle()
        life.beginConfiguration()
        life.beginMatch()
        #expect(GuestRaceLink.shouldAdvanceRaceFrames(lifecycle: life))
        #expect(!GuestRaceLink.linkEnded(statusFailed: false, lifecycle: life))
        life.finish()
        #expect(!GuestRaceLink.shouldAdvanceRaceFrames(lifecycle: life))
        #expect(GuestRaceLink.linkEnded(statusFailed: false, lifecycle: life))
        #expect(GuestRaceLink.linkEnded(statusFailed: true, lifecycle: life))
    }

    @Test func hostLeftEndsTheRaceForGuests() {
        let reason = ConnectionFailureReason.hostLeft(name: "Heidi")
        #expect(reason.userMessage.contains("Heidi"))
        #expect(reason.userMessage.localizedCaseInsensitiveContains("over"))
    }
}