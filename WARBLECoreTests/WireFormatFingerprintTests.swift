import CryptoKit
import Foundation
import Testing
@testable import WARBLECore

/// Fingerprint of what must decode identically between boards: canonical fixture
/// payloads (plist and compact paths) plus snapshot-stream constants. Pinned to
/// `OnlineVersions.formatVersion` only — a shape change fails until you bump
/// `formatVersion` and add the new pin line.
@Suite("Wire format fingerprint") struct WireFormatFingerprintTests {
    /// One entry per **format** version. When this moves: bump
    /// `OnlineVersions.formatVersion` and ADD the new version's line. Never edit
    /// an existing line.
    static let pinnedWire: [UInt16: String] = [
        75: "1546ead6ee2ba7ab",
        // 79 re-seeded when the wire part became tuning-free (it used to hash the
        // tuning defaults). Wire byte unchanged; simulation pins 40-79 untouched.
        79: "49a1706139068fac",
        // 80: the race tuning carries the host's jump guidance.
        80: "847ca14a5c2de4c9",
        // berm-bowls-ruts' own 80 (before the merge): "ac284d64baa4ef11". Main's 80 stays above (keys can't repeat).
        81: "b4eabb6fe8801bdb",
        // 82: the race tuning carries the host's berm curve, berm speed and berm squish.
        82: "fa50a5e10021975f",
        // 83: `.display(maxFrameRate:)`, every board's display ceiling, said with the handshake.
        83: "246e872a7fd1a046",
        // 84: the race tuning carries the hull repair settings (repairPerRace, startHealthFloor, lapRepair, selfRepairRate).
        84: "42034fef9ec8d00b",
        // 85: the race tuning carries the host's berm carve and berm rebound (bermBowlCarve, bermBowlReturn).
        85: "ccce45d685279c47",
        // 86: the race tuning gains the rhythm pocket rebound (bermPocketReturn) and the berm pump (bermPump).
        86: "69d5ad71b1935fba",
        // 87: the race tuning gains the impact soak (impactSoak, impactSoft, impactHard).
        87: "9185ae3a0d4579aa",
        88: "307ee6eea78fdbd8",
        // 89: `.loaded(race:)`, each guest's word that its track has painted (the load gate).
        89: "6d03d2fc58f35a16",
        // 90: shared courses may carry bunker tooth styles, time warps, berm flare and jump walls (blueprint only; fixtures unchanged).
        90: "6d03d2fc58f35a16",
        // 91: a drawn inside berm may carry its own width (blueprint only; fixtures unchanged).
        91: "6d03d2fc58f35a16",
        92: "6d03d2fc58f35a16",
        // 93: the race tuning carries the experimental fuel rules, and snapshots carry each ship's ammo and fuel.
        93: "f5342292adc45bf0",
        // 94: snowboard carve tuning (carveEdgeBuild, carveScrub) and carveEdge on the snapshot.
        94: "1109db1c2dd6da2b",
        // 95: carveEdge on the snapshot in thousandths (0-2000, + 1000), so guest prediction follows the host's carve.
        95: "d065c1ec89da2954",
        // 96: a bolt's tumble left rides the top four bits of the sample word (fixtures carry no tumble, so unchanged).
        96: "d065c1ec89da2954",
        // 97: snapshots add grind tilt and fork/berm-airborne words per car.
        97: "078d8adbb9c7159f",
        98: "246a49a5048dfb10",
        // 99: `.profile` carries the workbench parts on a pilot's hull.
        99: "34e7bf5df45a31cd",
        // 100: no packet changed shape; edge bumpers became the host's setting, which an older build would drop.
        100: "34e7bf5df45a31cd",
        // 101: a snapshot's tilt word also carries the place handicap, in twelves.
        101: "34e7bf5df45a31cd",
        // 102: `.profile` carries the experimental control layout presets and gesture bindings.
        102: "92fa696277c6da86",
        // 103: no packet changed shape; the built-in roads are Ian's originals again, and a 102 board would draw other roads under the same names.
        103: "34e7bf5df45a31cd",
        // 104: the tuning snapshot carries the host's edge friction (`edgeRim`).
        104: "34e7bf5df45a31cd",
        // 105: no packet changed shape; a 104 board flies a shifted gear differently.
        105: "34e7bf5df45a31cd",
        // 106: shared courses may carry 3D Supercross vertical rhythm sections and snapshots pack vertical jump air.
        106: "34e7bf5df45a31cd",
        // 107: same shapes; keeps 231 boards (stalling gearbox, steep mounds) off the table.
        107: "34e7bf5df45a31cd",
        // 108: same shapes; keeps 234 boards (tiny rollers, powered flight) off the table.
        108: "34e7bf5df45a31cd",
        // 109: same shapes; keeps 235 boards (kinked fork side roads) off the table.
        109: "34e7bf5df45a31cd",
        // 110: a fork may carry a drawn path; older boards would drop it.
        110: "34e7bf5df45a31cd",
        // 111: a fork may be built from pieces (`laid`); older boards would bend it.
        111: "34e7bf5df45a31cd",
        // 112: a built fork that ends on its join is snapped to it (a Y piece's right arm).
        112: "34e7bf5df45a31cd",
        // 113: a fork Y with a road of its own (`second`); older boards would drop it.
        113: "34e7bf5df45a31cd",
        // 114: same shapes; keeps 240 boards (no perfect-shift thrust) off the table.
        114: "34e7bf5df45a31cd",
        // 115: guard rails on a course (`guardRails`); older boards would drop them.
        115: "34e7bf5df45a31cd",
        // 116: a berm stays on a Y along the wedge (same shapes on the wire; the road it lays differs).
        116: "34e7bf5df45a31cd",
        // 117: Genesis joins the built-ins (older boards do not have it); same shapes on the wire.
        117: "34e7bf5df45a31cd",
    ]
    static let pinnedSnapshots: [UInt16: String] = [
        75: "aff931b06674e1e5",
        79: "aff931b06674e1e5",
        80: "aff931b06674e1e5",
        81: "aff931b06674e1e5",
        82: "aff931b06674e1e5",
        83: "aff931b06674e1e5",
        84: "aff931b06674e1e5",
        85: "aff931b06674e1e5",
        86: "aff931b06674e1e5",
        87: "aff931b06674e1e5",
        88: "aff931b06674e1e5",
        89: "aff931b06674e1e5",
        90: "aff931b06674e1e5",
        91: "aff931b06674e1e5",
        92: "aff931b06674e1e5",
        93: "aff931b06674e1e5",
        94: "aff931b06674e1e5",
        95: "aff931b06674e1e5",
        96: "aff931b06674e1e5",
        97: "aff931b06674e1e5",
        98: "aff931b06674e1e5",
        99: "aff931b06674e1e5",
        // 100: no packet changed shape; edge bumpers became the host's setting, which an older build would drop.
        100: "aff931b06674e1e5",
        // 101: a snapshot's tilt word also carries the place handicap, in twelves.
        101: "aff931b06674e1e5",
        // 102: same snapshot stream constants as 101.
        102: "aff931b06674e1e5",
        103: "aff931b06674e1e5",
        // 104: the tuning snapshot carries the host's edge friction (`edgeRim`).
        104: "aff931b06674e1e5",
        // 105: no packet changed shape; a 104 board flies a shifted gear differently.
        105: "aff931b06674e1e5",
        // 106: same snapshot stream constants as 104.
        106: "aff931b06674e1e5",
        // 107: unchanged.
        107: "aff931b06674e1e5",
        // 108: same shapes; keeps 234 boards (tiny rollers, powered flight) off the table.
        108: "aff931b06674e1e5",
        // 109: same shapes; keeps 235 boards (kinked fork side roads) off the table.
        109: "aff931b06674e1e5",
        // 110: a fork may carry a drawn path; older boards would drop it.
        110: "aff931b06674e1e5",
        // 111: a fork may be built from pieces (`laid`); older boards would bend it.
        111: "aff931b06674e1e5",
        // 112: a built fork that ends on its join is snapped to it (a Y piece's right arm).
        112: "aff931b06674e1e5",
        // 113: a fork Y with a road of its own (`second`); older boards would drop it.
        113: "aff931b06674e1e5",
        // 114: same shapes; keeps 240 boards (no perfect-shift thrust) off the table.
        114: "aff931b06674e1e5",
        // 115: guard rails on a course (`guardRails`); older boards would drop them.
        115: "aff931b06674e1e5",
        // 116: a berm stays on a Y along the wedge (same shapes on the wire; the road it lays differs).
        116: "aff931b06674e1e5",
        // 117: Genesis joins the built-ins (older boards do not have it); same shapes on the wire.
        117: "aff931b06674e1e5",
    ]

