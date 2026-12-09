import Foundation
import Testing
@testable import WARBLECore

@Suite("Shared input delay")
struct SharedInputDelayTests {
    @Test func applyTickIsSamplePlusD() {
        #expect(SharedInputDelay.applyTick(forSampleTick: 10, delay: 8) == 18)
        #expect(SharedInputDelay.sampleTick(forApplyTick: 18, delay: 8) == 10)
        #expect(SharedInputDelay.sampleTick(forApplyTick: 3, delay: 8) == 0)
        #expect(SharedInputDelay.applyTick(forSampleTick: 10, delay: 0) == 10)
        #expect(SharedInputDelay.sampleTick(forApplyTick: 10, delay: 0) == 10)
        #expect(SharedInputDelay.applyTick(forSampleTick: 4, delay: -3) == 4)
    }

    @Test func hostAndGuestPayTheSameDelay() {
        // Same sample, flown at the same apply tick on both boards.
        let delay = 8
        let sample = PlayerInput(tick: 40, torque: 0.5, thrust: true, fire: true)
        let apply = SharedInputDelay.applyTick(forSampleTick: sample.tick, delay: delay)
        #expect(apply == 48)

        var hostBuffer = RemoteInputBuffer()
        let hostAccepted = hostBuffer.accept(sample, at: 0)
        #expect(hostAccepted)
        let hostPad = hostBuffer.input(
            forTick: SharedInputDelay.sampleTick(forApplyTick: apply, delay: delay),
            at: 0,
            expiringAfter: 1
        )
        #expect(hostPad?.tick == sample.tick)
        #expect(hostPad?.torque == sample.torque)
        #expect(hostPad?.thrust == true)
        #expect(hostPad?.fire == true)

        var history = InputHistory()
        let recorded = history.record(sample)
        #expect(recorded)
        let guestSample = history.sample(at: SharedInputDelay.sampleTick(forApplyTick: apply, delay: delay))
        #expect(guestSample?.tick == sample.tick)
        #expect(guestSample?.torque == sample.torque)
        #expect(guestSample?.hasSamePackedPad(as: sample) == true)
    }

    @Test func lateInputAppliesAtTheNextTickAndIsCounted() {
        let delay = 8
        // Host has already flown tick 20. Sample 10 was due at 18.
        let hostApplyTick: UInt64 = 20
        let sample = PlayerInput(tick: 10, torque: -0.25, thrust: true)
        #expect(SharedInputDelay.isLate(sampleTick: 10, hostApplyTick: hostApplyTick, delay: delay))
        #expect(!SharedInputDelay.isLate(sampleTick: 13, hostApplyTick: hostApplyTick, delay: delay))

        var buffer = RemoteInputBuffer()
        let acceptedLate = buffer.accept(sample, at: 1)
        #expect(acceptedLate)
        var late = 0
        if SharedInputDelay.isLate(sampleTick: sample.tick, hostApplyTick: hostApplyTick, delay: delay) {
            late += 1
        }
        #expect(late == 1)

        // Next host step is 21; lookup of sample 21-8=13 holds the late pad.
        let nextApply: UInt64 = 21
        let held = buffer.input(
            forTick: SharedInputDelay.sampleTick(forApplyTick: nextApply, delay: delay),
            at: 1,
            expiringAfter: 1
        )
        #expect(held != nil)
        #expect(held?.torque == sample.torque)
        #expect(held?.thrust == true)
    }

    @Test func autoDelayClampsToAbout50to100ms() {
        #expect(SharedInputDelay.targetTicks(rttMilliseconds: 0) == SharedInputDelay.minimumAutoTicks)
        #expect(SharedInputDelay.targetTicks(rttMilliseconds: 80) == 8)
        #expect(SharedInputDelay.milliseconds(forTicks: 6) == 50)
        #expect(SharedInputDelay.milliseconds(forTicks: 12) == 100)
        #expect(SharedInputDelay.targetTicks(rttMilliseconds: 160) == SharedInputDelay.maximumAutoTicks)
        #expect(SharedInputDelay.targetTicks(rttMilliseconds: 180) == SharedInputDelay.maximumAutoTicks)
        #expect(SharedInputDelay.targetTicks(rttMilliseconds: 10_000) == SharedInputDelay.maximumAutoTicks)
        #expect(SharedInputDelay.resolvedTicks(policy: .auto, rttMilliseconds: 80) == 8)
        #expect(SharedInputDelay.resolvedTicks(policy: .fixed(0), rttMilliseconds: 80) == 0)
        #expect(SharedInputDelay.resolvedTicks(policy: .fixed(8), rttMilliseconds: 0) == 8)
        #expect(SharedInputDelay.resolvedTicks(policy: .fixed(99), rttMilliseconds: 0) == 8)
        #expect(SharedInputDelay.resolvedTicks(policy: .fixed(-2), rttMilliseconds: 0) == 0)
        #expect(SharedInputDelay.Policy(storage: "auto") == .auto)
        #expect(SharedInputDelay.Policy(storage: "3") == .fixed(3))
        #expect(SharedInputDelay.Policy(storage: "99") == .fixed(8))
        #expect(SharedInputDelay.Policy(storage: "bogus") == .off)
    }

