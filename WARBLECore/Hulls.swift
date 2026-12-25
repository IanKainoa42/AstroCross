import Foundation
import simd

/// Every hull on the grid. Hulls are cosmetic: every ship collides as the same
/// circle, so a Rampart and a Javelin take a rail the same way. That is what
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

    /// The bot who always flies this hull: the same name every race, on
    /// every board, so a rival is someone you know by their ship.
    public var botName: String {
        switch self {
        case .lancet: "DART"
        case .anvil: "MULE"
        case .manta: "SKATE"
        case .kestrel: "SHRIKE"
        case .bulwark: "RAMPART"
        case .wraith: "MIRAGE"
        case .hornet: "SCARAB"
        case .comet: "NOVA"
        }
    }

    /// The bot name of `car` on a grid flying `hulls`. A field bigger than
    /// the catalogue flies a hull twice: the second bot on it is II, then III.
    public static func botName(ofCar car: Int, hulls: [Hull]) -> String {
        guard hulls.indices.contains(car) else { return "BOT \(car)" }
        let hull = hulls[car]
        let earlier = hulls[..<car].filter { $0 == hull }.count
        let numerals = ["", " II", " III", " IV", " V"]
        return hull.botName + (earlier < numerals.count ? numerals[earlier] : " \(earlier + 1)")
    }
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

public struct HullDetail: Codable, Equatable, Sendable {
    public var points: [SIMD2<Double>]
    public var closed: Bool

    public init(_ points: [SIMD2<Double>], closed: Bool) {
        self.points = points
        self.closed = closed
    }
}

/// Ship-frame geometry, +y toward the nose.
public struct HullOutline: Codable, Equatable, Sendable {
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

    /// Names, outlines and flame widths come from `Ships.json`, shared with
    /// ASTROSPIKE and edited in its Ship Workshop; who may fly a hull stays
    /// here, so the workshop can never make a premium hull free.
    public static func spec(for hull: Hull) -> HullSpec {
        guard let spec = specs[hull] else { fatalError("No spec for \(hull)") }
        return spec
    }

    private static let specs: [Hull: HullSpec] = Dictionary(uniqueKeysWithValues: Hull.allCases.map { hull in
        let design = ShipDesigns.design(for: hull)
        let spec = HullSpec(
            hull: hull, name: design.name, role: design.role, blurb: design.blurb,
            availability: availability(for: hull), exhaustWidth: design.exhaustWidth, outline: design.outline
        )
        return (hull, spec)
    })

    private static func availability(for hull: Hull) -> HullAvailability {
        switch hull {
        case .lancet, .anvil, .manta, .kestrel: .free
        case .bulwark, .wraith, .hornet, .comet: .premium(productID: productID(for: hull))
        }
    }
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

/// Orthographic view of a solid hull banking about the road tangent.
/// The slope vector points uphill in ship coordinates, in radians.
public struct HullBank: Sendable {
    // Visual model units. With a 3 m reference hull, 0.16 units is 1 cm.
    public static let clearance = 0.16
    public static let nozzleHeight = 5.5
    public static let visualScale = 1.13

    public static func deckHeight(_ p: SIMD2<Double>) -> Double {
        let nose = max(0, p.y - 4) / 26
        let wing = max(0, abs(p.x) - 8) / 14
        return clearance + max(1.5, 15 - 13 * nose - 8 * wing)
    }

    public let uphill: SIMD2<Double>
    private let foreshortening: Double
    private let sine: Double

    public init(slope: SIMD2<Double>) {
        let angle = simd_length(slope)
        uphill = angle > 0 ? slope / angle : .zero
        foreshortening = 1 - cos(angle)
        sine = sin(angle)
    }

    /// Rotate the uphill and vertical components, keeping the tangent fixed.
    public func project(_ point: SIMD2<Double>, z: Double = 0) -> SIMD2<Double> {
        point - uphill * (simd_dot(point, uphill) * foreshortening + z * sine)
    }
}
