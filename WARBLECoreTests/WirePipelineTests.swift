import Foundation
import Testing
@testable import WARBLECore

@Suite("Wire pipeline")
struct WirePipelineTests {
    @Test func decodeMatchesSynchronousCodec() async throws {
        let codec = WireCodec()
        var tuning = TrackTuningSnapshot.defaults
        tuning.rivalCount = 4
        var engine = TrackEngine(track: tuning.track, configuration: tuning.configuration, laps: 3)
        for tick in 0 ..< 240 {
            engine.step(input: PlayerInput(tick: UInt64(tick), torque: 0, thrust: true))
        }
        let envelope = WireEnvelope(sequence: 42, payload: .snapshot(RaceSnapshot(engine.state, race: 1)))
        let data = try codec.encode(envelope)
        let ingress = WireIngress()
        let outcome = await ingress.decode(data: data, playerID: "host")
        #expect(outcome.issue == nil)
        let decoded = try codec.decode(data)
        #expect(outcome.envelope == decoded)
    }

    @Test func perSenderDecodePreservesArrivalOrder() async throws {
        let codec = WireCodec()
        let payloads: [WirePayload] = [
            .ping(nanoseconds: 11),
            .pong(nanoseconds: 11),
            .input(seat: 2, race: 1, values: [PlayerInput(tick: 3, torque: 1, thrust: true)]),
        ]
        let packets = try payloads.enumerated().map { index, payload in
            try codec.encode(WireEnvelope(sequence: UInt64(index + 1), payload: payload))
        }
        let ingress = WireIngress()
        var sequences: [UInt64] = []
        for data in packets {
            let outcome = await ingress.decode(data: data, playerID: "host")
            sequences.append(try #require(outcome.envelope?.sequence))
        }
        #expect(sequences == [1, 2, 3])
    }

    @Test func egressPreservesSubmitOrder() async throws {
        let egress = WireEgress()
        let codec = WireCodec()
        async let first = egress.encodeEnvelope(WireEnvelope(sequence: 1, payload: .ready))
        async let second = egress.encodeEnvelope(WireEnvelope(sequence: 2, payload: .hello))
        let out1 = await first
        let out2 = await second
        guard case .envelope(let data1) = out1.product,
              case .envelope(let data2) = out2.product else {
            Issue.record("Expected envelope bytes")
            return
        }
        #expect(try codec.decode(data1).sequence == 1)
        #expect(try codec.decode(data2).sequence == 2)
    }

    @Test func unreliableSnapshotEncodeMatchesCodec() async throws {
        var tuning = TrackTuningSnapshot.defaults
        tuning.rivalCount = TrackEngine.maximumRivals
        var engine = TrackEngine(track: tuning.track, configuration: tuning.configuration, laps: 3, pilots: 2)
        for tick in 0 ..< 600 {
            engine.step(input: PlayerInput(tick: UInt64(tick), torque: 0, thrust: true))
        }
        let snapshot = RaceSnapshot(engine.state, race: 1)
        let egress = WireEgress()
        let codec = WireCodec()
        let outcome = await egress.encodeUnreliableSnapshot(sequence: 99, snapshot: snapshot)
        guard case .unreliableSnapshot(let encoded) = outcome.product else {
            Issue.record("Expected snapshot encoding")
            return
        }
        let sync = try codec.encodeUnreliableSnapshot(sequence: 99, snapshot)
        #expect(encoded == sync)
        let left = try codec.decode(encoded.data)
        let right = try codec.decode(sync.data)
        #expect(left == right)
    }
}
