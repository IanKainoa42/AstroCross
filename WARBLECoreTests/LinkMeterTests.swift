import Foundation
import Testing
@testable import WARBLECore

@Suite("Link meter")
struct LinkMeterTests {
    @Test("A window closes after five seconds with the frames, bytes and fixes it saw")
    func window() {
        var meter = LinkMeter()
        var report: LinkMeter.Report?
        // 60 Hz for five seconds, one hitch, and some traffic along the way.
        for frame in 0 ... 300 {
            let now = Double(frame) / 60 + (frame == 100 ? 0.03 : 0)
            if frame % 2 == 0 { meter.snapshot(at: now) }
            if frame == 50 { meter.corrected(by: 0.05, snapped: false) }
            if frame == 60 { meter.corrected(by: 0.5, snapped: true) }
            meter.received(bytes: 100)
            meter.sent(bytes: 10, reliable: frame % 10 == 0)
            if let closed = meter.frame(at: now, work: frame == 100 ? 0.012 : 0.004) { report = closed }
        }
        let got = try! #require(report)
        #expect(got.frames == 300)
        #expect(got.slowFrames == 1)
        #expect(got.longestFrameMilliseconds > 40 && got.longestFrameMilliseconds < 50)
        #expect(abs(got.longestWorkMilliseconds - 12) < 0.01)
        #expect(got.snapshots == 151)
        #expect(got.corrections == 2)
        #expect(got.snaps == 1)
        #expect(abs(got.largestCorrection - 0.5) < 1e-9)
        #expect(got.reliableBytesOut == 310)
        let line = got.line(role: "GUEST")
        #expect(line.hasPrefix("GUEST 60 FPS · 1 SLOW"))
        #expect(line.contains("SNAPS 1"))
        #expect(meter.latest == got)
    }

    @Test("Wire encode and decode timings ride the HUD line")
    func wireTimings() {
        var meter = LinkMeter()
        var report: LinkMeter.Report?
        for frame in 0 ... 300 {
            let now = Double(frame) / 60
            meter.recordDecode(milliseconds: frame % 2 == 0 ? 0.3 : 0.7)
            meter.recordEncode(milliseconds: frame % 3 == 0 ? 1.2 : 0.4)
            if let closed = meter.frame(at: now, work: 0.004) { report = closed }
        }
        let got = try! #require(report)
        #expect(got.decodeMillisecondsMax >= 0.7)
        #expect(got.encodeMillisecondsMax >= 1.2)
        #expect(got.line(role: "HOST").contains("WIRE DEC"))
        #expect(got.line(role: "HOST").contains("ENC"))
    }

    @Test("Time away from the app is not a slow frame")
    func resumedAfterInactive() {
        var meter = LinkMeter()
        var report: LinkMeter.Report?
        for frame in 0 ... 300 {
            var now = Double(frame) / 60
            if frame >= 100 { now += 2 }  // two seconds away, from frame 100
            if frame == 100 { meter.resumed() }
            if let closed = meter.frame(at: now, work: 0.004) { report = closed }
        }
        let got = try! #require(report)
        #expect(got.slowFrames == 0)
        #expect(got.longestFrameMilliseconds < 20)
    }

    @Test("A missed ProMotion vsync is one hitch; 120 Hz frames are not all slow")
    func aMissedVsyncAt120HzIsOneSlowFrame() {
        var meter = LinkMeter()
        var report: LinkMeter.Report?
        // 120 Hz for five seconds, one missed vsync at frame 200.
        for frame in 0 ... 600 {
            let now = Double(frame) / 120 + (frame == 200 ? 1.0 / 120 : 0)
            if let closed = meter.frame(at: now, work: 0.002) { report = closed }
        }
        let got = try! #require(report)
        #expect(got.frames == 600)
        #expect(got.slowFrames == 1)
        #expect(got.longestFrameMilliseconds > 15 && got.longestFrameMilliseconds < 20)
        #expect(got.line(role: "HOST").contains("1 SLOW"))
    }
}

@Suite("Wear budget")
struct WearBudgetTests {
    @Test("A burst of wear goes at once, then the stream waits for its bytes a second")
    func budget() {
        var budget = WearBudget(bytesPerSecond: 1_000, burstBytes: 2_000)
        func allows(at now: TimeInterval) -> Bool { budget.allows(at: now) }
        #expect(allows(at: 0))
        budget.spent(1_500, at: 0)
        #expect(allows(at: 0))        // above empty: one more may go
        budget.spent(1_500, at: 0)
        #expect(!allows(at: 0))       // now 1 000 in debt
        #expect(!allows(at: 0.5))     // 500 back, still under
        #expect(allows(at: 1.1))      // 1 100 back, just above empty
        // A long quiet spell refills to the burst, never past it.
        budget.spent(100, at: 1.1)
        #expect(allows(at: 60))
        budget.spent(2_000, at: 60)
        #expect(!allows(at: 60))
    }

    @Test("A reserved estimate blocks the next packet until encode reconciles")
    func reserveBlocksUntilReconcile() {
        var budget = WearBudget(bytesPerSecond: 1_000, burstBytes: 2_000)
        func allows(at now: TimeInterval) -> Bool { budget.allows(at: now) }
        #expect(allows(at: 0))
        let reserved = budget.reserve(1_500, at: 0)
        #expect(reserved == 1_500)
        #expect(allows(at: 0), "one packet may still overshoot")
        _ = budget.reserve(1_500, at: 0)
        #expect(!allows(at: 0), "the second reservation is already in debt")
        budget.reconcile(reserved: 1_500, actual: 100, at: 0)
        #expect(allows(at: 0), "unused reservation is credited back")
        budget.reconcile(reserved: 1_500, actual: 0, at: 0)
        #expect(allows(at: 0), "a failed send refunds the reserve")
    }

    @Test("Rail and rut reservations overestimate a tiny payload")
    func snapshotReservationsCoverASmallDelta() {
        #expect(RailSnapshot(RailDeformation(sampleCount: 8)).reservedWireBytes >= 256)
        #expect(RutSnapshot(TrackRutMap(sampleCount: 8)).reservedWireBytes >= 256)
    }
}
