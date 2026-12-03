import Foundation
import Testing
@testable import WARBLECore

@Suite("Link budget")
struct LinkBudgetTests {
    @Test func aGuestInputWindowAtThirtyHertzStaysUnderBudget() throws {
        let codec = WireCodec()
        // Typical in-race packet: 200 ms of the same held pad, run-length
        // compressed to one run.
        let window = (0 ..< LinkBudget.inputWindowTicks).map {
            PlayerInput(tick: 12_345 + UInt64($0), torque: 0.75, thrust: true, fire: false, gear: 3)
        }
        let bytes = try codec.encode(WireEnvelope(sequence: 100, payload: .input(seat: 1, race: 1, values: window))).count
        let ack = try codec.encode(WireEnvelope(sequence: 101, payload: .snapshotAck(tick: 12_345))).count
        let pong = try codec.encode(WireEnvelope(sequence: 102, payload: .pong(nanoseconds: 1))).count
        let perSecond = bytes * Int(LinkBudget.inputSendHz)
            + Int((30.0 / Double(SnapshotStream.keyframeEvery)).rounded()) * ack
            + pong
        print("AFTER compact 30 Hz guest OUT \(perSecond) B/s (\(String(format: "%.1f", Double(perSecond) / 1024))) KB/s  input \(bytes)B ack \(ack)B pong \(pong)B")
        #expect(bytes <= 48, "held-pad window \(bytes)B")
        #expect(ack <= 24)
        #expect(pong <= 24)
        #expect(perSecond <= LinkBudget.bytesPerSecond, "30 Hz guest OUT \(perSecond) B/s")
        #expect(perSecond < 4_096, "compact guest OUT \(perSecond) B/s should be well under the 16 KB/s ceiling")
    }

    @Test func aChangingWindowStillFitsTheBudgetAtThirtyHertz() throws {
        let codec = WireCodec()
        let window = (0 ..< LinkBudget.inputWindowTicks).map {
            PlayerInput(tick: 12_345 + UInt64($0), torque: Double($0) / 24, thrust: $0 % 2 == 0, fire: $0 % 5 == 0, gear: ($0 % 4) + 1)
        }
        let bytes = try codec.encode(WireEnvelope(sequence: 100, payload: .input(seat: 1, race: 1, values: window))).count
        let ack = try codec.encode(WireEnvelope(sequence: 101, payload: .snapshotAck(tick: 12_345))).count
        let pong = try codec.encode(WireEnvelope(sequence: 102, payload: .pong(nanoseconds: 1))).count
        let perSecond = bytes * Int(LinkBudget.inputSendHz)
            + Int((30.0 / Double(SnapshotStream.keyframeEvery)).rounded()) * ack
            + pong
        print("AFTER compact unique-pad guest OUT \(perSecond) B/s (\(String(format: "%.1f", Double(perSecond) / 1024))) KB/s  input \(bytes)B")
        #expect(bytes <= 160)
        #expect(perSecond <= LinkBudget.bytesPerSecond)
    }

    @Test func anEightCarHostStaysUnderBudgetEachSecond() throws {
        let result = try simulate(cars: 8, seconds: 10)
        print("AFTER 8-car host OUT \(result.totalPerSecond) B/s (\(String(format: "%.1f", Double(result.totalPerSecond) / 1024))) KB/s  REL \(result.reliablePerSecond) B/s")
        #expect(result.cars == 8)
        #expect(result.totalPerSecond <= LinkBudget.bytesPerSecond, "8-car host OUT \(result.totalPerSecond) B/s")
        #expect(result.reliablePerSecond <= LinkBudget.bytesPerSecond, "8-car host REL \(result.reliablePerSecond) B/s")
        #expect(result.reliablePerSecond < 8_192, "8-car host REL \(result.reliablePerSecond) B/s should be well under the ceiling")
    }

    @Test func aTenCarHostStaysUnderBudgetEachSecond() throws {
        let result = try simulate(cars: 10, seconds: 10)
        print("AFTER 10-car host OUT \(result.totalPerSecond) B/s (\(String(format: "%.1f", Double(result.totalPerSecond) / 1024))) KB/s  REL \(result.reliablePerSecond) B/s")
        #expect(result.cars == 10)
        #expect(result.totalPerSecond <= LinkBudget.bytesPerSecond, "host OUT \(result.totalPerSecond) B/s")
        #expect(result.reliablePerSecond <= LinkBudget.bytesPerSecond, "host REL \(result.reliablePerSecond) B/s")
        #expect(result.reliablePerSecond < 8_192, "host REL \(result.reliablePerSecond) B/s should be well under the ceiling")
    }

    @Test func aTwoCarHostStaysUnderBudgetEachSecond() throws {

        let result = try simulate(cars: 2, seconds: 10)
        print("AFTER 2-car host OUT \(result.totalPerSecond) B/s (\(String(format: "%.1f", Double(result.totalPerSecond) / 1024))) KB/s")
        #expect(result.totalPerSecond <= LinkBudget.bytesPerSecond, "2-car host OUT \(result.totalPerSecond) B/s")
    }

