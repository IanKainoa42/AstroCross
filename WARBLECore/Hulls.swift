import Foundation
import simd

/// Every hull on the grid. Hulls are cosmetic: every ship collides as the same
/// circle, so a Bulwark and a Lancet take a rail the same way.
public enum Hull: String, Codable, CaseIterable, Sendable, Identifiable {
    case lancet, anvil, manta, kestrel
    case bulwark, wraith, hornet, comet

    public var id: String { rawValue }

    /// Grid order. The pilot flies the first; the field takes the rest in turn,
    /// so no two ships on the grid read as twins.
    public static func forCar(_ index: Int) -> Hull {
        allCases[((index % allCases.count) + allCases.count) % allCases.count]
    }

    public var spec: HullSpec { HullCatalog.spec(for: self) }
}

public struct HullDetail: Equatable, Sendable {
    public var points: [SIMD2<Double>]
    public var closed: Bool

    public init(_ points: [SIMD2<Double>], closed: Bool) {
        self.points = points
        self.closed = closed
    }
}

/// Ship-frame geometry, +y toward the nose.
public struct HullOutline: Equatable, Sendable {
    public var silhouette: [SIMD2<Double>]
    public var details: [HullDetail]

    public init(silhouette: [SIMD2<Double>], details: [HullDetail]) {
        self.silhouette = silhouette
        self.details = details
    }

    /// Every hull stays inside this box.
    public static let envelope = (minX: -22.0, maxX: 22.0, minY: -19.0, maxY: 30.0)
}

public struct HullSpec: Equatable, Sendable {
    public var hull: Hull
    public var name: String
    /// Horizontal scale of the exhaust flame: needles burn tight, landers wide.
    public var exhaustWidth: Double
    public var outline: HullOutline
}

public enum HullCatalog {
    public static let all: [HullSpec] = Hull.allCases.map(spec(for:))

    public static func spec(for hull: Hull) -> HullSpec {
        switch hull {
        case .lancet: HullSpec(hull: hull, name: "Lancet", exhaustWidth: 0.75, outline: lancet)
        case .anvil: HullSpec(hull: hull, name: "Anvil", exhaustWidth: 1.9, outline: anvil)
        case .manta: HullSpec(hull: hull, name: "Manta", exhaustWidth: 1.3, outline: manta)
        case .kestrel: HullSpec(hull: hull, name: "Kestrel", exhaustWidth: 0.9, outline: kestrel)
        case .bulwark: HullSpec(hull: hull, name: "Bulwark", exhaustWidth: 2.1, outline: bulwark)
        case .wraith: HullSpec(hull: hull, name: "Wraith", exhaustWidth: 1.0, outline: wraith)
        case .hornet: HullSpec(hull: hull, name: "Hornet", exhaustWidth: 1.6, outline: hornet)
        case .comet: HullSpec(hull: hull, name: "Comet", exhaustWidth: 1.2, outline: comet)
        }
    }

    // MARK: Outlines

    private static func p(_ x: Double, _ y: Double) -> SIMD2<Double> { SIMD2(x, y) }

    static let lancet = HullOutline(
        silhouette: [
            p(0, 30), p(3.5, 14), p(7, 1), p(21, -16), p(14, -19), p(6, -11), p(0, -15),
            p(-6, -11), p(-14, -19), p(-21, -16), p(-7, 1), p(-3.5, 14),
        ],
        details: [HullDetail([p(0, 16), p(0, 4)], closed: false)]
    )

    static let anvil = HullOutline(
        silhouette: [
            p(-7, 26), p(7, 26), p(13, 12), p(11, -2), p(21, -4), p(22, -19), p(12, -19), p(9, -9),
            p(-9, -9), p(-12, -19), p(-22, -19), p(-21, -4), p(-11, -2), p(-13, 12),
        ],
        details: [HullDetail([p(0, 18), p(6, 13), p(6, 5), p(0, 0), p(-6, 5), p(-6, 13)], closed: true)]
    )

    static let manta = HullOutline(
        silhouette: [
            p(0, 24), p(5, 14), p(22, -10), p(22, -15), p(12, -13), p(6, -17), p(0, -11),
            p(-6, -17), p(-12, -13), p(-22, -15), p(-22, -10), p(-5, 14),
        ],
        details: [HullDetail([p(0, 15), p(3, 8), p(0, 1), p(-3, 8)], closed: true)]
    )

    static let kestrel = HullOutline(
        silhouette: [
            p(0, 30), p(4, 18), p(5, -2), p(21, 6), p(22, 0), p(6, -14), p(9, -19), p(0, -15),
            p(-9, -19), p(-6, -14), p(-22, 0), p(-21, 6), p(-5, -2), p(-4, 18),
        ],
        details: [HullDetail([p(0, 20), p(0, 8)], closed: false)]
    )

    static let bulwark = HullOutline(
        silhouette: [
            p(-11, 26), p(11, 26), p(15, 20), p(16, -4), p(20, -8), p(20, -19), p(10, -19), p(8, -12),
            p(-8, -12), p(-10, -19), p(-20, -19), p(-20, -8), p(-16, -4), p(-15, 20),
        ],
        details: [
            HullDetail([p(-4, 17), p(4, 17), p(4, 10), p(-4, 10)], closed: true),
            HullDetail([p(-8, 22), p(-8, -6)], closed: false),
            HullDetail([p(8, 22), p(8, -6)], closed: false),
        ]
    )

    static let wraith = HullOutline(
        silhouette: [
            p(0, 30), p(6, 14), p(19, 2), p(21, -6), p(10, -9), p(7, -19), p(0, -13),
            p(-7, -19), p(-10, -9), p(-21, -6), p(-19, 2), p(-6, 14),
        ],
        details: [HullDetail([p(-7, 5), p(0, 12), p(7, 5)], closed: false)]
    )

    static let hornet = HullOutline(
        silhouette: [
            p(0, 26), p(6, 14), p(7, 2), p(13, 4), p(21, 2), p(21, -19), p(13, -19), p(13, -6),
            p(7, -8), p(4, -13), p(0, -10), p(-4, -13), p(-7, -8), p(-13, -6), p(-13, -19),
            p(-21, -19), p(-21, 2), p(-13, 4), p(-7, 2), p(-6, 14),
        ],
        details: [HullDetail([p(0, 16), p(3.5, 14), p(3.5, 10), p(0, 8), p(-3.5, 10), p(-3.5, 14)], closed: true)]
    )

    static let comet = HullOutline(
        silhouette: [
            p(0, 24), p(8, 21), p(13, 15), p(15, 9), p(13, 2), p(10, -3), p(20, -19), p(11, -19),
            p(5, -12), p(3, -14), p(0, -19), p(-3, -14), p(-5, -12), p(-11, -19), p(-20, -19),
            p(-10, -3), p(-13, 2), p(-15, 9), p(-13, 15), p(-8, 21),
        ],
        details: [HullDetail([p(0, 16), p(3.5, 14.5), p(5, 11), p(3.5, 7.5), p(0, 6), p(-3.5, 7.5), p(-5, 11), p(-3.5, 14.5)], closed: true)]
    )
}