    @Test func midRaceStepsAreHysteresisDamped() {
        #expect(SharedInputDelay.stepped(from: 8, toward: 8) == nil)
        #expect(SharedInputDelay.stepped(from: 8, toward: 9) == nil)
        #expect(SharedInputDelay.stepped(from: 8, toward: 7) == nil)
        #expect(SharedInputDelay.stepped(from: 8, toward: 10) == 9)
        #expect(SharedInputDelay.stepped(from: 8, toward: 6) == 7)
        #expect(SharedInputDelay.adjustInterval == 1.0)
        // Hysteresis stops one tick short of the target: 8→11 toward 12.
        var current = 8
        var steps = 0
        while let next = SharedInputDelay.stepped(from: current, toward: 12) {
            current = next
            steps += 1
        }
        #expect(steps == 3)
        #expect(current == 11)
    }

    @Test func goAndInputDelayRoundTripAndAgree() throws {
        let codec = WireCodec()
        var tuning = TrackTuningSnapshot.defaults
        tuning.trackID = "oval"
        let series = GrandPrix(rounds: 4, cars: 2)
        let go = WirePayload.go(race: 3, tuning: tuning, series: series, inputDelayTicks: 8)
        let delayed = WirePayload.inputDelay(ticks: 7)

        let goBack = try codec.decode(codec.encode(WireEnvelope(sequence: 1, payload: go)))
        let delayBack = try codec.decode(codec.encode(WireEnvelope(sequence: 2, payload: delayed)))
        #expect(goBack.payload == go)
        #expect(delayBack.payload == delayed)
        if case let .go(_, _, _, ticks) = goBack.payload {
            #expect(ticks == 8)
        } else {
            Issue.record("GO did not decode with inputDelayTicks")
        }
        if case let .inputDelay(ticks) = delayBack.payload {
            #expect(ticks == 7)
        } else {
            Issue.record("inputDelay did not decode")
        }
        #expect(WireEnvelope.currentVersion == OnlineVersions.formatVersion)
    }

    @Test func hostFairnessUsesTheSameApplyTickForEveryCar() {
        let delay = 6
        var hostPads: [UInt64: PlayerInput] = [:]
        var guestPads: [UInt64: PlayerInput] = [:]
        for sampleTick in 1 ... 20 {
            let pad = PlayerInput(tick: UInt64(sampleTick), torque: Double(sampleTick) / 20, thrust: sampleTick % 2 == 0)
            hostPads[UInt64(sampleTick)] = pad
            guestPads[UInt64(sampleTick)] = pad
        }
        for apply in 1 ... 26 {
            let sampleAt = SharedInputDelay.sampleTick(forApplyTick: UInt64(apply), delay: delay)
            let host = hostPads[sampleAt]
            let guest = guestPads[sampleAt]
            #expect(host?.torque == guest?.torque, "apply \(apply) sample \(sampleAt)")
            #expect(host?.thrust == guest?.thrust, "apply \(apply) sample \(sampleAt)")
        }
    }

    @Test func acknowledgerReportsTheSampleTickWhenDelayIsOn() {
        var acknowledger = InputAcknowledger()
        for hostTick in 1 ... 20 {
            let sample = SharedInputDelay.sampleTick(forApplyTick: UInt64(hostTick), delay: 8)
            let pad = PlayerInput(tick: sample, torque: 0, thrust: true)
            acknowledger.step(inputs: [0: pad], hostTick: UInt64(hostTick), delay: 8)
            #expect(acknowledger.applied[0] == sample, "host \(hostTick)")
        }
        // D = 0 still walks a held pad forward with the host clock.
        var held = InputAcknowledger()
        let stale = PlayerInput(tick: 3, torque: 0, thrust: true)
        for hostTick in 1 ... 10 {
            held.step(inputs: [0: stale], hostTick: UInt64(hostTick), delay: 0)
        }
        #expect(held.applied[0] == 10)
    }

