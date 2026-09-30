import simd

/// Speed closing the gap, independent of the sliding motion along a hull.
enum ShipContactSeverity {
    static func speed(relativeVelocity: SIMD2<Double>, normal: SIMD2<Double>) -> Double {
        max(0, simd_dot(relativeVelocity, normal))
    }
}
