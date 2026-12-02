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
        let newer = try codec.encode(WireEnvelope(version: 99, sequence: 2, payload: .hello))
        #expect(throws: WireProtocolError.unsupportedVersion(99)) { try codec.decode(newer) }
        #expect(throws: WireProtocolError.malformed) { try codec.decode(Data([1, 2, 3])) }
        let olderNeedsUpdate = ConnectionFailureReason.wireMismatch(
            peerName: "Ada", peerVersion: 62, localVersion: WireEnvelope.currentVersion)
        #expect(olderNeedsUpdate.userMessage.lowercased().contains("update"))
        let weNeedUpdate = ConnectionFailureReason.wireMismatch(
            peerName: "Ada", peerVersion: 99, localVersion: WireEnvelope.currentVersion)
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
}
