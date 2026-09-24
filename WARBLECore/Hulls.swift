import Foundation
import simd

/// Every hull on the grid. Hulls are cosmetic: every ship collides as the same
/// circle, so a Bulwark and a Lancet take a rail the same way. That is what
/// keeps online play fair and a hull unlock review-safe: nothing you buy
/// changes the physics.
public enum Hull: String, Codable, CaseIterable, Sendable, Identifiable {
    case lancet, anvil, manta, kestrel
    case bulwark, wraith, hornet, comet

    public var id: String { rawValue }

    /// The hull a fresh install flies, and the one a refunded pick falls back to.
    public static let `default`: Hull = .lancet

    /// Catalogue order for a car with no pilot behind it: the field takes the
    /// hulls in turn, so no two ships on the grid read as twins.
    public static func forCar(_ index: Int) -> Hull {
        allCases[((index % allCases.count) + allCases.count) % allCases.count]
    }

    /// The hull of every car on a grid of `cars`. Pilots fly what they chose;
    /// bots take the catalogue in order, skipping any hull a pilot is flying,
    /// so a pilot's silhouette is theirs alone and no two bots twin while the
    /// catalogue lasts. Bots fly premium hulls too: the field is the showroom.
    public static func grid(cars: Int, pilots: [Int: Hull]) -> [Hull] {
        let taken = Set(pilots.values)
        var spares = allCases.filter { !taken.contains($0) }
        if spares.isEmpty { spares = allCases }
        var next = 0
        return (0 ..< max(0, cars)).map { car in
            if let chosen = pilots[car] { return chosen }
            defer { next += 1 }
            return spares[next % spares.count]
        }
    }

    public var spec: HullSpec { HullCatalog.spec(for: self) }
}

/// How a hull is obtained. Premium hulls carry the StoreKit product identifier
/// that unlocks them. The app layer sells them (`HullStore`); the core only
/// knows which ones are for sale and who owns what (`HullEntitlements`).
public enum HullAvailability: Equatable, Sendable {
    case free
    case premium(productID: String)

    public var productID: String? {
        if case let .premium(productID) = self { return productID }
        return nil
    }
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

    public var fitsEnvelope: Bool {
        (silhouette + details.flatMap(\.points)).allSatisfy {
            $0.x >= Self.envelope.minX && $0.x <= Self.envelope.maxX
                && $0.y >= Self.envelope.minY && $0.y <= Self.envelope.maxY
        }
    }
}

public struct HullSpec: Equatable, Sendable {
    public var hull: Hull
    public var name: String
    /// One or two words for the hangar card.
    public var role: String
    public var blurb: String
    public var availability: HullAvailability
    /// Horizontal scale of the exhaust flame: needles burn tight, landers wide.
    public var exhaustWidth: Double
    public var outline: HullOutline

    public var isPremium: Bool { availability != .free }
}

public enum HullCatalog {
    public static let all: [HullSpec] = Hull.allCases.map(spec(for:))
    public static var free: [HullSpec] { all.filter { !$0.isPremium } }
    public static var premium: [HullSpec] { all.filter(\.isPremium) }

    /// Typed by hand into App Store Connect as well: a rename here without
    /// one there ships a hull nobody can buy. Pinned by `HullTests`.
    public static func productID(for hull: Hull) -> String {
        "com.ianrichardson.ASTRORACER.hull.\(hull.rawValue)"
    }

