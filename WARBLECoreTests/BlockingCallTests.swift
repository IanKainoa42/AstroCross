import Foundation
import Testing
@testable import WARBLECore

/// Build 136 host, 15:32:51: `HITCH 5756 MS IN pushSceneSnapshot`, a frame
/// frozen for 5.8 s inside one call into the system (the audio engine start
/// asked for from the scene's cue calls). These keep such a call off the
/// frame, and keep the next one named in the log.
@Suite("Blocking calls", .serialized)
struct BlockingCallTests {
    @Test("A start that blocks does not hold the caller")
    func startDoesNotBlockCaller() async {
        let starter = BackgroundStarter(label: "test.start")
        let began = ProcessInfo.processInfo.systemUptime
        let queued = starter.request { Thread.sleep(forTimeInterval: 0.4) }
        let took = ProcessInfo.processInfo.systemUptime - began
        #expect(queued)
        #expect(took < 0.1, "asking took \(took) s")
        #expect(starter.isBusy)
        // Asked again while it runs: no second start piles up behind it.
        let again = starter.request { Thread.sleep(forTimeInterval: 0.4) }
        #expect(!again)
        try? await Task.sleep(for: .milliseconds(700))
        #expect(!starter.isBusy)
        let afterwards = starter.request {}
        #expect(afterwards)
    }

    @Test("A slow call is named in the log and charged to the audio phase")
    func slowCallIsNamed() {
        _ = SlowCall.drain()
        var time = 0.0
        let clock = FramePhaseClock(now: { time })
        FramePhaseClock.current = clock
        defer { FramePhaseClock.current = nil }
        SlowCall.measure("engine.start", now: { time }) { time += 5.7 }
        SlowCall.measure("sfx", now: { time }) { time += 0.002 }
        let frame = clock.finishFrame(work: 5.702)
        #expect(Int((frame[.audio] * 1000).rounded()) == 5700 + 2)
        #expect(SlowCall.drain() == ["HITCH 5700 MS IN engine.start"])
        #expect(SlowCall.drain().isEmpty)
    }

    @Test("A 20 ms audio call is named, a 2 ms call is not")
    func midFrameAudioHitchIsNamed() {
        _ = SlowCall.drain()
        var time = 0.0
        SlowCall.measure("sfx.schedule", now: { time }) { time += 0.073 }
        SlowCall.measure("sfx.schedule", now: { time }) { time += 0.002 }
        #expect(SlowCall.drain() == ["HITCH 73 MS IN sfx.schedule"])
    }
}
