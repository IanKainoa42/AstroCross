import Foundation

/// The places a part bolts on. Same slots as `docs/hull-mods-plan.md`, plus
/// the ones that are only ever looks.
public enum HullMount: String, Codable, CaseIterable, Sendable, Identifiable {
    case wings, jets, armor, nose, tail, canopy, magnets, gun, lasso

    /// A weapon mount is where a shot really leaves the hull, not a look.
    public var isWeapon: Bool { self == .gun || self == .lasso }

    public var id: String { rawValue }
    /// The part every hull carries until something else is bolted on.
    public var stock: HullPart { HullPartCatalog.parts(for: self)[0] }
}

public struct HullPart: Equatable, Sendable, Identifiable {
    public var id: String
    public var mount: HullMount
    public var name: String
    /// Stock on this mount is a bare hull.
    public var isBare = false

    public var isStock: Bool { id == mount.stock.id }
}

/// Every part there is, stock first on each mount. Wing, jet and plate IDs
/// are the mods plan's own, so handling can be hung on them later.
public enum HullPartCatalog {
    public static let all: [HullPart] = [
        HullPart(id: "wing_stock", mount: .wings, name: "None", isBare: true),
        HullPart(id: "wing_keel", mount: .wings, name: "Keel"),
        HullPart(id: "wing_glide", mount: .wings, name: "Glide"),
        HullPart(id: "wing_razor", mount: .wings, name: "Razor"),
        HullPart(id: "wing_gyro", mount: .wings, name: "Gyro"),
        HullPart(id: "jet_stock", mount: .jets, name: "Stock"),
        HullPart(id: "jet_torch", mount: .jets, name: "Torch"),
        HullPart(id: "jet_cruise", mount: .jets, name: "Cruise"),
        HullPart(id: "jet_sip", mount: .jets, name: "Sip"),
        HullPart(id: "jet_afterburner", mount: .jets, name: "Afterburner"),
        HullPart(id: "jet_vector", mount: .jets, name: "Vector"),
        HullPart(id: "plate_stock", mount: .armor, name: "None", isBare: true),
        HullPart(id: "plate_bumper", mount: .armor, name: "Bumper"),
        HullPart(id: "plate_weave", mount: .armor, name: "Weave"),
        HullPart(id: "plate_soak", mount: .armor, name: "Soak"),
        HullPart(id: "plate_needle", mount: .armor, name: "Needle"),
        HullPart(id: "nose_stock", mount: .nose, name: "None", isBare: true),
        HullPart(id: "nose_ram", mount: .nose, name: "Ram"),
        HullPart(id: "nose_lance", mount: .nose, name: "Lance"),
        HullPart(id: "nose_prongs", mount: .nose, name: "Prongs"),
        HullPart(id: "tail_stock", mount: .tail, name: "None", isBare: true),
        HullPart(id: "tail_fin", mount: .tail, name: "Fin"),
        HullPart(id: "tail_twin", mount: .tail, name: "Twin"),
        HullPart(id: "tail_spoiler", mount: .tail, name: "Spoiler"),
        HullPart(id: "canopy_stock", mount: .canopy, name: "Stock"),
        HullPart(id: "canopy_long", mount: .canopy, name: "Long"),
        HullPart(id: "canopy_tandem", mount: .canopy, name: "Tandem"),
        HullPart(id: "canopy_visor", mount: .canopy, name: "Visor"),
        HullPart(id: "magnet_stock", mount: .magnets, name: "Stock"),
        HullPart(id: "magnet_disc", mount: .magnets, name: "Disc"),
        HullPart(id: "magnet_sled", mount: .magnets, name: "Sled"),
        HullPart(id: "gun_stock", mount: .gun, name: "Nose", isBare: true),
        HullPart(id: "gun_left", mount: .gun, name: "Left wing"),
        HullPart(id: "gun_right", mount: .gun, name: "Right wing"),
        HullPart(id: "lasso_stock", mount: .lasso, name: "Nose", isBare: true),
        HullPart(id: "lasso_left", mount: .lasso, name: "Left wing"),
        HullPart(id: "lasso_right", mount: .lasso, name: "Right wing"),
    ]

