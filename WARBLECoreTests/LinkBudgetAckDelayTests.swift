import Foundation
import Testing
@testable import WARBLECore

/// Build 133's logs: an eight-car host sent every snapshot as a ~665 B
/// keyframe (19.5 KB/s) because the one keyframe in flight was replaced
/// before its ack came back. These tests fly an eight-car field at 30 Hz
/// through the real stream, codec and inbox with the ack delayed, and hold
/// the host to the 16 KB/s budget -- and the guest to the host's state.
@Suite("Link budget with delayed acks")
struct LinkBudgetAckDelayTests {
    private static let snapshotsPerSecond = 30.0
    private static let seconds = 20.0

    /// Twenty seconds of an eight-car race, one snapshot per 33 ms, flown once
    /// and reused by every case.
    private static let field: [RaceSnapshot] = {
        let tuning = TrackTuningSnapshot(
            trackID: TrackCatalog.contains("crossover") ? "crossover" : TrackCatalog.defaultID,
            rivalCount: 7
        )
        var engine = TrackEngine(track: tuning.track, configuration: tuning.configuration, laps: 3, pilots: 2)
        let dt = engine.configuration.stepDuration
        let warmup = Int((engine.configuration.stagingSeconds + engine.configuration.countdownSeconds + 1) / dt)
        for tick in 0 ..< warmup {
            engine.step(inputs: [
                0: PlayerInput(tick: UInt64(tick), torque: 0.2, thrust: true),
                1: PlayerInput(tick: UInt64(tick), torque: -0.3, thrust: true),
            ])
        }
        var snapshots: [RaceSnapshot] = []
        let every = Int(LinkBudget.snapshotEveryTicks)
        for tick in 0 ..< Int(seconds / dt) {
            engine.step(inputs: [
                0: PlayerInput(tick: engine.state.tick, torque: sin(Double(tick) / 8), thrust: true, fire: tick % 40 == 0),
                1: PlayerInput(tick: engine.state.tick, torque: cos(Double(tick) / 9), thrust: true),
            ])
            if tick % every == 0 {
                snapshots.append(RaceSnapshot(engine.state, race: 1, inputTicks: [1: engine.state.tick]))
            }
        }
        return snapshots
    }()

    private struct Result {
        var cars = 0
        var bytesPerSecond = 0.0
        var keyframes = 0
        var deltas = 0
        var keyframeBytes = 0
        var deltaBytes = 0
        var unbased = 0
        var wrong = 0
        var applied = 0
        var maximumBaseAge = 0
        var skipped = 0
        /// Snapshots in the first second, before any ack could have landed.
        var firstSecondKeyframes = 0

        var kilobytesPerSecond: Double { bytesPerSecond / 1024 }
    }

    private enum Event {
        case toGuest(Data, isKeyframe: Bool)
        case toHost(tick: UInt64)
    }

    /// A deterministic coin for the loss cases.
    private struct Coin {
        var state: UInt64 = 0x9E37_79B9_7F4A_7C15
        mutating func lost(_ chance: Double) -> Bool {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Double(state >> 33) / Double(1 << 31) < chance
        }
    }

