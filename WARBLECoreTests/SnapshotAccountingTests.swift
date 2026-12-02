import Compression
import Foundation
import Testing
@testable import WARBLECore

@Suite("Snapshot byte accounting")
struct SnapshotAccountingTests {
    /// A snapshot of an eight-car field at `tick`, every car nudged so the
    /// residuals are not all zero.
    private func snapshot(_ tick: UInt64, nudge: Float = 0) -> RaceSnapshot {
        let tuning = TrackTuningSnapshot(
            trackID: TrackCatalog.contains("crossover") ? "crossover" : TrackCatalog.defaultID,
            rivalCount: 7
        )
        var engine = TrackEngine(track: tuning.track, configuration: tuning.configuration, laps: 3, pilots: 2)
        engine.state.phase = .racing
        engine.state.tick = tick
        for index in engine.state.cars.indices {
            engine.state.cars[index].position.x += Double(nudge) * Double(index + 1)
        }
        return RaceSnapshot(engine.state, race: 1, inputTicks: [1: tick])
    }

    @Test("A delta's sections account for its packet, and the packet is unchanged")
    func deltaAccounting() throws {
        let codec = WireCodec()
        let key = snapshot(4)
        let delta = try #require(SnapshotDelta(from: snapshot(8, nudge: 0.01), base: key))
        let envelope = WireEnvelope(sequence: 7, payload: .snapshotDelta(delta))

        let (data, measured) = try codec.encodeMeasured(envelope)
        let packet = try #require(measured)
        #expect(data == (try codec.encode(envelope)), "measuring must not change the bytes")
        #expect(packet.kind == .delta)
        #expect(packet.wireBytes == data.count)
        #expect(packet.headerBytes == CompactWire.headerSize + 1)
        #expect(packet.carBytes >= delta.cars.count, "one varint byte at the least per residual")
        #expect(packet.boltBytes == 1 && packet.ropeBytes == 1, "empty arrays still carry their count")

        // The sections are the body before LZFSE: recover its length and compare.
        let flag = data[CompactWire.headerSize]
        let body = data.dropFirst(CompactWire.headerSize + 1)
        if flag == 0 {
            #expect(packet.compressed == false)
            #expect(packet.rawBytes == data.count)
        } else {
            #expect(packet.compressed)
            let raw = try (Data(body) as NSData).decompressed(using: .lzfse) as Data
            #expect(packet.rawBytes - packet.headerBytes == raw.count)
        }
    }

    @Test("A keyframe's sections count its packed arrays and the packet's size")
    func keyframeAccounting() throws {
        let codec = WireCodec()
        let frame = snapshot(4)
        let encoded = try codec.encodeUnreliableSnapshot(sequence: 3, frame)
        let packet = try #require(encoded.accounting)
        #expect(encoded.data == (try codec.encode(WireEnvelope(sequence: 3, payload: .snapshot(frame)))))
        #expect(packet.kind == .keyframe)
        #expect(packet.wireBytes == encoded.data.count)
        #expect(packet.carBytes == frame.cars.count * 4)
        #expect(packet.tickBytes == frame.inputTicks.count * 4)
        #expect(packet.compressed)
        #expect(packet.rawBytes > packet.wireBytes, "LZFSE should shrink an eight-car keyframe")
    }

    @Test("Non-snapshot packets carry no accounting")
    func otherPacketsAreUnmeasured() throws {
        let codec = WireCodec()
        #expect(try codec.encodeMeasured(WireEnvelope(sequence: 1, payload: .snapshotAck(tick: 4))).accounting == nil)
        #expect(try codec.encodeMeasured(WireEnvelope(sequence: 2, payload: .ping(nanoseconds: 9))).accounting == nil)
    }

    @Test("The host's window averages, maxima and per-part bytes read out on the log line")
    func hostWindowLine() {
        var meter = LinkMeter()
        var key = SnapshotWireAccounting(kind: .keyframe)
        key.wireBytes = 700; key.headerBytes = 4; key.carBytes = 512; key.tickBytes = 8; key.otherBytes = 80
        key.compressed = true
        var delta = SnapshotWireAccounting(kind: .delta)
        delta.wireBytes = 300; delta.headerBytes = 12; delta.carBytes = 200; delta.tickBytes = 3
        delta.boltBytes = 1; delta.ropeBytes = 1; delta.otherBytes = 40
        var report: LinkMeter.Report?
        for frame in 0 ... 300 {
            let now = Double(frame) / 60
            if frame % 2 == 0 { meter.recordSnapshotSent(frame % 20 == 0 ? key : delta) }
            if let closed = meter.frame(at: now, work: 0.004) { report = closed }
        }
        let got = try! #require(report)
        #expect(got.snapshotsSent.keyframes == 16)
        #expect(got.snapshotsSent.deltas == 135)
        #expect(got.snapshotsSent.largestWireBytes == 700)
        #expect(got.snapshotsSent.average(got.snapshotsSent.wireBytes) == 342)  // (16*700 + 135*300) / 151
        let line = got.line(role: "HOST")
        #expect(line.contains("SNAP OUT 30/S KEY 16 DELTA 135 AVG 342B MAX 700B"))
        #expect(line.contains("KEY AVG 700B MAX 700B"))
        #expect(line.contains("DELTA AVG 300B MAX 300B"))
        #expect(line.contains("PER SNAP HDR 11 CARS 233"))
        #expect(line.contains("PACKED 16/151"))
        #expect(line.contains("SNAP MAX") == false, "the guest-side read-out stays off the host")
    }

    @Test("A guest's applied, stale and base-less snapshots read out; a quiet window prints nothing new")
    func guestWindowLine() {
        var meter = LinkMeter()
        var report: LinkMeter.Report?
        for frame in 0 ... 300 {
            let now = Double(frame) / 60
            if frame % 2 == 0 { meter.snapshot(at: now) }
            if frame < 30 { meter.recordSnapshotApplied(keyframe: frame % 3 == 0) }
            if frame == 10 { meter.recordSnapshotStale() }
            if frame == 11 { meter.recordSnapshotStale() }
            if frame == 12 { meter.recordDeltaWithoutBase() }
            if let closed = meter.frame(at: now, work: 0.004) { report = closed }
        }
        let got = try! #require(report)
        #expect(got.snapshotsReceived.keyframes == 10)
        #expect(got.snapshotsReceived.deltas == 20)
        #expect(got.line(role: "GUEST").contains("SNAP IN KEY 10 DELTA 20 STALE 2 NOBASE 1"))

        var quiet = LinkMeter()
        var quietReport: LinkMeter.Report?
        for frame in 0 ... 300 {
            if let closed = quiet.frame(at: Double(frame) / 60, work: 0.004) { quietReport = closed }
        }
        let line = try! #require(quietReport).line(role: "GUEST")
        #expect(line.contains("SNAP IN") == false)
        #expect(line.contains("SNAP OUT") == false)
    }
}
