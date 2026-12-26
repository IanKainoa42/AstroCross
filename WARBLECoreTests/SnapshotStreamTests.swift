import Foundation
import Testing
@testable import WARBLECore

@Suite("Snapshot stream v63")
struct SnapshotStreamTests {
    private func snapshot(_ tick: UInt64, x: Float = 0, race: Int = 1) -> RaceSnapshot {
        var tuning = TrackTuningSnapshot.defaults
        tuning.trackID = "oval"
        var engine = TrackEngine(track: tuning.track, configuration: tuning.configuration, laps: 3, pilots: 2)
        engine.state.phase = .racing
        engine.state.tick = tick
        engine.state.cars[0].position.x = Double(x)
        return RaceSnapshot(engine.state, race: race, inputTicks: [1: tick])
    }

    @Test("The first packet is a keyframe; deltas wait for an ack")
    func firstPacketIsKeyframeAndDeltasWaitForAck() {
        var stream = SnapshotStream()
        guard case .keyframe(let first) = stream.next(from: snapshot(4, x: 0.1)) else {
            Issue.record("expected a keyframe"); return
        }
        #expect(first.tick == 4)
        guard case .keyframe = stream.next(from: snapshot(8, x: 0.2)) else {
            Issue.record("nothing acked yet, so another keyframe"); return
        }
        // The ack for the first keyframe arrives after the second went out:
        // it is still in the ring, so it is a base the guest holds.
        stream.acknowledged(4)
        guard case .delta(let delta) = stream.next(from: snapshot(12, x: 0.3)) else {
            Issue.record("an ack for a keyframe still in the ring unlocks deltas"); return
        }
        #expect(delta.baseTick == 4)
        // A newer keyframe's ack moves the base forward; an older one never moves it back.
        stream.acknowledged(8)
        guard case .delta(let newer) = stream.next(from: snapshot(16, x: 0.4)) else {
            Issue.record("expected a delta"); return
        }
        #expect(newer.baseTick == 8)
        stream.acknowledged(4)
        guard case .delta(let still) = stream.next(from: snapshot(20, x: 0.5)) else {
            Issue.record("expected a delta"); return
        }
        #expect(still.baseTick == 8)
    }

    @Test("An ack for a keyframe the host never sent, or already dropped from the ring, is ignored")
    func unknownAcksAreIgnored() {
        var stream = SnapshotStream()
        stream.acknowledged(99)
        guard case .keyframe = stream.next(from: snapshot(4)) else { Issue.record("expected a keyframe"); return }
        stream.acknowledged(99)
        guard case .keyframe = stream.next(from: snapshot(8)) else {
            Issue.record("a made-up ack must not unlock deltas"); return
        }
        // Keyframes with no ack push tick 4 out of the ring...
        var tick: UInt64 = 8
        for _ in 0 ..< SnapshotStream.ringSize {
            tick += 4
            guard case .keyframe = stream.next(from: snapshot(tick)) else { Issue.record("expected a keyframe"); return }
        }
        #expect(stream.ringTicks.contains(4) == false)
        // ...so its ack, arriving that late, is not a base the guest is promised to hold.
        stream.acknowledged(4)
        #expect(stream.baseTick == nil)
        guard case .keyframe = stream.next(from: snapshot(tick + 4)) else {
            Issue.record("an ack older than the ring must not unlock deltas"); return
        }
    }

    @Test("A base that falls out of the ring stops being used")
    func evictedBaseForcesKeyframes() {
        var stream = SnapshotStream()
        guard case .keyframe = stream.next(from: snapshot(4)) else { Issue.record("expected a keyframe"); return }
        stream.acknowledged(4)
        // Deltas until the cadence forces a keyframe; none of the new keyframes is acked.
        var tick: UInt64 = 4
        var keyframes = 1
        for _ in 0 ..< SnapshotStream.keyframeEvery * (SnapshotStream.ringSize + 2) {
            tick += 4
            if case .keyframe = stream.next(from: snapshot(tick)) { keyframes += 1 }
        }
        #expect(keyframes > SnapshotStream.ringSize, "the cadence kept forcing keyframes")
        #expect(stream.baseTick == nil || stream.ringTicks.contains(stream.baseTick ?? 0))
        #expect(stream.ringTicks.count == SnapshotStream.ringSize)
    }

