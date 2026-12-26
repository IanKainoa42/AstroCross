import Foundation

/// The places a part bolts on. Same slots as `docs/hull-mods-plan.md`, plus
/// the ones that are only ever looks.
public enum HullMount: String, Codable, CaseIterable, Sendable, Identifiable {
    case wings, jets, armor, nose, tail, canopy, magnets

    public var id: String { rawValue }
    /// Bolted on in left and right pairs, so it can be flown on one side only.
    public var isPaired: Bool { self == .wings || self == .jets || self == .magnets }
    /// The part every hull carries until something else is bolted on.
    public var stock: HullPart { HullPartCatalog.parts(for: self)[0] }
}

public struct HullPart: Equatable, Sendable, Identifiable {
    public var id: String
    public var mount: HullMount
    public var name: String
    /// Stock on this mount is a bare hull: nothing to size or move.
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
    ]

    private static let byMount = Dictionary(grouping: all, by: \.mount)
    public static func parts(for mount: HullMount) -> [HullPart] { byMount[mount] ?? [] }
}

/// One mount's part and how it is fitted. Lengths are in the hull outline's
/// units, angles in degrees; a pair is set once and mirrored.
public struct PartFit: Codable, Equatable, Sendable {
    public enum Sides: String, Codable, CaseIterable, Sendable { case both, left, right }

    public static let sizes = 0.5 ... 1.8
    public static let outs = -8.0 ... 8.0
    public static let alongs = -12.0 ... 12.0
    public static let ups = -5.0 ... 8.0
    public static let angles = -60.0 ... 60.0

    public var part: String
    public var size = 1.0
    /// Away from the centre line on a pair, to the right on a single part.
    public var out = 0.0
    /// Toward the nose.
    public var along = 0.0
    public var up = 0.0
    /// Swung flat, like a wing swept back.
    public var turn = 0.0
    /// Wing tips up on wings, front up on anything else.
    public var tilt = 0.0
    public var sides = Sides.both

    public init(part: String) { self.part = part }

    /// Any field a build was saved without reads as untouched.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        part = try c.decode(String.self, forKey: .part)
        func value(_ key: CodingKeys, _ range: ClosedRange<Double>, _ stock: Double) throws -> Double {
            min(range.upperBound, max(range.lowerBound, try c.decodeIfPresent(Double.self, forKey: key) ?? stock))
        }
        size = try value(.size, Self.sizes, 1)
        out = try value(.out, Self.outs, 0)
        along = try value(.along, Self.alongs, 0)
        up = try value(.up, Self.ups, 0)
        turn = try value(.turn, Self.angles, 0)
        tilt = try value(.tilt, Self.angles, 0)
        sides = (try? c.decodeIfPresent(Sides.self, forKey: .sides)) ?? .both
    }
}

/// A named set of parts on a hull. Looks only: nothing in the simulation or
/// on the wire reads one.
public struct HullBuild: Codable, Equatable, Sendable, Identifiable {
    public var id: UUID
    public var name: String
    public var hull: Hull
    /// Keyed by mount name, so a mount this version has never heard of is
    /// carried along instead of losing the build.
    private var fits: [String: PartFit] = [:]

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
        fits = try c.decodeIfPresent([String: PartFit].self, forKey: .fits) ?? [:]
    }

    public subscript(mount: HullMount) -> PartFit {
        get { fits[mount.rawValue] ?? PartFit(part: mount.stock.id) }
        set { fits[mount.rawValue] = newValue }
    }

    /// The part on a mount; one that no longer exists reads as stock.
    public func part(on mount: HullMount) -> HullPart {
        let id = self[mount].part
        return HullPartCatalog.parts(for: mount).first { $0.id == id } ?? mount.stock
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
