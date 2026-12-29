import Foundation
import simd
import Testing
@testable import WARBLECore

@Suite struct HullHitboxTests {
    private func car(at position: SIMD2<Double>, heading: Double) -> CarState {
        var car = CarState(position: position, heading: heading, sampleIndex: 0)
        car.velocity = .zero
        return car
    }

    private var stretched: TrackConfiguration {
        var configuration = TrackConfiguration()
        configuration.hullLength = 1.1
        configuration.hullWidth = 0.92
        return configuration
    }

    @Test func aBareConfigurationIsTheOldCircle() {
        let configuration = TrackConfiguration()
        let a = car(at: .zero, heading: 0.4), b = car(at: SIMD2(0.2, 0.1), heading: 2)
        let gap = TrackEngine.hullGap(a, b, configuration: configuration)
        #expect(gap.delta == b.position - a.position)
        #expect(gap.reach == configuration.shipRadius * 2)
    }

    @Test func noseToTailReachesFurtherThanSideBySide() {
        let configuration = stretched, r = configuration.shipRadius
        // In line, nose to tail: they touch out to 2.2 radii between middles.
        let lead = car(at: SIMD2(2.1 * r, 0), heading: 0), chase = car(at: .zero, heading: 0)
        let inLine = TrackEngine.hullGap(chase, lead, configuration: configuration)
        #expect(simd_length(inLine.delta) < inLine.reach)
        // Abreast: 1.9 radii apart used to touch, and now passes clean.
        let beside = car(at: SIMD2(0, 1.9 * r), heading: 0)
        let abreast = TrackEngine.hullGap(chase, beside, configuration: configuration)
        #expect(simd_length(abreast.delta) > abreast.reach)
        #expect(1.9 * r < TrackConfiguration().shipRadius * 2)
    }

    @Test func nearestPointsOfCrossedPiecesMeet() {
        let (a, b) = TrackEngine.nearest(SIMD2(-1, 0), SIMD2(1, 0), SIMD2(0, -1), SIMD2(0, 1))
        #expect(simd_length(a - b) < 1e-12)
        let (c, d) = TrackEngine.nearest(SIMD2(0, 0), SIMD2(1, 0), SIMD2(3, 2), SIMD2(3, 5))
        #expect(c == SIMD2(1, 0))
        #expect(d == SIMD2(3, 2))
    }
}