    private static let byMount = Dictionary(grouping: all, by: \.mount)
    public static func parts(for mount: HullMount) -> [HullPart] { byMount[mount] ?? [] }
}

/// A named set of parts on a hull. Looks only: nothing in the simulation
/// reads one, and only `parts` rides the wire.
public struct HullBuild: Codable, Equatable, Sendable, Identifiable {
    public var id: UUID
    public var name: String
    public var hull: Hull
    /// Keyed by mount name, so a mount this version has never heard of is
    /// carried along instead of losing the build. Build 187 also saved a size
    /// and angles in here; they are ignored.
    private var fits: [String: Bolted] = [:]

    private struct Bolted: Codable, Equatable, Sendable { var part: String }

    public init(id: UUID = UUID(), name: String, hull: Hull) {
        self.id = id
        self.name = name
        self.hull = hull
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        hull = (try? c.decode(Hull.self, forKey: .hull)) ?? .default
        fits = try c.decodeIfPresent([String: Bolted].self, forKey: .fits) ?? [:]
    }

    /// The part on a mount; one that no longer exists reads as stock.
    public func part(on mount: HullMount) -> HullPart {
        let id = fits[mount.rawValue]?.part
        return HullPartCatalog.parts(for: mount).first { $0.id == id } ?? mount.stock
    }

    /// Every part fits one way only (Ian 2026-12-25): no sizing, no turning.
    public mutating func bolt(_ part: HullPart) { fits[part.mount.rawValue] = Bolted(part: part.id) }

    /// The IDs of every look that is not stock, in mount order: all another
    /// board is told. The build's name and id stay on this device. Weapon
    /// mounts are left out: online every shot leaves the nose, so no board
    /// may draw one anywhere else.
    public var parts: [String] { fitted.filter { id in !HullPartCatalog.all.contains { $0.id == id && $0.mount.isWeapon } } }

    /// Everything that is not stock, weapon mounts too: a solo race's ship.
    public var fitted: [String] { HullMount.allCases.map { part(on: $0) }.filter { !$0.isStock }.map(\.id) }

    /// Which side a weapon leaves from: 1 the left wing, -1 the right, 0 the nose.
    public func side(of mount: HullMount) -> Double {
        let id = part(on: mount).id
        return id.hasSuffix("_left") ? 1 : id.hasSuffix("_right") ? -1 : 0
    }

    /// Another pilot's ship, from the IDs their board sent. An ID this build
    /// has never heard of is left off, and a mount takes one part.
    public init(hull: Hull, parts: [String]) {
        self.init(name: "", hull: hull)
        for mount in HullMount.allCases {
            if let part = HullPartCatalog.parts(for: mount).first(where: { parts.contains($0.id) }) { bolt(part) }
        }
    }
}

/// The workbench's saved builds and the one on the pilot's ship.
@MainActor
@Observable
public final class HullBuildStore {
    public static let shared = HullBuildStore()

    @ObservationIgnored private let defaults: UserDefaults
    private static let key = "warble.hullBuilds1"
    private static let equippedKey = "warble.hullBuildEquipped1"

    public private(set) var builds: [HullBuild]
    public private(set) var equippedID: UUID?

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        builds = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode([HullBuild].self, from: $0) } ?? []
        equippedID = defaults.string(forKey: Self.equippedKey).flatMap(UUID.init(uuidString:))
    }

    public var equipped: HullBuild? { builds.first { $0.id == equippedID } }

    /// Adds the build, or replaces the saved one with its id.
    public func save(_ build: HullBuild) {
        if let index = builds.firstIndex(where: { $0.id == build.id }) {
            guard builds[index] != build else { return }
            builds[index] = build
        } else {
            builds.append(build)
        }
        persist()
    }

    public func delete(_ id: UUID) {
        builds.removeAll { $0.id == id }
        if equippedID == id { equip(nil) }
        persist()
    }

    public func equip(_ id: UUID?) {
        equippedID = id
        defaults.set(id?.uuidString, forKey: Self.equippedKey)
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(builds) { defaults.set(data, forKey: Self.key) }
    }
}