    @Test("A guest keeps the newest few keyframes and resolves a delta by its base")
    func inboxResolvesOlderBases() throws {
        var inbox = SnapshotInbox()
        let first = inbox.receiveKeyframe(snapshot(4, x: 0.1))
        _ = inbox.receiveKeyframe(snapshot(8, x: 0.2))
        let later = snapshot(12, x: 0.3)
        let delta = try #require(SnapshotDelta(from: later, base: first))
        #expect(inbox.hasBase(for: delta))
        let rebuilt = try #require(inbox.receiveDelta(delta))
        #expect(rebuilt.tick == 12)
        #expect(inbox.ackTick == 8, "the ack names the newest keyframe held")
        for tick in stride(from: UInt64(16), through: 16 + 4 * UInt64(SnapshotStream.ringSize), by: 4) {
            _ = inbox.receiveKeyframe(snapshot(tick))
        }
        #expect(inbox.hasBase(for: delta) == false, "a base older than the ring is gone")
        #expect(inbox.receiveDelta(delta) == nil)
    }

    @Test("Snapshots waiting at a frame all survive, oldest first")
    func pendingSnapshotsKeepEveryPacket() {
        var pending = PendingSnapshots()
        for tick in 1 ... 3 { pending.append(snapshot(UInt64(tick) * 4), arrivedAt: Double(tick)) }
        let drained = pending.drain()
        #expect(drained.map(\.snapshot.tick) == [4, 8, 12])
        #expect(drained.map(\.arrivedAt) == [1, 2, 3])
        #expect(pending.isEmpty)
        for tick in 1 ... PendingSnapshots.capacity + 5 { pending.append(snapshot(UInt64(tick)), arrivedAt: Double(tick)) }
        #expect(pending.count == PendingSnapshots.capacity)
        #expect(pending.drain().first?.snapshot.tick == 6, "a long stall drops the oldest")
    }

    @Test("A delta against the acked keyframe rebuilds the snapshot")
    func deltaRebuildsTheKeyframe() throws {
        let key = snapshot(4, x: 1.0)
        let later = snapshot(20, x: 1.25)
        let delta = try #require(SnapshotDelta(from: later, base: key))
        let rebuilt = try #require(delta.applied(to: key))
        #expect(rebuilt.tick == later.tick)
        #expect(rebuilt.carCount == later.carCount)
        #expect(abs(rebuilt.cars[0] - later.cars[0]) < 0.001)
        #expect(rebuilt.inputTicks == later.inputTicks)
        #expect(rebuilt.bolts == later.bolts)
    }

    @Test("A delta that names a different keyframe is dropped")
    func deltaForALostKeyframeIsDropped() throws {
        var inbox = SnapshotInbox()
        let key = inbox.receiveKeyframe(snapshot(4, x: 0.1))
        #expect(inbox.ackTick == 4)
        let later = snapshot(20, x: 0.4)
        let delta = try #require(SnapshotDelta(from: later, base: snapshot(99, x: 0)))
        let dropped = inbox.receiveDelta(delta)
        #expect(dropped == nil)
        let matching = try #require(SnapshotDelta(from: later, base: key))
        let applied = inbox.receiveDelta(matching)
        let got = try #require(applied)
        #expect(got.tick == 20)
    }

    @Test("A new keyframe is sent every eight snapshots after the ack")
    func keyframeEveryEightAfterAck() {
        var stream = SnapshotStream()
        var kinds: [String] = []
        var lastKeyframeTick: UInt64?
        for step in 0 ..< 16 {
            let snap = snapshot(UInt64((step + 1) * 4), x: Float(step) * 0.05)
            switch stream.next(from: snap) {
            case .keyframe(let key):
                kinds.append("K")
                lastKeyframeTick = key.tick
                stream.acknowledged(key.tick)
            case .delta(let delta):
                kinds.append("D")
                #expect(delta.baseTick == lastKeyframeTick)
            }
        }
        #expect(kinds.first == "K")
        #expect(kinds.contains("D"))
        #expect(kinds.filter { $0 == "K" }.count >= 2)
        #expect(kinds[8] == "K", "the ninth packet (index 8) is the next keyframe")
    }

