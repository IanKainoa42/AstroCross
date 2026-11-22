import Foundation
import Testing
@testable import WARBLECore

@Suite("Link log sessions")
struct LinkLogStoreTests {
    private let dates = [
        Date(timeIntervalSince1970: 1_000_000),
        Date(timeIntervalSince1970: 2_000_000),
        Date(timeIntervalSince1970: 3_000_000),
        Date(timeIntervalSince1970: 4_000_000),
    ]
    private let formatter: DateFormatter = {
        LinkLogStore.makeDateFormatter(timeZone: TimeZone(secondsFromGMT: 0)!)
    }()

    @Test func aFourthSessionDropsTheOldest() {
        var store = LinkLogStore()
        for index in 0 ..< 4 {
            store.beginSession(
                at: dates[index],
                version: "1.0.1",
                build: "122",
                wire: 63,
                role: "HOST",
                opponent: "Pilot \(index + 1)"
            )
            store.append("LINE \(index + 1)")
        }
        #expect(store.past.count == 2)
        let lines = store.chronologicalLines(dateFormatter: formatter).joined(separator: "\n")
        #expect(!lines.contains("LINE 1"))
        #expect(!lines.contains("vs Pilot 1"))
        #expect(lines.contains("LINE 2"))
        #expect(lines.contains("LINE 3"))
        #expect(lines.contains("LINE 4"))
        #expect(lines.contains("vs Pilot 4"))
    }

    @Test func aStoreOverTheByteCapDropsTheOldestSession() {
        var store = LinkLogStore()
        store.beginSession(at: dates[0], version: "1.0.1", build: "122", wire: 63, role: "HOST", opponent: "Old")
        store.append(String(repeating: "A", count: 2_000))
        store.beginSession(at: dates[1], version: "1.0.1", build: "122", wire: 63, role: "GUEST", opponent: "New")
        store.append("fresh")
        store.trim(maxSessions: 3, maxBytes: 1_500)
        let lines = store.chronologicalLines(dateFormatter: formatter).joined(separator: "\n")
        #expect(!lines.contains("vs Old"))
        #expect(!lines.contains(String(repeating: "A", count: 100)))
        #expect(lines.contains("fresh"))
        #expect(lines.contains("vs New"))
        #expect(store.past.isEmpty)
    }

    @Test func exportListsNewestSessionFirstWithAHeader() throws {
        var store = LinkLogStore()
        store.beginSession(
            at: dates[0],
            version: "1.0.1",
            build: "122",
            wire: 63,
            role: "GUEST",
            opponent: "Earlier Pilot"
        )
        store.append("10:00:01 INVITING Earlier Pilot")
        store.beginSession(
            at: dates[1],
            version: "1.0.1",
            build: "122",
            wire: 63,
            role: "HOST",
            opponent: "Wizened Eagle"
        )
        store.append("11:00:01 INVITING Wizened Eagle")

        let text = store.exportSessionsNewestFirst(dateFormatter: formatter)
        let newestHeader = text.range(of: "======== SESSION 1970-01-24 03:33:20 ========")
        let oldestHeader = text.range(of: "======== SESSION 1970-01-12 13:46:40 ========")
        let newest = try #require(newestHeader)
        let oldest = try #require(oldestHeader)
        #expect(newest.lowerBound < oldest.lowerBound)

        #expect(text.contains("APP 1.0.1 (122) · WIRE 63 · HOST · vs Wizened Eagle"))
        #expect(text.contains("APP 1.0.1 (122) · WIRE 63 · GUEST · vs Earlier Pilot"))
        #expect(text.contains("11:00:01 INVITING Wizened Eagle"))
        #expect(text.contains("10:00:01 INVITING Earlier Pilot"))

        let chronological = store.chronologicalLines(dateFormatter: formatter).joined(separator: "\n")
        let chronoNewest = try #require(chronological.range(of: "======== SESSION 1970-01-24 03:33:20 ========"))
        let chronoOldest = try #require(chronological.range(of: "======== SESSION 1970-01-12 13:46:40 ========"))
        #expect(chronoOldest.lowerBound < chronoNewest.lowerBound)
    }

    @Test func aSavedStoreSurvivesReload() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("link-log-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }

        var store = LinkLogStore()
        store.beginSession(at: dates[0], version: "1.0.1", build: "122", wire: 63, role: "HOST", opponent: "Wizened Eagle")
        store.append("20:42:14 INVITING Wizened Eagle")
        try store.save(to: url)

        let reloaded = LinkLogStore.load(from: url)
        #expect(reloaded == store)
        #expect(reloaded.current.lines == ["20:42:14 INVITING Wizened Eagle"])
        #expect(reloaded.current.role == "HOST")
        #expect(reloaded.current.opponent == "Wizened Eagle")
    }

    @Test func theFirstSessionKeepsSignInLines() {
        var store = LinkLogStore()
        store.append("20:00:00 GAME CENTER: SIGNED IN")
        store.beginSession(at: dates[0], version: "1.0.1", build: "122", wire: 63, role: "HOST", opponent: "Wizened Eagle")
        store.append("20:01:00 INVITING Wizened Eagle")
        #expect(store.past.isEmpty)
        #expect(store.current.lines == [
            "20:00:00 GAME CENTER: SIGNED IN",
            "20:01:00 INVITING Wizened Eagle",
        ])
        #expect(store.current.isMatch)
    }
}