    @Test func cosmeticEventsStayOffTheReliableChannel() {
        #expect(!TrackEvent.railStrike(car: 0, position: .zero, severity: 0.4, angle: 0.2, impactSpeed: 1).needsReliability)
        #expect(!TrackEvent.shipContact(first: 0, second: 1, position: .zero, severity: 0.2).needsReliability)
        #expect(!TrackEvent.impact(car: 0, share: 0.4).needsReliability)
        #expect(!TrackEvent.boltFired(car: 0, position: .zero).needsReliability)
        #expect(!TrackEvent.ropeCast(car: 0, target: nil, from: .zero, to: .zero).needsReliability)
        #expect(TrackEvent.launch(car: 1, grade: .good, reaction: 0.16).needsReliability)
        #expect(TrackEvent.carFinished(car: 0, place: 1).needsReliability)
        #expect(TrackEvent.carWrecked(car: 1, position: .zero, velocity: .zero, place: 2).needsReliability)
        #expect(TrackEvent.boltHit(car: 0, target: 1, position: .zero).needsReliability)
    }

    /// Ian, 2026-11-27: "why are we updating 17 times a second?" Builds
    /// 124-127 sent every 7 ticks to fit plist deltas in the budget. The
    /// varint delta (wire v68) brings an eight-car field back to 30 Hz.
    @Test func anEightCarFieldGetsThirtyHertzSnapshotsUnderBudget() throws {
        #expect(LinkBudget.snapshotEveryTicks == 4)
        #expect(LinkBudget.snapshotHz == 30)
        let result = try simulate(cars: 8, seconds: 10, snapshotEveryTicks: 4)
        print("AFTER 8-car 30 Hz host OUT \(result.totalPerSecond) B/s snapshots \(result.snapPerSecond) B/s keyframe \(result.keyBytes)B delta \(result.deltaBytes)B")
        #expect(result.cars == 8)
        #expect(result.totalPerSecond < LinkBudget.bytesPerSecond, "8-car 30 Hz host OUT \(result.totalPerSecond) B/s")
        // Headroom for a messier race than the scripted one: under 14 KB/s.
        #expect(result.totalPerSecond < 14_336, "8-car 30 Hz host OUT \(result.totalPerSecond) B/s")
        #expect(result.deltaBytes < 300, "8-car delta \(result.deltaBytes)B")
    }

    @Test func compactDeltasRoundTripExactly() throws {
        let codec = WireCodec()
        let tuning = TrackTuningSnapshot(trackID: TrackCatalog.defaultID, rivalCount: 7)
        var engine = TrackEngine(track: tuning.track, configuration: tuning.configuration, laps: 3, pilots: 2)
        for tick in 0 ..< 900 {
            engine.step(inputs: [0: PlayerInput(tick: UInt64(tick), torque: 0.3, thrust: true, fire: tick % 50 == 0)])
        }
        let base = RaceSnapshot(engine.state, race: 3, inputTicks: [1: engine.state.tick])
        for tick in 900 ..< 932 {
            engine.step(inputs: [0: PlayerInput(tick: UInt64(tick), torque: -0.4, thrust: true, fire: tick % 7 == 0)])
        }
        let next = RaceSnapshot(engine.state, race: 3, inputTicks: [1: engine.state.tick])
        let delta = try #require(SnapshotDelta(from: next, base: base))
        let data = try codec.encode(WireEnvelope(sequence: 77, payload: .snapshotDelta(delta)))
        #expect(CompactWire.matches(data))
        let decoded = try codec.decode(data)
        #expect(decoded.payload == .snapshotDelta(delta))
        #expect(decoded.sequence == 77)
        // The old LZFSE'd plist for the same delta, for the record.
        let plist = try PropertyListEncoder().encode(WireEnvelope(sequence: 77, payload: .snapshotDelta(delta)))
        print("AFTER delta compact \(data.count)B vs plist \(plist.count)B")
        #expect(data.count < plist.count)
    }

    @Test func compactDeltasRejectTruncation() throws {
        let codec = WireCodec()
        let delta = SnapshotDelta(
            baseTick: 400, race: 1, tick: 412, phase: .racing, elapsed: 3.5, lapsToWin: 3,
            finishOrder: [1], inputTicks: [0, 411], cars: Array(repeating: -3, count: RaceSnapshot.fieldsPerCar * 2),
            bolts: [1, 2, 3, 4], ropes: []
        )
        let data = try codec.encode(WireEnvelope(sequence: 1, payload: .snapshotDelta(delta)))
        #expect(try codec.decode(data).payload == .snapshotDelta(delta))
        for cut in [1, 5, 9] {
            #expect(throws: (any Error).self) { try codec.decode(data.dropLast(cut)) }
        }
    }

    @Test func zigzagCoversInt32() {
        for value: Int32 in [0, 1, -1, 63, -64, 64, Int32(Int16.max), Int32(Int16.min), Int32.max, Int32.min] {
            #expect(CompactWire.unzigzag(CompactWire.zigzag(value)) == value)
        }
        #expect(CompactWire.zigzag(0) == 0)
        #expect(CompactWire.zigzag(-1) == 1)
        #expect(CompactWire.unzigzag(UInt64(1) << 40) == nil)
    }