    @Test("v62 and a future wire are refused by version, not as unreadable")
    func versionMismatchIsNamedNotMalformed() throws {
        let codec = WireCodec()
        let old = try codec.encode(WireEnvelope(version: 62, sequence: 1, payload: .hello))
        #expect(throws: WireProtocolError.unsupportedVersion(62)) { try codec.decode(old) }
        let next = WireEnvelope.currentVersion + 1
        let newer = try codec.encode(WireEnvelope(version: next, sequence: 2, payload: .hello))
        #expect(throws: WireProtocolError.unsupportedVersion(next)) { try codec.decode(newer) }
        #expect(throws: WireProtocolError.malformed) { try codec.decode(Data([1, 2, 3])) }
        let olderNeedsUpdate = ConnectionFailureReason.wireMismatch(
            peerName: "Ada", peerVersion: 62, localVersion: WireEnvelope.currentVersion)
        #expect(olderNeedsUpdate.userMessage.lowercased().contains("update"))
        let weNeedUpdate = ConnectionFailureReason.wireMismatch(
            peerName: "Ada", peerVersion: next, localVersion: WireEnvelope.currentVersion)
        #expect(weNeedUpdate.userMessage.lowercased().contains("newer"))
        #expect(weNeedUpdate.userMessage.lowercased().contains("update"))
    }

    @Test("A keyframe and its delta both stay under the unreliable ceiling")
    func packetsFitUnreliableBudget() throws {
        let codec = WireCodec()
        var tuning = TrackTuningSnapshot.defaults
        tuning.trackID = "omega"
        tuning.rivalCount = 3
        var engine = TrackEngine(track: tuning.track, configuration: tuning.configuration, laps: 3, pilots: 4)
        engine.state.phase = .racing
        for tick in 0 ..< 240 {
            engine.step(inputs: [
                0: PlayerInput(tick: UInt64(tick), torque: 0.2, thrust: true),
                1: PlayerInput(tick: UInt64(tick), torque: -0.1, thrust: true),
            ])
        }
        let key = RaceSnapshot(engine.state, race: 1, inputTicks: [1: 200])
        for tick in 240 ..< 248 {
            engine.step(inputs: [
                0: PlayerInput(tick: UInt64(tick), torque: 0.2, thrust: true),
                1: PlayerInput(tick: UInt64(tick), torque: -0.1, thrust: true),
            ])
        }
        let later = RaceSnapshot(engine.state, race: 1, inputTicks: [1: 240])
        let keyframeBytes = try codec.encode(WireEnvelope(sequence: 1, payload: .snapshot(key)))
        let delta = try #require(SnapshotDelta(from: later, base: key))
        let deltaBytes = try codec.encode(WireEnvelope(sequence: 2, payload: .snapshotDelta(delta)))
        #expect(keyframeBytes.count < WireCodec.unreliableBudget)
        #expect(deltaBytes.count < WireCodec.unreliableBudget)
        #expect(deltaBytes.count < keyframeBytes.count)
        #expect(try codec.decode(deltaBytes).payload == .snapshotDelta(delta))
        #expect(try codec.decode(keyframeBytes).payload == .snapshot(key))
        let ack = try codec.encode(WireEnvelope(sequence: 3, payload: .snapshotAck(tick: key.tick)))
        #expect(try codec.decode(ack).payload == .snapshotAck(tick: key.tick))
    }

    // MARK: Paced keyframes (build 150, race 9: KEY 150 DELTA 0, OUT 13-20 KB/s)

