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
        79: "a6ef20c66e591ec5",
    ]
    static let pinnedSnapshots: [UInt16: String] = [
        75: "aff931b06674e1e5",
        79: "aff931b06674e1e5",
    ]

    static let pinned: [UInt16: String] = [
        75: "411b4027f04d60a1",
        79: "75e2acb74b9f584a",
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

    static func formatParts() throws -> [(name: String, hash: String)] {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let envelopes = WireFingerprintTests.payloads().enumerated().map {
            WireEnvelope(version: 0, sequence: UInt64($0.offset), payload: $0.element)
        }
        let wire = try encoder.encode(envelopes)
        let snapshots = Data("keyframeEvery=\(SnapshotStream.keyframeEvery) ring=\(SnapshotStream.ringSize)".utf8)
        return [
            ("wire", WireFingerprintTests.hash(wire)),
            ("snapshots", WireFingerprintTests.hash(snapshots)),
        ]
    }
}