    /// `roundTrip` is host-to-guest-and-back: half each way. `loss` drops that
    /// share of every packet in both directions.
    private func fly(roundTripMilliseconds: Double, loss: Double = 0, paced: Bool = true) throws -> Result {
        let codec = WireCodec()
        let oneWay = roundTripMilliseconds / 2000
        let interval = 1 / Self.snapshotsPerSecond
        var stream = SnapshotStream()
        var inbox = SnapshotInbox()
        var gate = AuthoritativeSnapshotGate()
        var coin = Coin()
        var queue: [(due: Double, order: Int, event: Event)] = []
        var order = 0
        var result = Result()
        var wire = 0
        var truth: [UInt64: RaceSnapshot] = [:]
        var keyTicks: [UInt64] = []

        func post(_ event: Event, at due: Double) {
            order += 1
            queue.append((due, order, event))
        }
        func deliver(upTo now: Double) throws {
            while let at = queue.indices.filter({ queue[$0].due <= now }).min(by: {
                (queue[$0].due, queue[$0].order) < (queue[$1].due, queue[$1].order)
            }) {
                let item = queue.remove(at: at)
                switch item.event {
                case .toHost(let tick):
                    stream.acknowledged(tick)
                case .toGuest(let data, _):
                    guard case let payload = try codec.decode(data).payload else { continue }
                    switch payload {
                    case .snapshot(let keyframe):
                        guard gate.accept(tick: keyframe.tick) else { continue }
                        _ = inbox.receiveKeyframe(keyframe)
                        if !coin.lost(loss) { post(.toHost(tick: keyframe.tick), at: item.due + oneWay) }
                        result.applied += 1
                    case .snapshotDelta(let delta):
                        guard let applied = inbox.receiveDelta(delta) else {
                            result.unbased += 1
                            continue
                        }
                        guard gate.accept(tick: applied.tick) else { continue }
                        result.applied += 1
                        let expected = try #require(truth[applied.tick])
                        if !Self.matches(applied, expected) { result.wrong += 1 }
                    default:
                        break
                    }
                }
            }
        }

        for (index, snapshot) in Self.field.enumerated() {
            let now = Double(index) * interval
            try deliver(upTo: now)
            truth[snapshot.tick] = snapshot
            result.cars = snapshot.carCount
            let packet = paced ? stream.nextWithinBudget(from: snapshot) : stream.next(from: snapshot)
            switch packet {
            case nil:
                result.skipped += 1
            case .keyframe(let frame)?:
                let encoded = try codec.encodeUnreliableSnapshot(sequence: UInt64(index), frame)
                result.keyframes += 1
                if now < 1 { result.firstSecondKeyframes += 1 }
                result.keyframeBytes += encoded.data.count
                wire += encoded.data.count
                keyTicks.append(frame.tick)
                if !coin.lost(loss) { post(.toGuest(encoded.data, isKeyframe: true), at: now + oneWay) }
            case .delta(let delta)?:
                let data = try codec.encode(WireEnvelope(sequence: UInt64(index), payload: .snapshotDelta(delta)))
                result.deltas += 1
                result.deltaBytes += data.count
                wire += data.count
                if let base = stream.baseTick, let at = Self.field.firstIndex(where: { $0.tick == base }) {
                    result.maximumBaseAge = max(result.maximumBaseAge, index - at)
                }
                if !coin.lost(loss) { post(.toGuest(data, isKeyframe: false), at: now + oneWay) }
            }
        }
        try deliver(upTo: Double(Self.field.count) * interval + 1)
        result.bytesPerSecond = Double(wire) / (Double(Self.field.count) * interval)
        return result
    }

    private static func matches(_ got: RaceSnapshot, _ want: RaceSnapshot) -> Bool {
        guard got.tick == want.tick, got.race == want.race, got.phase == want.phase,
              got.cars.count == want.cars.count, got.inputTicks == want.inputTicks,
              got.bolts == want.bolts, got.ropes == want.ropes, got.finishOrder == want.finishOrder
        else { return false }
        for index in got.cars.indices {
            // A delta carries each field to within half a step of its scale.
            let scale = SnapshotDelta.scales[index % RaceSnapshot.fieldsPerCar]
            // A base an hour old would also carry that error again; the
            // keyframe is exact, so one rounding is all there is.
            if abs(got.cars[index] - want.cars[index]) > 0.51 / scale + 1e-5 { return false }
        }
        return true
    }

    private func report(_ label: String, _ r: Result) {
        let n = max(1, r.keyframes + r.deltas)
        print("""
            LINKBUDGET \(label): \(String(format: "%.1f", r.kilobytesPerSecond)) KB/s \
            key \(r.keyframes) (avg \(r.keyframes > 0 ? r.keyframeBytes / r.keyframes : 0)B) \
            delta \(r.deltas) (avg \(r.deltas > 0 ? r.deltaBytes / r.deltas : 0)B) \
            overall \((r.keyframeBytes + r.deltaBytes) / n)B base age max \(r.maximumBaseAge) \
            unbased \(r.unbased) wrong \(r.wrong)
            """)
    }

    @Test("An eight-car host stays in budget at every ack delay, and the guest rebuilds what it sent",
          arguments: [0.0, 40.0, 80.0, 150.0, 300.0])
    func ackDelaySweep(roundTrip: Double) throws {
        let r = try fly(roundTripMilliseconds: roundTrip)
        report("rtt \(Int(roundTrip))ms", r)
        #expect(r.cars == 8)
        #expect(r.bytesPerSecond <= Double(LinkBudget.bytesPerSecond), "OUT \(r.bytesPerSecond) B/s at \(roundTrip) ms")
        #expect(r.unbased == 0, "every delta's base is a keyframe the guest holds")
        #expect(r.wrong == 0, "a rebuilt snapshot equals the host's")
        #expect(r.deltas > r.keyframes, "deltas carry the stream, not keyframes")
        #expect(r.applied >= Self.field.count - 12, "no snapshot is lost to the policy")
        if roundTrip <= 150 {
            #expect(r.kilobytesPerSecond < 12, "realistic round trips cost about 11 KB/s, got \(r.kilobytesPerSecond)")
        }
    }

