import Foundation
import Testing
@testable import WARBLECore

@MainActor
@Suite("Invite list")
struct PilotDirectoryTests {
    private func store() -> PilotDirectory {
        let suite = UserDefaults(suiteName: "pilot-directory-\(UUID().uuidString)")!
        return PilotDirectory(defaults: suite)
    }

    @Test("Pilots who have raced here come before friends and strangers")
    func racedFirst() {
        let listing = PilotDirectory.ordered([
            PilotCandidate(id: "stranger", name: "Aaa", isFriend: false),
            PilotCandidate(id: "friend", name: "Bbb", isFriend: true),
            PilotCandidate(id: "raced", name: "Zzz", isFriend: false, lastRacedAt: Date(timeIntervalSince1970: 10))
        ])
        #expect(listing.map(\.id) == ["raced", "friend", "stranger"])
    }

    @Test("Two pilots who have raced here sort most recent first")
    func mostRecentRaceWins() {
        let listing = PilotDirectory.ordered([
            PilotCandidate(id: "older", name: "Aaa", isFriend: false, lastRacedAt: Date(timeIntervalSince1970: 10)),
            PilotCandidate(id: "newer", name: "Zzz", isFriend: false, lastRacedAt: Date(timeIntervalSince1970: 99))
        ])
        #expect(listing.map(\.id) == ["newer", "older"])
    }

    @Test("Within a group the list is alphabetical, not Game Center's order")
    func alphabeticalWithinGroup() {
        let listing = PilotDirectory.ordered([
            PilotCandidate(id: "b", name: "zeta", isFriend: true),
            PilotCandidate(id: "a", name: "Alpha", isFriend: true)
        ])
        #expect(listing.map(\.name) == ["Alpha", "zeta"])
    }

    @Test("A hidden pilot is not offered again")
    func hiddenIsGone() {
        let listing = PilotDirectory.ordered(
            [PilotCandidate(id: "nope", name: "Stranger", isFriend: false)],
            hiding: ["nope"]
        )
        #expect(listing.isEmpty)
    }

    @Test("Hiding survives a relaunch, because Game Center keeps handing them back")
    func hidingPersists() {
        let suite = UserDefaults(suiteName: "pilot-directory-\(UUID().uuidString)")!
        PilotDirectory(defaults: suite).hide("stranger")
        #expect(PilotDirectory(defaults: suite).isHidden("stranger"))
    }

    @Test("Racing somebody is remembered across launches")
    func racedPersists() {
        let suite = UserDefaults(suiteName: "pilot-directory-\(UUID().uuidString)")!
        PilotDirectory(defaults: suite).recordRaced(id: "rival", at: Date(timeIntervalSince1970: 500))
        let reopened = PilotDirectory(defaults: suite)
        #expect(reopened.raced["rival"] == Date(timeIntervalSince1970: 500))
    }

    @Test("A pilot hidden by hand can be let back in")
    func unhide() {
        let directory = store()
        directory.hide("stranger")
        directory.unhide("stranger")
        #expect(!directory.isHidden("stranger"))
    }

    @Test("The directory groups a raced pilot even when Game Center calls them a stranger")
    func listingPromotesRacedPilots() {
        let directory = store()
        directory.recordRaced(id: "rival", at: Date(timeIntervalSince1970: 1))
        let listing = directory.listing(for: [
            PilotCandidate(id: "friend", name: "Aaa", isFriend: true),
            PilotCandidate(id: "rival", name: "Zzz", isFriend: false)
        ])
        #expect(listing.first?.id == "rival")
        #expect(listing.first?.group == .raced)
    }

    @Test("Hiding hides in the directory's own listing, not just the pure sort")
    func listingHonoursHidden() {
        let directory = store()
        directory.hide("stranger")
        let listing = directory.listing(for: [PilotCandidate(id: "stranger", name: "Nope", isFriend: false)])
        #expect(listing.isEmpty)
    }

    @Test("Each group says what it is, so a stranger is explained rather than just listed")
    func groupHeadings() {
        #expect(PilotGroup.raced.heading == "RACED IN ASTROCROSS")
        #expect(PilotGroup.friend.heading == "GAME CENTER FRIENDS")
        #expect(PilotGroup.elsewhere.heading == "PLAYED OTHER GAMES")
    }
}
