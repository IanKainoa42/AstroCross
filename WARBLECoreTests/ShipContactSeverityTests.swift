import Testing
import simd
@testable import WARBLECore

struct ShipContactSeverityTests {
    @Test func scrapeUsesClosingComponent() {
        #expect(ShipContactSeverity.speed(relativeVelocity: SIMD2(0.1, 8), normal: SIMD2(1, 0)) == 0.1)
    }
    @Test func separatingOverlapIsHarmless() {
        #expect(ShipContactSeverity.speed(relativeVelocity: SIMD2(-2, 0), normal: SIMD2(1, 0)) == 0)
    }
    @Test func sharedVelocityDoesNotChangeSeverity() {
        let a = SIMD2(2.0, 1), b = SIMD2(-1.0, 3), shift = SIMD2(4.0, -2), n = SIMD2(1.0, 0)
        #expect(ShipContactSeverity.speed(relativeVelocity: a-b, normal: n) == ShipContactSeverity.speed(relativeVelocity: (a+shift)-(b+shift), normal: n))
    }
    @Test(arguments: [0.0, 0.2, 0.8, 1.5, 3.0]) func directSeverity(speed: Double) {
        #expect(ShipContactSeverity.speed(relativeVelocity: SIMD2(speed, 0), normal: SIMD2(1, 0)) == speed)
    }
    @Test func theRearEnderTakesTheHurt() {
        // a (behind) at 3 runs into b ahead at 2, both heading +x: b pulls away.
        let (rear, front) = TrackEngine.rammerShares(a: SIMD2(3, 0), b: SIMD2(2, 0), normal: SIMD2(1, 0), penalty: 0.75)
        #expect(rear == 1.75 && front == 0.25)
        let (left, right) = TrackEngine.rammerShares(a: SIMD2(1, 0), b: SIMD2(-1, 0), normal: SIMD2(1, 0), penalty: 0.75)
        #expect(left == 1 && right == 1)
    }
}
