import Foundation
import simd
import Testing
@testable import WARBLECore

@Suite struct CombinedBumpingTests {
    private static func lean(burning: Bool) -> (a: Double, b: Double) {
        let c = TrackTuningSnapshot.defaults.configuration
        var a = CarState(position: .zero, heading: 0.5, sampleIndex: 0)
        var b = CarState(position: SIMD2(0, c.shipRadius * 2), heading: 0, sampleIndex: 0)
        a.velocity = SIMD2(1, 0.2)
        b.velocity = SIMD2(1, 0)
        a.thrusting = burning
        for _ in 0 ..< 30 {
            let relative = a.velocity - b.velocity, closing = simd_dot(relative, SIMD2(0, 1))
            guard closing > 0 else { break }
            TrackEngine.shipContactPush(&a, &b, normal: SIMD2(0, 1), relativeVelocity: relative, closing: closing, configuration: c)
        }
        return (a.velocity.y, b.velocity.y)
    }

    @Test func defaultsCombineBullyAndGrapple() {
        let c = TrackTuningSnapshot.defaults.configuration
        #expect(c.shipBrace == 4)
        #expect(c.shipPaintDrag == 8)
        #expect(c.shipLeanRate == 24)
        #expect(c.shipRearSpinSoft == 0.06)
    }

    @Test func burningShoulderMovesTheRival() {
        let touch = Self.lean(burning: true)
        #expect(touch.b > 0.12)
        #expect(Self.lean(burning: false).b < touch.b)
    }
}