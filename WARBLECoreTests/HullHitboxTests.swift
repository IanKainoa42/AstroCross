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

    /// Ian 2026-12-30: "right now it's too big and you can't squeeze ... I want
    /// to intentionally touch and knock people off the edge."
    @Test func shipsTouchWhereTheirHullsAreDrawn() {
        let configuration = TrackTuningSnapshot.defaults.configuration, r = configuration.shipRadius
        func touching(_ a: CarState, _ b: CarState) -> Bool {
            let gap = TrackEngine.hullGap(a, b, configuration: configuration)
            return simd_length(gap.delta) < gap.reach
        }
        let me = car(at: .zero, heading: 0)
        #expect(!touching(me, car(at: SIMD2(0, 1.1 * r), heading: 0)), "abreast with a sliver of air must pass clean")
        #expect(touching(me, car(at: SIMD2(0, 0.95 * r), heading: 0)))
        #expect(touching(me, car(at: SIMD2(1.8 * r, 0), heading: 0)), "nose to tail")
        // Bolts and rails keep their own reach.
        #expect(configuration.hullWidth == 0.92)
    }

    @Test func aKnockOnTheTailsSideTurnsAShip() {
        let configuration = TrackTuningSnapshot.defaults.configuration, r = configuration.shipRadius
        func spin(at along: Double) -> Double {
            var me = car(at: SIMD2(along * r, -0.9 * r), heading: .pi / 2), other = car(at: .zero, heading: 0)
            me.velocity = SIMD2(0, 1.2)
            let gap = TrackEngine.hullGap(me, other, configuration: configuration)
            let normal = simd_normalize(gap.delta), relative = me.velocity - other.velocity
            TrackEngine.shipContactPush(&me, &other, normal: normal, relativeVelocity: relative, closing: simd_dot(relative, normal),
                                        armA: gap.armA, armB: gap.armB, configuration: configuration)
            #expect(other.velocity.y > 0.3, "and it is shoved aside")
            return other.spin
        }
        #expect(abs(spin(at: 0)) < 1e-6, "dead on the middle only pushes")
        #expect(abs(spin(at: -0.4)) > 0.5, "the tail swings")
    }

    @Test func nearestPointsOfCrossedPiecesMeet() {
        let (a, b) = TrackEngine.nearest(SIMD2(-1, 0), SIMD2(1, 0), SIMD2(0, -1), SIMD2(0, 1))
        #expect(simd_length(a - b) < 1e-12)
        let (c, d) = TrackEngine.nearest(SIMD2(0, 0), SIMD2(1, 0), SIMD2(3, 2), SIMD2(3, 5))
        #expect(c == SIMD2(1, 0))
        #expect(d == SIMD2(3, 2))
    }
}