    @Test("With nothing acked the host sends one keyframe in four snapshots, and skips the rest")
    func unackedKeyframesArePaced() {
        var stream = SnapshotStream()
        var sent: [Bool] = []
        for index in 0 ..< 16 {
            switch stream.nextWithinBudget(from: snapshot(UInt64(4 * (index + 1)), x: Float(index) / 10)) {
            case .keyframe?: sent.append(true)
            case nil: sent.append(false)
            case .delta?: Issue.record("nothing is acked, so no delta can be based")
            }
        }
        let gap = SnapshotStream.minimumKeyframeGap
        #expect(sent == (0 ..< 16).map { $0 % gap == 0 }, "keyframe, then \(gap - 1) skipped, and so on")
        #expect(stream.ringTicks.count == 4)
    }

    @Test("The ring outlives a slow round trip: an ack two seconds late still finds its keyframe and unlocks deltas")
    func aLateAckStillUnlocksDeltas() {
        var stream = SnapshotStream()
        var firstTick: UInt64?
        var index = 0
        // Sixty snapshots (two seconds at 30 Hz) with no ack.
        while index < 60 {
            if case .keyframe(let frame)? = stream.nextWithinBudget(from: snapshot(UInt64(4 * (index + 1)), x: Float(index) / 100)) {
                firstTick = firstTick ?? frame.tick
            }
            index += 1
        }
        let first = firstTick ?? 0
        #expect(stream.ringTicks.contains(first), "the first keyframe is still in the ring after 2 s")
        stream.acknowledged(first)
        guard case .delta(let delta)? = stream.nextWithinBudget(from: snapshot(UInt64(4 * (index + 1)), x: 0.9)) else {
            Issue.record("the late ack must unlock deltas"); return
        }
        #expect(delta.baseTick == first)
    }

    @Test("Deltas are never held back, and a new race sends its keyframe at once")
    func deltasAndNewRacesAreNotPaced() {
        var stream = SnapshotStream()
        guard case .keyframe(let first)? = stream.nextWithinBudget(from: snapshot(4)) else {
            Issue.record("the first snapshot is a keyframe"); return
        }
        stream.acknowledged(first.tick)
        for index in 1 ..< 8 {
            guard case .delta? = stream.nextWithinBudget(from: snapshot(UInt64(4 + 4 * index), x: Float(index) / 20)) else {
                Issue.record("snapshot \(index) with an acked base must be a delta"); return
            }
        }
        // The eighth since the keyframe is due one again.
        guard case .keyframe? = stream.nextWithinBudget(from: snapshot(40, x: 0.5)) else {
            Issue.record("keyframeEvery still refreshes the base"); return
        }
        // A new race starts over: a keyframe immediately, however soon the last went out.
        guard case .keyframe? = stream.nextWithinBudget(from: snapshot(44, race: 2)) else {
            Issue.record("a new race's first snapshot is a keyframe"); return
        }
    }

    @Test("A delta that cannot be built waits for the keyframe gap instead of sending a keyframe at once")
    func overflowingDeltaIsPaced() {
        var stream = SnapshotStream()
        guard case .keyframe(let first)? = stream.nextWithinBudget(from: snapshot(4)) else { Issue.record("keyframe"); return }
        stream.acknowledged(first.tick)
        // A jump no residual can hold (NaN position) forces a keyframe.
        var broken = snapshot(8)
        broken.cars[0] = .infinity
        #expect(SnapshotDelta(from: broken, base: first) == nil, "the fixture really cannot be a delta")
        var kinds: [String] = []
        for index in 1 ... 6 {
            var wild = snapshot(UInt64(4 + 4 * index), x: Float(index) / 10)
            wild.cars[0] = .infinity
            switch stream.nextWithinBudget(from: wild) {
            case .keyframe?: kinds.append("K")
            case .delta?: kinds.append("D")
            case nil: kinds.append("-")
            }
        }
        #expect(kinds.filter { $0 == "K" }.count <= 2, "keyframes are at least \(SnapshotStream.minimumKeyframeGap) snapshots apart: \(kinds)")
    }
}
