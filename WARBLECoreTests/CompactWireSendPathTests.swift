import Foundation
import Testing
@testable import WARBLECore

@Suite("Compact send path")
struct CompactWireSendPathTests {
    private let ac28: [UInt8] = [0x41, 0x43, 0x32, 0x38]

    @Test func everyCompactPacketRoundTripsThroughEgress() async throws {
        let held = (0 ..< LinkBudget.inputWindowTicks).map {
            PlayerInput(tick: 900 + UInt64($0), torque: 0.5, thrust: true, fire: false, gear: 3).quantized()
        }
        let payloads: [WirePayload] = [
            .input(seat: 1, race: 2, values: held),
            .snapshotAck(tick: 12_345),
            .ping(nanoseconds: 9_001),
            .pong(nanoseconds: 9_001),
        ]
        let egress = WireEgress()
        let codec = WireCodec()
        for (index, payload) in payloads.enumerated() {
            let envelope = WireEnvelope(sequence: UInt64(index + 1), payload: payload)
            let outcome = await egress.encodeEnvelope(envelope)
            #expect(outcome.error == nil, "encode failed for \(payloadLabel(payload)): \(outcome.error ?? "nil")")
            guard case .envelope(let data) = outcome.product else {
                Issue.record("send path rejected \(payloadLabel(payload))")
                continue
            }
            #expect(data.starts(with: ac28), "\(payloadLabel(payload)) was not AC28 (\(data.count) B)")
            let decoded = try codec.decode(data)
            #expect(decoded.payload == envelope.payload, "\(payloadLabel(payload)) did not round-trip")
            #expect(decoded.sequence == envelope.sequence)
        }
    }

    @Test func aGappedInputWindowEncodesTheContiguousSuffixNotMalformed() async throws {
        // Same pattern as a snapshot clock jump: stale ticks, then a leap.
        var window: [PlayerInput] = (0 ..< LinkBudget.inputWindowTicks).map {
            PlayerInput(tick: 10 + UInt64($0), torque: 0.25, thrust: true).quantized()
        }
        window.append(PlayerInput(tick: 400, torque: 0.8, thrust: true, fire: true).quantized())
        window.append(PlayerInput(tick: 401, torque: 0.8, thrust: true, fire: false).quantized())

        let sanitized = GuestInputWindow.sanitized(window)
        #expect(sanitized.map(\.tick) == [400, 401])

        let envelope = WireEnvelope(
            sequence: 88,
            payload: .input(seat: 1, race: 1, values: window)
        )
        let egress = WireEgress()
        let outcome = await egress.encodeEnvelope(envelope)
        #expect(outcome.error == nil, "gapped window was rejected as \(outcome.error ?? "nil")")
        guard case .envelope(let data) = outcome.product else {
            Issue.record("send path produced no envelope bytes")
            return
        }
        #expect(data.starts(with: ac28))
        let decoded = try WireCodec().decode(data)
        guard case let .input(_, _, values) = decoded.payload else {
            Issue.record("expected input payload")
            return
        }
        #expect(values.map(\.tick) == [400, 401])
        #expect(values[0].fire)
        #expect(!values[1].fire)
    }

    @Test func duplicateTicksKeepTheLatestAndStayContiguous() throws {
        let older = PlayerInput(tick: 50, torque: 0, thrust: false).quantized()
        let newer = PlayerInput(tick: 50, torque: 1, thrust: true, fire: true).quantized()
        let next = PlayerInput(tick: 51, torque: 1, thrust: true).quantized()
        let run = GuestInputWindow.sanitized([older, newer, next])
        #expect(run.map(\.tick) == [50, 51])
        #expect(run[0].fire)
        let data = try WireCodec().encode(WireEnvelope(sequence: 1, payload: .input(seat: 0, race: 1, values: [older, newer, next])))
        #expect(data.starts(with: ac28))
        let decoded = try WireCodec().decode(data)
        guard case let .input(_, _, values) = decoded.payload else {
            Issue.record("expected input")
            return
        }
        #expect(values.map(\.tick) == [50, 51])
        #expect(values[0].fire)
    }

