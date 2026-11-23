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

    private struct Result {
        var cars: Int
        var totalPerSecond: Int
        var reliablePerSecond: Int
    }

    private func simulate(cars: Int, seconds: Double) throws -> Result {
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
        var sentRails: RailDeformation?
        var sentRuts: TrackRutMap?
        var lastRail = -1.0
        var lastRut = -1.0
        let ticks = Int(seconds / dt)
        let snapEvery = Int(LinkBudget.snapshotEveryTicks)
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
                    unreliable += try size(.snapshot(frame), UInt64(tick))
                case .delta(let delta):
                    unreliable += try size(.snapshotDelta(delta), UInt64(tick))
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
            reliablePerSecond: Int((Double(reliable) / seconds).rounded())
        )
    }
}
