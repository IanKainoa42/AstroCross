import Foundation
import Testing
@testable import WARBLECore

@Suite("Frame phases")
struct FramePhaseTests {
    /// A clock the test winds by hand.
    final class Wind {
        var now = 0.0
    }

    @Test func nestedPhasesAreChargedOnlyForTheirOwnTime() {
        let wind = Wind()
        let clock = FramePhaseClock(now: { wind.now })
        clock.measure(.scene) {
            wind.now += 0.004
            clock.measure(.led) { wind.now += 0.010 }
            wind.now += 0.001
        }
        clock.measure(.view) { wind.now += 0.002 }
        wind.now += 0.003 // outside every phase
        let sample = clock.finishFrame(work: 0.020)
        #expect(abs(sample[.scene] - 0.005) < 1e-9)
        #expect(abs(sample[.led] - 0.010) < 1e-9)
        #expect(abs(sample[.view] - 0.002) < 1e-9)
        #expect(abs(sample[.other] - 0.003) < 1e-9)
        #expect(abs(sample.total - 0.020) < 1e-9)
    }

    @Test func aFrameStartsFromNothing() {
        let wind = Wind()
        let clock = FramePhaseClock(now: { wind.now })
        clock.measure(.sim) { wind.now += 0.002 }
        _ = clock.finishFrame(work: 0.002)
        let next = clock.finishFrame(work: 0)
        #expect(next.total == 0)
    }

    @Test func statsKeepTheAverageAndTheWorstOfEachPhase() {
        var tally = FramePhaseTally()
        for ms in [2.0, 4.0, 30.0, 2.0] {
            var sample = FramePhaseSample()
            sample[.ships] = ms / 1000
            sample[.view] = 0.0002
            tally.add(sample)
        }
        let stats = tally.stats
        #expect(stats.frames == 4)
        #expect(abs(stats.averageMilliseconds[FramePhase.ships.rawValue] - 9.5) < 1e-6)
        #expect(abs(stats.worstMilliseconds[FramePhase.ships.rawValue] - 30) < 1e-6)
        // The view never reached a millisecond, so the line leaves it out.
        #expect(stats.line == "PHASE AVG 9.7 · SHP 9.5/30")
    }

    @Test func aWindowCarriesItsPhasesIntoTheLogLine() {
        var meter = LinkMeter()
        meter.windowSeconds = 1
        var report: LinkMeter.Report?
        for index in 0 ... 61 {
            var sample = FramePhaseSample()
            sample[.led] = index == 30 ? 0.0395 : 0.001
            sample[.receive] = 0.0005
            report = meter.frame(at: Double(index) / 60, work: sample.total, phases: sample) ?? report
        }
        let line = report?.line(role: "GUEST") ?? ""
        #expect(line.contains("WORK 40 MS"))
        #expect(line.contains("PHASE AVG 2.1"))
        #expect(line.contains("LED 1.6/40"))
        #expect(!line.contains("RCV"), "half a millisecond is not worth the space")
    }

    @Test func aWindowWithoutPhasesPrintsNoPhaseFigures() {
        var meter = LinkMeter()
        meter.windowSeconds = 1
        var report: LinkMeter.Report?
        for index in 0 ... 61 { report = meter.frame(at: Double(index) / 60, work: 0.002) ?? report }
        #expect(report?.line(role: "HOST").contains("PHASE") == false)
    }

    @Test func theLoadWatchNamesTheWorstFrameAndWhereItWent() {
        var watch = LoadFrameWatch(frames: 3)
        var heavy = FramePhaseSample()
        heavy[.scene] = 0.080
        heavy[.other] = 0.004
        var light = FramePhaseSample()
        light[.scene] = 0.002
        let first = watch.record(work: 0.002, phases: light)
        let second = watch.record(work: 0.084, phases: heavy)
        let line = watch.record(work: 0.003, phases: light)
        let after = watch.record(work: 1, phases: heavy)
        #expect(first == nil && second == nil)
        #expect(line == "LOAD: FIRST 3 FRAMES · WORST WORK 84 MS (#2) · SCN 80 OTH 4")
        #expect(watch.isDone)
        #expect(after == nil)
    }

    @Test func aRefreshGateOpensOncePerInterval() {
        var gate = RefreshGate(interval: 0.5)
        let first = gate.due(at: 10)
        let early = gate.due(at: 10.2)
        let almost = gate.due(at: 10.49)
        let next = gate.due(at: 10.5)
        let after = gate.due(at: 10.6)
        gate.reset()
        let reset = gate.due(at: 10.6)
        // A clock that steps back does not hold the gate shut.
        let back = gate.due(at: 1)
        #expect(first && !early && !almost && next && !after && reset && back)
    }
}
