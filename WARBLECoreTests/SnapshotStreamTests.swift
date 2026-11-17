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
            Issue.record("unacked keyframe must be followed by another keyframe"); return
        }
        stream.acknowledged(4)
        // Still unacked: ack must name the *current* keyframe (tick 8).
        guard case .keyframe(let latest) = stream.next(from: snapshot(12, x: 0.3)) else {
            Issue.record("ack of a stale keyframe should not unlock deltas"); return
        }
        stream.acknowledged(latest.tick)
        guard case .delta(let delta) = stream.next(from: snapshot(16, x: 0.4)) else {
            Issue.record("acked keyframe should be followed by a delta"); return
        }
        #expect(delta.baseTick == latest.tick)
        #expect(delta.tick == 16)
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
