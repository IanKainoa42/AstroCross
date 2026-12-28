import Foundation
import simd
import Testing
@testable import WARBLECore

@Suite struct BumpStyleTests {
    /// Ship a leans on b at a slow closing speed for a quarter second.
    private static func lean(_ style: BumpStyle, burning: Bool) -> (a: Double, b: Double) {
        var tuning = TrackTuningSnapshot.defaults
        tuning.bumpStyle = style == .stock ? nil : style.rawValue
        let c = tuning.configuration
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

    @Test func stockIsUntouched() {
        #expect(TrackTuningSnapshot.defaults.configuration.shipBrace == 0)
        #expect(TrackTuningSnapshot.defaults.configuration.shipLeanBounce == 0)
        let even = Self.lean(.stock, burning: true)
        #expect(abs(even.a + even.b - 0.2) < 1e-9)
    }

    @Test func aShoulderMovesTheRivalMoreThanStock() {
        let stock = Self.lean(.stock, burning: true), shoulder = Self.lean(.shoulder, burning: true), bully = Self.lean(.bully, burning: true)
        #expect(shoulder.b > stock.b + 0.02)
        #expect(bully.b > shoulder.b)
        // Off the gas a shoulder is only a lean.
        #expect(Self.lean(.shoulder, burning: false).b < shoulder.b)
    }

    @Test func aBumperBouncesASoftTouch() {
        let bumper = Self.lean(.bumper, burning: false)
        #expect(bumper.b > 0.18 && bumper.a < 0.02)
    }

    @Test func onlineFliesStock() {
        var tuning = TrackTuningSnapshot.defaults
        tuning.bumpStyle = BumpStyle.bully.rawValue
        #expect(OnlineSeating.locked(tuning).bumpStyle == nil)
    }
}