    @Test("Lost keyframes, deltas and acks never leave a delta without its base")
    func lossNeverStrandsADelta() throws {
        for roundTrip in [40.0, 150.0] {
            let r = try fly(roundTripMilliseconds: roundTrip, loss: 0.08)
            report("rtt \(Int(roundTrip))ms loss 8%", r)
            #expect(r.unbased == 0, "an unacked keyframe is never a base")
            #expect(r.wrong == 0)
            #expect(r.bytesPerSecond <= Double(LinkBudget.bytesPerSecond))
        }
    }

    /// Build 150, race 9 (SHARKBAIT): the guest's acks took longer than the
    /// ring's 16 snapshots (about 530 ms) to come back, so the keyframe being
    /// acked had always been replaced and every snapshot went out as a
    /// keyframe: KEY 150 DELTA 0, OUT 13-20 KB/s on a 16 KB/s link.
    @Test("A link slower than the ring used to flood with keyframes; the paced host stays in budget and recovers to deltas",
          arguments: [600.0, 1000.0, 1500.0, 2000.0])
    func slowAcksNeverFlood(roundTrip: Double) throws {
        let flood = try fly(roundTripMilliseconds: roundTrip, paced: false)
        report("UNPACED rtt \(Int(roundTrip))ms", flood)
        #expect(flood.deltas == 0, "build 150 never got a delta based at \(roundTrip) ms")
        #expect(flood.bytesPerSecond > Double(LinkBudget.bytesPerSecond), "the old policy floods the link")

        let r = try fly(roundTripMilliseconds: roundTrip)
        report("PACED rtt \(Int(roundTrip))ms", r)
        #expect(r.bytesPerSecond <= Double(LinkBudget.bytesPerSecond), "OUT \(r.bytesPerSecond) B/s at \(roundTrip) ms")
        #expect(r.firstSecondKeyframes <= Int(Self.snapshotsPerSecond) / SnapshotStream.minimumKeyframeGap + 1,
                "\(r.firstSecondKeyframes) keyframes in the first second")
        #expect(r.deltas > r.keyframes, "once the first ack lands the stream is deltas, not keyframes")
        #expect(r.unbased == 0 && r.wrong == 0)
    }

    @Test("A lossy slow link stays in budget and never strands a delta")
    func slowLossyLinkStaysInBudget() throws {
        for roundTrip in [800.0, 1500.0] {
            let r = try fly(roundTripMilliseconds: roundTrip, loss: 0.1)
            report("PACED rtt \(Int(roundTrip))ms loss 10%", r)
            #expect(r.bytesPerSecond <= Double(LinkBudget.bytesPerSecond), "OUT \(r.bytesPerSecond) B/s")
            #expect(r.unbased == 0 && r.wrong == 0)
        }
    }

    @Test("With no acks at all the stream is keyframes only, the old worst case")
    func noAcksMeansKeyframes() throws {
        var stream = SnapshotStream()
        for snapshot in Self.field.prefix(40) {
            // The unpaced policy; the host's own is `nextWithinBudget`.
            guard case .keyframe = stream.next(from: snapshot) else {
                Issue.record("nothing was acked, so every packet must be a keyframe"); return
            }
        }
    }

    @Test("The ring holds the newest keyframes and a base is always inside it")
    func ringBoundsTheBase() {
        var stream = SnapshotStream()
        var inbox = SnapshotInbox()
        for (index, snapshot) in Self.field.prefix(200).enumerated() {
            switch stream.next(from: snapshot) {
            case .keyframe(let frame):
                _ = inbox.receiveKeyframe(frame)
                // Acks arrive three snapshots late.
                if index >= 3 { stream.acknowledged(stream.ringTicks.last ?? frame.tick) }
            case .delta(let delta):
                #expect(inbox.hasBase(for: delta))
                #expect(stream.ringTicks.contains(delta.baseTick))
            }
            #expect(stream.ringTicks.count <= SnapshotStream.ringSize)
        }
    }
}
