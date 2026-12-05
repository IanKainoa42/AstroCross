import Foundation
import Testing
@testable import WARBLECore

/// The format fingerprint covers wire/encoding layout only; tuning defaults are
/// simulation data. A default tweak must move the simulation fingerprint and
/// leave the format fingerprint (and so `formatVersion`) alone.
@Suite("Fingerprint tuning independence") struct FingerprintTuningIndependenceTests {
    /// Every number and bool in the snapshot nudged (whole numbers by 1 so integer
    /// fields still decode), strings left alone (the
    /// track id must stay a real track). Built from the encoded form, so a field
    /// added later is covered without touching this test.
    static func nudged(_ base: TrackTuningSnapshot) throws -> TrackTuningSnapshot {
        func nudge(_ node: JSONShape) -> JSONShape {
            switch node {
            case .number(let v): .number(v.rounded() == v ? v + 1 : v + 0.01)
            case .bool(let v): .bool(!v)
            case .array(let items): .array(items.map(nudge))
            case .object(let fields): .object(fields.mapValues(nudge))
            default: node
            }
        }
        let encoder = JSONEncoder()
        let tree = try JSONDecoder().decode(JSONShape.self, from: encoder.encode(base))
        return try JSONDecoder().decode(TrackTuningSnapshot.self, from: encoder.encode(nudge(tree)))
    }

    @Test func aTuningDefaultChangeMovesTheSimulationFingerprintButNotTheFormatFingerprint() throws {
        let base = TrackTuningSnapshot.defaults
        let changed = try Self.nudged(base)
        #expect(changed != base, "the nudge must actually change the tuning")

        let formatBefore = try WireFormatFingerprintTests.formatParts(tuning: base)
        let formatAfter = try WireFormatFingerprintTests.formatParts(tuning: changed)
        #expect(formatBefore.map(\.hash) == formatAfter.map(\.hash), "format fingerprint must not see tuning values")

        let simBefore = try WireFingerprintTests.simulationParts(tuning: base)
        let simAfter = try WireFingerprintTests.simulationParts(tuning: changed)
        func combined(_ parts: [(name: String, hash: String)]) -> String { WireFingerprintTests.hash(parts.map(\.hash).joined()) }
        #expect(combined(simBefore) != combined(simAfter), "simulation fingerprint must see tuning values")
        let moved = zip(simBefore, simAfter).filter { $0.hash != $1.hash }.map(\.0.name)
        #expect(moved.contains("wire") && moved.contains("physics"), "moved parts: \(moved)")
    }

    @Test func theFormatFingerprintStillSeesTheTuningLayout() throws {
        // A renamed/added/retyped tuning key must still move the format hash.
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let raw = try encoder.encode(WireFingerprintTests.envelopes())
        var tree = try JSONDecoder().decode(JSONShape.self, from: raw)
        let original = try encoder.encode(JSONShape.tuningFree(tree))
        func addKey(_ node: JSONShape, underTuning: Bool = false) -> JSONShape {
            switch node {
            case .object(var fields):
                for (k, v) in fields { fields[k] = addKey(v, underTuning: underTuning || k == "tuning") }
                if fields["trackID"] != nil { fields["aNewTuningField"] = .number(1) }
                return .object(fields)
            case .array(let items): return .array(items.map { addKey($0) })
            default: return node
            }
        }
        tree = addKey(tree)
        let changed = try encoder.encode(JSONShape.tuningFree(tree))
        #expect(WireFingerprintTests.hash(original) != WireFingerprintTests.hash(changed))
    }
}