    public static func spec(for hull: Hull) -> HullSpec {
        switch hull {
        case .lancet:
            HullSpec(
                hull: hull, name: "Lancet", role: "Interceptor",
                blurb: "Raked needle nose, swept wings hooked forward at the tips, split tail. The original.",
                availability: .free, exhaustWidth: 0.75, outline: lancet
            )
        case .anvil:
            HullSpec(
                hull: hull, name: "Anvil", role: "Heavy lander",
                blurb: "Blunt chisel nose, boxy shoulders and two outboard engine pods hanging wide off the hull.",
                availability: .free, exhaustWidth: 1.9, outline: anvil
            )
        case .manta:
            HullSpec(
                hull: hull, name: "Manta", role: "Delta wing",
                blurb: "One broad blended wing with a notched trailing edge. Reads wide on the track, flies the same.",
                availability: .free, exhaustWidth: 1.3, outline: manta
            )
        case .kestrel:
            HullSpec(
                hull: hull, name: "Kestrel", role: "Forward-swept",
                blurb: "Wings that sweep the wrong way, rooted at the tail and reaching for the nose.",
                availability: .free, exhaustWidth: 0.9, outline: kestrel
            )
        case .bulwark:
            HullSpec(
                hull: hull, name: "Bulwark", role: "Armoured brick",
                blurb: "A shield plate for a nose, welded seams down the hull and skids for engines.",
                availability: .premium(productID: productID(for: hull)), exhaustWidth: 2.1, outline: bulwark
            )
        case .wraith:
            HullSpec(
                hull: hull, name: "Wraith", role: "Stealth kite",
                blurb: "Faceted diamond planform with a chevron canopy. Nothing on it is a curve.",
                availability: .premium(productID: productID(for: hull)), exhaustWidth: 1.0, outline: wraith
            )
        case .hornet:
            HullSpec(
                hull: hull, name: "Hornet", role: "Twin boom",
                blurb: "A short central pod slung between two long engine booms with a porthole up front.",
                availability: .premium(productID: productID(for: hull)), exhaustWidth: 1.6, outline: hornet
            )
        case .comet:
            HullSpec(
                hull: hull, name: "Comet", role: "Pod racer",
                blurb: "Round pressure pod on three raked fins. The friendliest silhouette in the hangar.",
                availability: .premium(productID: productID(for: hull)), exhaustWidth: 1.2, outline: comet
            )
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

// MARK: - Ownership

/// Which premium hulls this Apple Account owns. Free hulls are always
/// unlocked. StoreKit is the source of truth; this is the offline cache it
/// writes into, so a locked hull never needs a round trip to know it is
/// locked. Only StoreKit ever calls `lock` -- the cache never revokes on its
/// own, so a cold launch cannot strip a hull the pilot paid for.
@MainActor
@Observable
public final class HullEntitlements {
    public static let shared = HullEntitlements()

    @ObservationIgnored private let defaults: UserDefaults
    private static let key = "warble.unlockedHullProductIDs"

    public private(set) var unlockedProductIDs: Set<String>

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        unlockedProductIDs = Set(defaults.stringArray(forKey: Self.key) ?? [])
    }

    public func isUnlocked(_ hull: Hull) -> Bool {
        switch hull.spec.availability {
        case .free: true
        case let .premium(productID): unlockedProductIDs.contains(productID)
        }
    }

    public func unlock(productID: String) {
        guard !unlockedProductIDs.contains(productID) else { return }
        unlockedProductIDs.insert(productID)
        persist()
    }

    /// Refunded or family-sharing-revoked.
    public func lock(productID: String) {
        guard unlockedProductIDs.contains(productID) else { return }
        unlockedProductIDs.remove(productID)
        persist()
    }

    public func revokeAll() {
        unlockedProductIDs.removeAll()
        defaults.removeObject(forKey: Self.key)
    }

    private func persist() {
        defaults.set(unlockedProductIDs.sorted(), forKey: Self.key)
    }
}

/// The pilot's own hull pick, persisted. In Core so tests can drive it with a
/// scratch `UserDefaults` suite, and so the wire and the grid read the same
/// value the hangar writes.
@MainActor
@Observable
public final class PilotProfileStore {
    public static let shared = PilotProfileStore()

    @ObservationIgnored private let defaults: UserDefaults
    private static let key = "warble.pilotHull"

    public var selectedHull: Hull {
        didSet { defaults.set(selectedHull.rawValue, forKey: Self.key) }
    }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        selectedHull = defaults.string(forKey: Self.key).flatMap(Hull.init(rawValue:)) ?? .default
    }

    /// The hull this pilot actually flies: their pick while they own it, the
    /// default once a refund has taken it away. Never draw the pick alone --
    /// a locked hull on the grid is a hull the shop can't sell.
    public func flownHull(allowedBy entitlements: HullEntitlements) -> Hull {
        entitlements.isUnlocked(selectedHull) ? selectedHull : .default
    }
}