    @Test func anEmptyInputStillRefusesToEncode() {
        #expect(throws: WireProtocolError.malformed) {
            try WireCodec().encode(WireEnvelope(sequence: 1, payload: .input(seat: 0, race: 1, values: [])))
        }
    }

    @Test func resumeFlushSendsEvenWhenTheHeartbeatIsNotDue() {
        #expect(GuestInputWindow.shouldSend(now: 10.01, lastSentAt: 10.0, edge: false, flush: true))
        #expect(GuestInputWindow.shouldSend(now: 10.0, lastSentAt: 0, edge: false, flush: false))
        #expect(!GuestInputWindow.shouldSend(now: 10.01, lastSentAt: 10.0, edge: false, flush: false))
        #expect(GuestInputWindow.shouldSend(now: 10.0 + LinkBudget.inputSendInterval + 0.0001, lastSentAt: 10.0, edge: false, flush: false))
        #expect(GuestInputWindow.shouldSend(now: 10.01, lastSentAt: 10.0, edge: true, flush: false))
    }

    @Test func aSeededWindowHeartbeatsAfterTheStepLoopStops() {
        let held = PlayerInput(tick: 0, torque: 0.4, thrust: true, fire: true).quantized()
        let seeded = GuestInputWindow.seeded([], held: held, tick: 777)
        #expect(seeded.count == 1)
        #expect(seeded[0].tick == 777)
        #expect(seeded[0].fire)
        #expect(seeded[0].thrust)
        let data = try? WireCodec().encode(WireEnvelope(sequence: 3, payload: .input(seat: 1, race: 4, values: seeded)))
        #expect(data != nil)
        #expect(data?.starts(with: ac28) == true)
    }

    @Test func aClockJumpThenFreshPadsEncodeThroughTheSendPath() async throws {
        var pads: [PlayerInput] = (1 ... 24).map {
            PlayerInput(tick: UInt64($0), torque: 0, thrust: true).quantized()
        }
        // Snapshot jumps the clock to 500; future pads are dropped, then
        // the guest appends at the new tick, the same way TrackSession does.
        let live: UInt64 = 500
        pads.removeAll { $0.tick > live }
        pads = GuestInputWindow.sanitized(pads)
        pads.append(PlayerInput(tick: live, torque: 0.2, thrust: true).quantized())
        pads.append(PlayerInput(tick: live + 1, torque: 0.2, thrust: true).quantized())
        let window = GuestInputWindow.seeded(pads, held: pads.last!, tick: live + 1)
        #expect(window.map(\.tick) == [500, 501])

        let outcome = await WireEgress().encodeEnvelope(
            WireEnvelope(sequence: 9, payload: .input(seat: 1, race: 1, values: window))
        )
        #expect(outcome.error == nil, "clock-jump window was rejected as \(outcome.error ?? "nil")")
        guard case .envelope(let data) = outcome.product else {
            Issue.record("clock-jump window was rejected on the send path")
            return
        }
        #expect(data.starts(with: ac28))
    }

    @Test func aOneTickTrailingRunStillEncodesAndDecodes() throws {
        let pad = PlayerInput(tick: 900, torque: 0.5, thrust: true, fire: true).quantized()
        let data = try WireCodec().encode(WireEnvelope(sequence: 1, payload: .input(seat: 1, race: 1, values: [pad])))
        #expect(data.starts(with: ac28))
        let decoded = try WireCodec().decode(data)
        guard case let .input(_, _, values) = decoded.payload else {
            Issue.record("expected input")
            return
        }
        #expect(values.map(\.tick) == [900])
        #expect(values[0].fire)
    }

    @Test func aClockJumpDropsTheStaleRunAndLatchesAnUnackedFire() {
        var old = (1 ... 24).map {
            PlayerInput(tick: UInt64($0), torque: 0.2, thrust: true).quantized()
        }
        old[19].fire = true // tick 20, not yet acked
        let held = PlayerInput(tick: 0, torque: 0.2, thrust: true).quantized()
        let window = GuestInputWindow.prepared(old, held: held, tick: 500)
        #expect(window.map(\.tick) == [500], "stale 1...24 should not ship after a jump to 500")
        #expect(window[0].fire, "the unacked fire on tick 20 must ride the new clock")
        #expect(window[0].thrust)
    }

    @Test func anAlreadyAckedFireIsNotReplayedOnAJump() {
        let old = (1 ... 24).map {
            PlayerInput(tick: UInt64($0), torque: 0, thrust: true, fire: $0 == 20).quantized()
        }
        let held = PlayerInput(tick: 0, torque: 0, thrust: true).quantized()
        let window = GuestInputWindow.prepared(old, held: held, tick: 500, acknowledgedTick: 24)
        #expect(window.map(\.tick) == [500])
        #expect(!window[0].fire)
    }

    @Test func alreadyAppliedTicksAreTrimmedFromTheWindow() {
        let pads = (1 ... 24).map {
            PlayerInput(tick: UInt64($0), torque: 0.1, thrust: true, fire: $0 == 24).quantized()
        }
        let held = pads.last!
        let window = GuestInputWindow.prepared(pads, held: held, tick: 24, acknowledgedTick: 20)
        #expect(window.map(\.tick) == Array(21 ... 24).map(UInt64.init))
        #expect(window.last?.fire == true)
    }

    @Test func sendFailureLoggingBurstsThenRateLimits() {
        #expect(GuestInputWindow.shouldLogFailure(count: 1, now: 0, lastLoggedAt: nil))
        #expect(GuestInputWindow.shouldLogFailure(count: 3, now: 0.1, lastLoggedAt: 0))
        #expect(!GuestInputWindow.shouldLogFailure(count: 4, now: 1, lastLoggedAt: 0))
        #expect(!GuestInputWindow.shouldLogFailure(count: 30, now: 4.9, lastLoggedAt: 0))
        #expect(GuestInputWindow.shouldLogFailure(count: 31, now: 5, lastLoggedAt: 0))
        #expect(GuestInputWindow.shouldLogFailure(count: 100, now: 10, lastLoggedAt: 5))
    }

    @Test func theHostKeepsTheFirstPadWhenCompactAndPlistShareATick() throws {
        var buffer = RemoteInputBuffer()
        let compact = PlayerInput(tick: 500, torque: 0.2, thrust: true, fire: false).quantized()
        let later = PlayerInput(tick: 500, torque: 0.9, thrust: true, fire: true).quantized()
        let firstAdded = buffer.accept([compact], at: 1)
        let secondAdded = buffer.accept([later], at: 2)
        #expect(firstAdded)
        #expect(!secondAdded)
        let flown = buffer.input(forTick: 500, at: 2, expiringAfter: 1)
        #expect(flown?.fire == false)
        #expect(flown?.hasSamePackedPad(as: compact) == true)
    }

    @Test func randomTickWindowsNeverFailTheSendPath() async throws {
        var state: UInt64 = 42
        func rand(_ n: UInt64) -> UInt64 {
            state = state &* 1_664_525 &+ 1_013_904_223
            return n == 0 ? 0 : state % n
        }
        let egress = WireEgress()
        let codec = WireCodec()
        var nonempty = 0
        for caseIndex in 0 ..< 400 {
            let count = Int(rand(41))
            let base = rand(50_000)
            var values: [PlayerInput] = []
            values.reserveCapacity(count)
            for _ in 0 ..< count {
                values.append(
                    PlayerInput(
                        tick: base &+ rand(80),
                        torque: Double(Int(rand(21))) / 10 - 1,
                        thrust: rand(2) == 0,
                        fire: rand(7) == 0,
                        rope: rand(7) == 0,
                        gear: Int(rand(5))
                    )
                )
            }
            if values.count > 1 {
                for i in values.indices {
                    values.swapAt(i, Int(rand(UInt64(values.count))))
                }
            }
            let expected = GuestInputWindow.sanitized(values)
            let envelope = WireEnvelope(
                sequence: UInt64(caseIndex + 1),
                payload: .input(seat: 1, race: 2, values: values)
            )
            if expected.isEmpty {
                #expect(throws: WireProtocolError.malformed) {
                    try codec.encode(envelope)
                }
                let outcome = await egress.encodeEnvelope(envelope)
                #expect(outcome.product == nil)
                continue
            }
            nonempty += 1
            let outcome = await egress.encodeEnvelope(envelope)
            #expect(outcome.error == nil, "case \(caseIndex) failed as \(outcome.error ?? "nil")")
            guard case .envelope(let data) = outcome.product else {
                Issue.record("case \(caseIndex) produced no envelope")
                continue
            }
            #expect(data.starts(with: ac28), "case \(caseIndex) was not AC28")
            let decoded = try codec.decode(data)
            guard case let .input(_, _, got) = decoded.payload else {
                Issue.record("case \(caseIndex) did not decode as input")
                continue
            }
            #expect(got.map(\.tick) == expected.map(\.tick), "case \(caseIndex) ticks")
            for (a, b) in zip(got, expected.map { $0.quantized() }) {
                #expect(a.hasSamePackedPad(as: b), "case \(caseIndex) tick \(a.tick) pad mismatch")
            }
        }
        #expect(nonempty > 100)
    }

        private func payloadLabel(_ payload: WirePayload) -> String {
        switch payload {
        case .input: "input"
        case .snapshotAck: "snapshotAck"
        case .ping: "ping"
        case .pong: "pong"
        default: "other"
        }
    }
}