    private struct Result {
        var cars: Int
        var totalPerSecond: Int
        var reliablePerSecond: Int
        var snapPerSecond: Int = 0
        var keyBytes: Int = 0
        var deltaBytes: Int = 0
    }

    private func simulate(cars: Int, seconds: Double, snapshotEveryTicks: UInt64 = LinkBudget.snapshotEveryTicks) throws -> Result {
        let codec = WireCodec()
        func size(_ payload: WirePayload, _ sequence: UInt64) throws -> Int {
            try codec.encode(WireEnvelope(sequence: sequence, payload: payload)).count
        }
        let tuning = TrackTuningSnapshot(
            trackID: TrackCatalog.contains("crossover") ? "crossover" : TrackCatalog.defaultID,
            rivalCount: cars - 1
        )
        var engine = TrackEngine(
            track: tuning.track,
            configuration: tuning.configuration,
            laps: 3,
            pilots: min(2, cars)
        )
        let dt = engine.configuration.stepDuration
        let warmup = Int((engine.configuration.stagingSeconds + engine.configuration.countdownSeconds + 1) / dt)
        for tick in 0 ..< warmup {
            var inputs: [Int: PlayerInput] = [0: PlayerInput(tick: UInt64(tick), torque: 0.2, thrust: true)]
            if cars > 1 { inputs[1] = PlayerInput(tick: UInt64(tick), torque: -0.3, thrust: true) }
            engine.step(inputs: inputs)
        }

        var stream = SnapshotStream()
        var unreliable = 0
        var reliable = 0
        var keys: [Int] = []
        var deltas: [Int] = []
        var sentRails: RailDeformation?
        var sentRuts: TrackRutMap?
        var lastRail = -1.0
        var lastRut = -1.0
        let ticks = Int(seconds / dt)
        let snapEvery = Int(snapshotEveryTicks)
        for tick in 0 ..< ticks {
            var inputs: [Int: PlayerInput] = [
                0: PlayerInput(tick: engine.state.tick, torque: sin(Double(tick) / 8), thrust: true, fire: tick % 40 == 0)
            ]
            if cars > 1 {
                inputs[1] = PlayerInput(tick: engine.state.tick, torque: cos(Double(tick) / 9), thrust: true)
            }
            engine.step(inputs: inputs)
            // Cosmetic events (scrapes, glances, muzzle flashes) stay off
            // the wire entirely. Only durable racing / combat events go out.
            let durable = engine.lastEvents.filter(\.needsReliability)
            if !durable.isEmpty {
                reliable += try size(.events(durable), UInt64(tick))
            }
            let t = Double(tick) * dt
            if tick % snapEvery == 0 {
                let snapshot = RaceSnapshot(engine.state, race: 1, inputTicks: [1: engine.state.tick])
                switch stream.next(from: snapshot) {
                case .keyframe(let frame):
                    stream.acknowledged(frame.tick)
                    let n = try size(.snapshot(frame), UInt64(tick)); keys.append(n)
                    unreliable += n
                case .delta(let delta):
                    let n = try size(.snapshotDelta(delta), UInt64(tick)); deltas.append(n)
                    unreliable += n
                }
            }
            if engine.state.deformation.revision > 0, t - lastRail >= LinkBudget.railInterval {
                let dented = RailSnapshot(engine.state.deformation, since: sentRails, inputTicks: [1: engine.state.tick])
                let (packet, leftover) = dented.fitting()
                if leftover {
                    sentRails = packet.applied(to: sentRails ?? RailDeformation(sampleCount: packet.sampleCount))
                } else {
                    sentRails = engine.state.deformation
                }
                if !packet.isEmpty {
                    reliable += try size(.rails(packet), UInt64(tick))
                    lastRail = t
                }
            }
            if engine.state.rutMap.revision > 0, t - lastRut >= LinkBudget.rutInterval {
                let carved = RutSnapshot(engine.state.rutMap, since: sentRuts, inputTicks: [1: engine.state.tick])
                let (packet, leftover) = carved.fitting()
                if leftover {
                    sentRuts = packet.applied(to: sentRuts ?? TrackRutMap(sampleCount: packet.sampleCount))
                } else {
                    sentRuts = engine.state.rutMap
                }
                if !packet.isEmpty {
                    reliable += try size(.ruts(packet), UInt64(tick))
                    lastRut = t
                }
            }
        }
        // 1 ping/s, both ways, counted on the host outbound.
        unreliable += try size(.ping(nanoseconds: 1), 0) * Int(seconds)
        let total = unreliable + reliable
        return Result(
            cars: engine.state.cars.count,
            totalPerSecond: Int((Double(total) / seconds).rounded()),
            reliablePerSecond: Int((Double(reliable) / seconds).rounded()),
            snapPerSecond: Int((Double(keys.reduce(0, +) + deltas.reduce(0, +)) / seconds).rounded()),
            keyBytes: keys.isEmpty ? 0 : keys.reduce(0, +) / keys.count,
            deltaBytes: deltas.isEmpty ? 0 : deltas.reduce(0, +) / deltas.count
        )
    }
}
