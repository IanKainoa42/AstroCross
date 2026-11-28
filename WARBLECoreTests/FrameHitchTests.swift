import Foundation
import Testing
@testable import WARBLECore

@Suite("Frame hitch probes")
struct FrameHitchTests {
    @Test func longFramesAreNamedForTheLog() {
        #expect(FrameHitch.logThreshold == 0.200)
        #expect(FrameHitch.shouldLog(duration: 0.199) == false)
        #expect(FrameHitch.shouldLog(duration: 0.200) == true)
        #expect(FrameHitch.shouldLog(duration: 5.589) == true)
        #expect(FrameHitch.message(milliseconds: 5568, location: "guestFrame.receive")
            == "HITCH 5568 MS IN guestFrame.receive")
        #expect(FrameHitch.betweenFramesMessage(milliseconds: 5589)
            == "HITCH 5589 MS BETWEEN FRAMES")
    }
}
