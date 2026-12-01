import Foundation
import Testing
@testable import WARBLECore

@Suite("Input window")
struct InputWindowTests {
    @Test func aHeldWindowRoundTripsAndStaysSmall() throws {
        let codec = WireCodec()
        let window = (0 ..< LinkBudget.inputWindowTicks).map {
            PlayerInput(tick: 500 + UInt64($0), torque: 0.25, thrust: true, fire: false, gear: 3).quantized()
        }
        let envelope = WireEnvelope(sequence: 7, payload: .input(seat: 1, race: 2, values: window))
        let data = try codec.encode(envelope)
        #expect(data.starts(with: [0x41, 0x43, 0x32, 0x38]))
        #expect(data.count < 48)
        #expect(try codec.decode(data) == envelope)
    }

    @Test func aLaunchReactionStaysOnItsTick() throws {
        let codec = WireCodec()
        var window = (0 ..< 8).map {
            PlayerInput(tick: 10 + UInt64($0), torque: 0, thrust: true).quantized()
        }
        window[3].launchReaction = Double(Float32(0.16))
        let data = try codec.encode(WireEnvelope(sequence: 1, payload: .input(seat: 2, race: 1, values: window)))
        let decoded = try codec.decode(data)
        guard case let .input(_, _, values) = decoded.payload else {
            Issue.record("expected input payload")
            return
        }
        #expect(values.count == 8)
        #expect(values[3].launchReaction == Double(Float32(0.16)))
        #expect(values[2].launchReaction == nil)
        #expect(values[4].launchReaction == nil)
    }

    @Test func theHostAppliesTheExactTickAndRepairsAFiveToTenPercentLoss() throws {
        try expectFiresSurvive(lossRate: 0.05, seed: 1)
        try expectFiresSurvive(lossRate: 0.10, seed: 2)
        try expectFiresSurvive(lossRate: 0.10, seed: 99)
    }

    @Test func aStreakOfDroppedPacketsIsRepairedByTheWindow() throws {
        let fireTicks: Set<UInt64> = [40]
        let samples = pads(through: 200, fireTicks: fireTicks)
        // Drop the packet that first carries the fire and the next four
        // (ticks 40, 44, 48, 52, 56). The packet at 60 still contains tick 40.
        let dropped = Set([9, 10, 11, 12, 13]) // packet index 0 is tick 4
        let applied = applyOnHost(samples: samples, dropPacket: { dropped.contains($0) })
        #expect(Set(applied) == fireTicks)
    }

    private func expectFiresSurvive(lossRate: Double, seed: UInt64) throws {
        let fireTicks: Set<UInt64> = [100, 250, 401, 800, 1195]
        let samples = pads(through: 1_200, fireTicks: fireTicks)
        var state = seed
        func rand() -> Double {
            state = state &* 1_664_525 &+ 1_013_904_223
            return Double(state % 10_000) / 10_000
        }
        var dropped = 0
        var sent = 0
        let applied = applyOnHost(samples: samples, dropPacket: { _ in
            sent += 1
            let drop = rand() < lossRate
            if drop { dropped += 1 }
            return drop
        })
        #expect(Set(applied) == fireTicks, "loss \(lossRate) seed \(seed): applied \(applied) dropped \(dropped)/\(sent)")
    }

    private func pads(through lastTick: UInt64, fireTicks: Set<UInt64>) -> [PlayerInput] {
        (1 ... lastTick).map { tick in
            PlayerInput(
                tick: tick,
                torque: 0.4,
                thrust: true,
                fire: fireTicks.contains(tick),
                gear: 3
            ).quantized()
        }
    }

    /// Packets go out every four ticks (30 Hz) with the last 24 samples.
    /// The host is 24 ticks behind, the length of the window, so a repaired
    /// drop still arrives before that tick is flown.
    private func applyOnHost(samples: [PlayerInput], dropPacket: (Int) -> Bool) -> [UInt64] {
        var buffer = RemoteInputBuffer()
        var fires: [UInt64] = []
        let step = 1.0 / 120.0
        let delay = LinkBudget.inputWindowTicks
        var packetIndex = 0
        let last = samples.last?.tick ?? 0
        for tick in 1 ... last + UInt64(delay) {
            if tick <= last, tick % 4 == 0 {
                let end = Int(tick)
                let start = max(0, end - LinkBudget.inputWindowTicks)
                let window = Array(samples[start ..< end])
                if !window.isEmpty, !dropPacket(packetIndex) {
                    buffer.accept(window, at: Double(tick) * step)
                }
                packetIndex += 1
            }
            let flown = tick > UInt64(delay) ? tick - UInt64(delay) : 0
            guard flown > 0 else { continue }
            let now = Double(tick) * step
            if let pad = buffer.input(forTick: flown, at: now, expiringAfter: 0.5), pad.fire {
                fires.append(flown)
            }
        }
        return fires
    }
}