    @Test func autoDelayUsesSmoothedJitterAndAHigherFloor() {
        #expect(SharedInputDelay.minimumAutoTicks == 8)
        #expect(SharedInputDelay.milliseconds(forTicks: 8) == 67)
        // 80 ms RTT, no jitter: 40 + 20 = 60 ms → 8 ticks (the new floor).
        #expect(SharedInputDelay.targetTicks(rttMilliseconds: 80, jitterMilliseconds: 0) == 8)
        // Additive jitter: 40 + 20 + 20 = 80 ms → 10 ticks.
        #expect(SharedInputDelay.targetTicks(rttMilliseconds: 80, jitterMilliseconds: 20) == 10)
        #expect(SharedInputDelay.targetTicks(rttMilliseconds: 80, jitterMilliseconds: 40) == 12)
        #expect(SharedInputDelay.resolvedTicks(policy: .auto, rttMilliseconds: 0, jitterMilliseconds: 0) == 8)
        #expect(SharedInputDelay.resolvedTicks(policy: .fixed(3), rttMilliseconds: 0, jitterMilliseconds: 80) == 3)
    }

    @Test func midRaceDoesNotStepDownWhileLateIsHighOrDwellIsHeld() {
        #expect(SharedInputDelay.shouldHoldDelay(lateInputs: 19) == false)
        #expect(SharedInputDelay.shouldHoldDelay(lateInputs: 20) == true)
        #expect(SharedInputDelay.shouldHoldDelay(lateInputs: 315) == true)
        #expect(SharedInputDelay.stepped(from: 10, toward: 8, allowDown: false) == nil)
        #expect(SharedInputDelay.stepped(from: 8, toward: 10, allowDown: false) == 9)
        #expect(SharedInputDelay.stepDownInterval == 3.0)
        // A raw ping jump of two ticks still walks up one at a time.
        #expect(SharedInputDelay.stepped(from: 8, toward: 11, allowDown: true) == 9)
    }

    @Test func lateCountSkipsTicksAlreadyInTheBuffer() {
        let delay = 8
        let hostApplyTick: UInt64 = 40
        // Samples 20...25 were due at 28...33, all already flown.
        let firstWindow = (20...25).map { PlayerInput(tick: UInt64($0), torque: 0.2, thrust: true) }
        var buffer = RemoteInputBuffer()
        let firstAccepted = buffer.accept(firstWindow, at: 1)
        #expect(firstAccepted)
        let firstLate = SharedInputDelay.lateCount(
            in: firstWindow,
            skipping: [],
            hostApplyTick: hostApplyTick,
            delay: delay
        )
        #expect(firstLate == 6)

        // Next packet overlaps 22...25 and adds 26...29, also late.
        let secondWindow = (22...29).map { PlayerInput(tick: UInt64($0), torque: 0.3, thrust: true) }
        let recounted = SharedInputDelay.lateCount(
            in: secondWindow,
            skipping: [],
            hostApplyTick: hostApplyTick,
            delay: delay
        )
        #expect(recounted == 8)
        let unique = SharedInputDelay.lateCount(
            in: secondWindow,
            skipping: buffer.storedTicks,
            hostApplyTick: hostApplyTick,
            delay: delay
        )
        #expect(unique == 4)
        let secondAccepted = buffer.accept(secondWindow, at: 1.05)
        #expect(secondAccepted)
    }

    @Test func roundTripEstimatorSmoothsAndReportsJitter() {
        var rtt = RoundTripEstimator()
        #expect(rtt.milliseconds == nil)
        #expect(rtt.jitterMilliseconds == 0)
        rtt.record(50)
        #expect(rtt.milliseconds == 50)
        #expect(rtt.jitterMilliseconds == 0)
        rtt.record(150)
        #expect(rtt.milliseconds != nil)
        // EMA: 50 + (150-50)*0.2 = 70.
        #expect(abs((rtt.milliseconds ?? 0) - 70) < 0.001)
        #expect(rtt.jitterMilliseconds > 40)
        #expect(SharedInputDelay.targetTicks(
            rttMilliseconds: rtt.milliseconds ?? 0,
            jitterMilliseconds: rtt.jitterMilliseconds
        ) >= SharedInputDelay.minimumAutoTicks)
        rtt.reset()
        #expect(rtt.milliseconds == nil)
        #expect(rtt.samples.isEmpty)
    }
}