    static let pinned: [UInt16: String] = [
        75: "411b4027f04d60a1",
        79: "c795c3a19f85f54a",
        80: "8d126967d886ad44",
        // berm-bowls-ruts' own 80 (before the merge): "621eae14d6960a7f". Main's 80 stays above (keys can't repeat).
        81: "e67b34016091f079",
        82: "70d5292a1287232e",
        83: "aac33e8ec516b3d1",
        84: "e373e536661f482f",
        85: "6d0ff0fdc183852b",
        86: "a3fac7af88d0480c",
        87: "da8e68886a9371f5",
        88: "39c872a7452659af",
        89: "509fcb51b05ef377",
        // 90: same fixtures as 89; the bump keeps builds that can't read the new course fields apart.
        90: "509fcb51b05ef377",
        // 91: same fixtures as 90; the bump keeps builds that can't read an inside berm's width apart.
        91: "509fcb51b05ef377",
        // 92: same fixtures as 91; the bump keeps builds that can't read a berm's top deck or rail pull apart.
        92: "509fcb51b05ef377",
        // 93: five bolts and five lassos a race, ammo and fuel on the snapshot, the fuel rules in the tuning.
        93: "526ef0866800a139",
        // 94: snowboard carve edge & scrub tuning, carveEdge on the snapshot.
        94: "6007f582fbffcc5c",
        // 95: carveEdge on the snapshot in thousandths.
        95: "d047f8311a4759f5",
        // 96: a bolt's tumble left rides the snapshot.
        96: "d047f8311a4759f5",
        // 97: grind and fork/berm-airborne on the snapshot.
        97: "b3013c2584ee33d3",
        98: "1c82cce3dc6ff943",
        99: "c394f4297567159e",
        // 100: no packet changed shape; edge bumpers became the host's setting, which an older build would drop.
        100: "c394f4297567159e",
        // 101: a snapshot's tilt word also carries the place handicap, in twelves.
        101: "c394f4297567159e",
        // 102: `.profile` carries the experimental control layout presets and gesture bindings.
        102: "3eb5cc8682aecfe8",
        // 103: the original built-in roads (the fixture course is Lady Lamp, so 102 moved with its replacement and this is 101's again).
        103: "c394f4297567159e",
        // 104: the tuning snapshot carries the host's edge friction (`edgeRim`).
        104: "c394f4297567159e",
        // 105: no packet changed shape; a 104 board flies a shifted gear differently.
        105: "c394f4297567159e",
        // 106: 3D Supercross rhythm sections on blueprints and vertical jumpAir packed in snapshots.
        106: "c394f4297567159e",
        // 107: unchanged.
        107: "c394f4297567159e",
        // 108: same shapes; keeps 234 boards (tiny rollers, powered flight) off the table.
        108: "c394f4297567159e",
        // 109: same shapes; keeps 235 boards (kinked fork side roads) off the table.
        109: "c394f4297567159e",
        // 110: a fork may carry a drawn path; older boards would drop it.
        110: "c394f4297567159e",
        // 111: a fork may be built from pieces (`laid`); older boards would bend it.
        111: "c394f4297567159e",
        // 112: a built fork that ends on its join is snapped to it (a Y piece's right arm).
        112: "c394f4297567159e",
        // 113: a fork Y with a road of its own (`second`); older boards would drop it.
        113: "c394f4297567159e",
        // 114: same shapes; keeps 240 boards (no perfect-shift thrust) off the table.
        114: "c394f4297567159e",
        // 115: guard rails on a course (`guardRails`); older boards would drop them.
        115: "c394f4297567159e",
        // 116: a berm stays on a Y along the wedge (same shapes on the wire; the road it lays differs).
        116: "c394f4297567159e",
        // 117: Genesis joins the built-ins (older boards do not have it); same shapes on the wire.
        117: "c394f4297567159e",
    ]

