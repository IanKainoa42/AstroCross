import Foundation
import Testing
@testable import WARBLECore

@Suite("Wear packet caps")
struct WearPacketCapTests {
    @Test("A large rail delta is sliced under the cap; the rest follows")
    func largeRailDeltaFitsThenAppliesInTwoSends() {
        let count = 400
        let current = RailDeformation(left: Array(repeating: 0.2, count: count),
                                      right: Array(repeating: 0.1, count: count),
                                      revision: 3)
        let full = RailSnapshot(current)
        #expect(full.reservedWireBytes > RailSnapshot.reservedByteCap)

        let (first, firstLeftover) = full.fitting()
        #expect(firstLeftover)
        #expect(first.reservedWireBytes <= RailSnapshot.reservedByteCap)
        #expect(!first.indices.isEmpty)
        #expect(first.indices.count < full.indices.count)

        var sent = first.applied(to: RailDeformation(sampleCount: count))
        var leftover = firstLeftover
        var packets = 1
        while leftover {
            let remainder = RailSnapshot(current, since: sent)
            #expect(!remainder.isEmpty)
            let next: RailSnapshot
            (next, leftover) = remainder.fitting()
            #expect(next.reservedWireBytes <= RailSnapshot.reservedByteCap)
            sent = next.applied(to: sent)
            packets += 1
            #expect(packets <= 8)
        }
        for (got, want) in zip(sent.left, current.left) {
            #expect(abs(got - want) <= 1e-5)
        }
        for (got, want) in zip(sent.right, current.right) {
            #expect(abs(got - want) <= 1e-5)
        }
    }

    @Test("A small rail delta is sent whole")
    func smallRailDeltaHasNoLeftover() {
        let rails = RailDeformation(left: [0.2, 0, 0], right: [0, 0, 0.1], revision: 1)
        let (packet, leftover) = RailSnapshot(rails).fitting()
        #expect(!leftover)
        #expect(packet.indices.count == 2)
        #expect(packet.reservedWireBytes <= RailSnapshot.reservedByteCap)
    }

    @Test("A large rut delta is sliced under the cap; the rest follows")
    func largeRutDeltaFitsThenAppliesInTwoSends() {
        let sampleCount = 80
        let bins = sampleCount * TrackRutMap.binCount
        let current = TrackRutMap(sampleCount: sampleCount,
                                  wear: Array(repeating: 0.8, count: bins),
                                  revision: 4)
        let full = RutSnapshot(current)
        #expect(full.reservedWireBytes > RutSnapshot.reservedByteCap)

        let (first, leftover) = full.fitting()
        #expect(leftover)
        #expect(first.reservedWireBytes <= RutSnapshot.reservedByteCap)

        let blank = TrackRutMap(sampleCount: sampleCount)
        let afterFirst = first.applied(to: blank)
        let remainder = RutSnapshot(current, since: afterFirst)
        #expect(!remainder.isEmpty)
        let reconstructed = remainder.applied(to: afterFirst)
        #expect(reconstructed.wear.count == current.wear.count)
        for (got, want) in zip(reconstructed.wear, current.wear) {
            #expect(abs(got - want) <= RutSnapshot.fullWear / RutSnapshot.fullLevel)
        }
    }

    @Test("Capped rail and rut cadence stays clearly under the reliable budget")
    func cappedCadenceStaysUnderBudget() {
        let railsPerSecond = Int((1.0 / 0.25).rounded())
        let rutsPerSecond = Int((1.0 / RutSnapshot.interval).rounded())
        let peak = railsPerSecond * RailSnapshot.reservedByteCap
            + rutsPerSecond * RutSnapshot.reservedByteCap
        #expect(peak <= 12_288, "peak reserved wear \(peak) should stay well under 16 KB/s")
        #expect(peak < 16_384)
    }
}
