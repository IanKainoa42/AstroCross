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

    // MARK: Audio never holds the main thread (device logs, builds 144 / 148:
    // player.play, tone and sfx 17-21 ms each, about seven at the green)

    @Test("A burst of sound starts at the green returns at once, however slow the audio system is")
    func theMainThreadDoesNotWaitOnAudio() {
        let queue = AudioQueue(label: "test.audio.burst")
        _ = SlowCall.drain()
        let began = ProcessInfo.processInfo.systemUptime
        var queued = 0
        // The work is the slow part: 20 ms a call, the figure in the logs.
        for _ in 0 ..< 7 {
            SlowCall.measure("player.play") {
                if queue.submit({ Thread.sleep(forTimeInterval: 0.02) }) { queued += 1 }
            }
        }
        let took = ProcessInfo.processInfo.systemUptime - began
        #expect(queued == 7)
        #expect(took < 0.02, "seven asks took the caller \(took) s; the work alone is 140 ms")
        #expect(SlowCall.drain().isEmpty, "the main-thread mark times only the asking, and nothing was slow")
        queue.waitUntilIdle()
        #expect(queue.pendingCount == 0)
    }

    @Test("Audio work runs off the main thread, one at a time, in the order it was asked")
    func audioRunsSeriallyOffMain() {
        let queue = AudioQueue(label: "test.audio.order")
        let log = LockedLog()
        for index in 0 ..< 12 {
            queue.submit {
                log.append((index, Thread.isMainThread))
                Thread.sleep(forTimeInterval: 0.002)
            }
        }
        queue.waitUntilIdle()
        let entries = log.entries
        #expect(entries.map(\.0) == Array(0 ..< 12), "serial and in order")
        #expect(!entries.contains { $0.1 }, "never on the main thread")
    }

    @Test("A blocked audio system drops cues past the cap, never waits, and never drops a stop")
    func aBlockedQueueDropsCuesNotStops() {
        let queue = AudioQueue(label: "test.audio.blocked")
        let gate = DispatchSemaphore(value: 0)
        let ran = LockedLog()
        queue.submit { gate.wait() }
        let began = ProcessInfo.processInfo.systemUptime
        var accepted = 0
        for _ in 0 ..< AudioQueue.maximumPending + 10 {
            if queue.submit({ ran.append((0, false)) }) { accepted += 1 }
        }
        queue.submitAlways { ran.append((1, false)) }
        let took = ProcessInfo.processInfo.systemUptime - began
        #expect(took < 0.05, "asking took \(took) s with the engine hung")
        #expect(accepted == AudioQueue.maximumPending - 1, "one slot is held by the blocked call")
        #expect(queue.droppedCount == 11)
        gate.signal()
        queue.waitUntilIdle()
        #expect(ran.entries.last?.0 == 1, "the stop ran, after every cue before it")
        #expect(queue.pendingCount == 0)
    }

    @Test("The background gate: a cue still waiting when the app resigns finds the door shut")
    func theGateShutsAWaitingCue() {
        let queue = AudioQueue(label: "test.audio.gate")
        let hold = DispatchSemaphore(value: 0)
        let played = LockedLog()
        queue.submit { hold.wait() }
        queue.submit { if queue.isOpen { played.append((0, false)) } }
        queue.setOpen(false)
        hold.signal()
        queue.waitUntilIdle()
        #expect(played.entries.isEmpty, "play() under .ambient in the background raises; the cue must not run")
        queue.setOpen(true)
        queue.submit { if queue.isOpen { played.append((1, false)) } }
        queue.waitUntilIdle()
        #expect(played.entries.count == 1)
    }

    // MARK: A held loop is driven every frame (build 150 host, `HITCH 82-128 MS
    // IN thrusters` at the green, `tone` 29-51 ms at the first cue: the frame's
    // own node and engine reads waited behind the queue's `play()` calls)

    @Test("A frame's worth of engine updates while the audio queue is busy return at once and collapse into one call")
    func loopUpdatesCoalesce() {
        let queue = AudioQueue(label: "test.audio.loop")
        let gate = DispatchSemaphore(value: 0)
        let applied = LockedValues()
        queue.submit { gate.wait() }
        let call = CoalescedAudioCall<Double>(queue: queue) { applied.append($0) }
        let began = ProcessInfo.processInfo.systemUptime
        for frame in 0 ..< 600 { call.post(Double(frame)) }
        let took = ProcessInfo.processInfo.systemUptime - began
        #expect(took < 0.05, "600 posts took the caller \(took) s while the queue was inside a 20 ms+ call")
        #expect(queue.pendingCount == 2, "the blocked call and ONE drain, not 600 drains")
        gate.signal()
        queue.waitUntilIdle()
        #expect(applied.values == [599], "the audio queue hears only the newest values")
        #expect(!call.isPending)
        // And it goes on working afterwards.
        call.post(1000)
        queue.waitUntilIdle()
        #expect(applied.values == [599, 1000])
    }

    @Test("A drain the full queue dropped does not wedge the loop: the next frame asks again")
    func droppedDrainIsRetried() {
        let queue = AudioQueue(label: "test.audio.loop.full")
        let gate = DispatchSemaphore(value: 0)
        let applied = LockedValues()
        queue.submit { gate.wait() }
        for _ in 0 ..< AudioQueue.maximumPending { queue.submit {} }
        let call = CoalescedAudioCall<Double>(queue: queue) { applied.append($0) }
        #expect(!call.post(1), "the queue was full: nothing is on the way")
        gate.signal()
        queue.waitUntilIdle()
        #expect(applied.values.isEmpty)
        #expect(call.post(2))
        queue.waitUntilIdle()
        #expect(applied.values == [2])
    }

    @Test("The frame reads whether the engine is up without waiting on the audio queue")
    func engineStateIsReadableWhileTheQueueIsInsidePlay() {
        let queue = AudioQueue(label: "test.audio.state")
        let up = AudioStateFlag(false)
        let gate = DispatchSemaphore(value: 0)
        // The queue "inside play()": it holds whatever the engine holds.
        queue.submit { up.value = true; gate.wait() }
        Thread.sleep(forTimeInterval: 0.03)
        let began = ProcessInfo.processInfo.systemUptime
        var reads = 0
        for _ in 0 ..< 1000 where up.value { reads += 1 }
        let took = ProcessInfo.processInfo.systemUptime - began
        #expect(reads == 1000)
        #expect(took < 0.02, "1000 reads took \(took) s behind a blocked audio queue")
        gate.signal()
        queue.waitUntilIdle()
    }

    @Test("Engine updates reach the audio queue off the main thread and in frame order")
    func loopUpdatesRunOffMain() {
        let queue = AudioQueue(label: "test.audio.loop.thread")
        let seen = LockedLog()
        let call = CoalescedAudioCall<Int>(queue: queue) { seen.append(($0, Thread.isMainThread)) }
        for frame in 0 ..< 5 {
            call.post(frame)
            queue.waitUntilIdle()
        }
        #expect(seen.entries.map(\.0) == [0, 1, 2, 3, 4])
        #expect(!seen.entries.contains { $0.1 })
    }
}

private final class LockedValues: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [Double] = []
    func append(_ value: Double) { lock.lock(); stored.append(value); lock.unlock() }
    var values: [Double] { lock.lock(); defer { lock.unlock() }; return stored }
}

private final class LockedLog: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [(Int, Bool)] = []
    func append(_ entry: (Int, Bool)) { lock.lock(); stored.append(entry); lock.unlock() }
    var entries: [(Int, Bool)] { lock.lock(); defer { lock.unlock() }; return stored }
}