    /// Run on macOS to seed `pinnedWire` / `pinned`: \
    /// `xcrun swift test --filter printFormatPinsForPinning 2>&1 | grep FORMAT_`
    @Test func printFormatPinsForPinning() throws {
        let parts = try Self.formatParts()
        let fingerprint = WireFingerprintTests.hash(parts.map(\.hash).joined())
        let version = OnlineVersions.formatVersion
        print("FORMAT_V\(version)_COMBINED=\(fingerprint)")
        for part in parts {
            print("FORMAT_V\(version)_\(part.name.uppercased())=\(part.hash)")
        }
    }

    @Test func theFormatFingerprintIsPinnedToTheCurrentFormatVersion() throws {
        let parts = try Self.formatParts()
        let fingerprint = WireFingerprintTests.hash(parts.map(\.hash).joined())
        let version = OnlineVersions.formatVersion
        let breakdown = parts.map { "  \($0.name): \($0.hash)" }.joined(separator: "\n")
        if Self.pinned[version] == nil {
            Issue.record("""
                Format v\(version) has no pinned fingerprint. Add \
                `\(version): "\(fingerprint)",` to WireFormatFingerprintTests.pinned.
                \(breakdown)
                """)
        } else {
            #expect(Self.pinned[version] == fingerprint, """
                Wire format data has changed under format v\(version). Bump \
                `OnlineVersions.formatVersion` to v\(version + 1) and add \
                `\(version + 1): "\(fingerprint)",` to WireFormatFingerprintTests.pinned \
                (never edit an existing line).
                \(breakdown)
                """)
        }
        if let newest = Self.pinned.keys.max() {
            #expect(newest == version, "pinned has a format version newer than OnlineVersions.formatVersion")
        }
        let wireHash = parts.first { $0.name == "wire" }?.hash
        let snapshotsHash = parts.first { $0.name == "snapshots" }?.hash
        if let wireHash, let expected = Self.pinnedWire[version] {
            #expect(wireHash == expected, "wire fixture JSON moved; bump `OnlineVersions.formatVersion`")
        }
        if let snapshotsHash, let expected = Self.pinnedSnapshots[version] {
            #expect(snapshotsHash == expected)
        }
    }

    static let snapshotStreamText = "keyframeEvery=\(SnapshotStream.keyframeEvery) ring=\(SnapshotStream.ringSize)"

    /// Wire layout only. The fixtures are encoded with whatever tuning is
    /// passed, then every leaf value under a `tuning` key is replaced by its
    /// JSON type, so the hash sees the tuning snapshot's keys and types (a new,
    /// renamed or retyped field moves it) but never a default value (that is
    /// the simulation fingerprint's job, `WireFingerprintTests`).
    ///
    /// v79 note: until this change the "wire" part hashed the real defaults, so
    /// a tuning-default tweak demanded a `formatVersion` bump. The v79 pins
    /// below were re-seeded for the tuning-free hash; the wire byte stays 79
    /// and no simulation pin (40-79) moved.
    static func formatParts(tuning: TrackTuningSnapshot = .defaults) throws -> [(name: String, hash: String)] {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let raw = try encoder.encode(WireFingerprintTests.envelopes(tuning: tuning))
        let layout = try encoder.encode(JSONShape.tuningFree(try JSONDecoder().decode(JSONShape.self, from: raw)))
        let snapshots = Data(snapshotStreamText.utf8)
        return [
            ("wire", WireFingerprintTests.hash(layout)),
            ("snapshots", WireFingerprintTests.hash(snapshots)),
        ]
    }
}

/// Minimal JSON tree, so the format fixture can blank values without CoreFoundation.
enum JSONShape: Codable, Equatable {
    case null, bool(Bool), number(Double), string(String), array([JSONShape]), object([String: JSONShape])

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let v = try? c.decode(Bool.self) { self = .bool(v) }
        else if let v = try? c.decode(Double.self) { self = .number(v) }
        else if let v = try? c.decode(String.self) { self = .string(v) }
        else if let v = try? c.decode([JSONShape].self) { self = .array(v) }
        else { self = .object(try c.decode([String: JSONShape].self)) }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let v): try c.encode(v)
        case .number(let v): try c.encode(v)
        case .string(let v): try c.encode(v)
        case .array(let v): try c.encode(v)
        case .object(let v): try c.encode(v)
        }
    }

    /// Every leaf under a `tuning` key becomes its type name; everything else is untouched.
    static func tuningFree(_ node: JSONShape, underTuning: Bool = false) -> JSONShape {
        switch node {
        case .object(let fields):
            return .object(fields.reduce(into: [:]) { $0[$1.key] = tuningFree($1.value, underTuning: underTuning || $1.key == "tuning") })
        case .array(let items):
            return .array(items.map { tuningFree($0, underTuning: underTuning) })
        case .null where underTuning: return .string("null")
        case .bool where underTuning: return .string("bool")
        case .number where underTuning: return .string("number")
        case .string where underTuning: return .string("string")
        default: return node
        }
    }
}
