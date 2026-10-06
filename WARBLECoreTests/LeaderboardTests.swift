import Foundation
import Testing
import simd
@testable import WARBLECore

@Suite struct LeaderboardTests {
    @Test func bestLapIDsFollowTrackIDs() {
        #expect(Leaderboards.bestLapID(trackID: "serpent") == "astrocross.bestlap.superpent")
        #expect(TrackCatalog.builtInBlueprints.map { Leaderboards.bestLapID(trackID: $0.id) } == [
            "astrocross.bestlap.iansmaze.v2",
            "astrocross.bestlap.omega.v2",
            "astrocross.bestlap.crossover.v2",
            "astrocross.bestlap.lasso.v2",
            "astrocross.bestlap.superpent",
            "astrocross.bestlap.oval.v2",
            "astrocross.bestlap.wedge.v2",
            "astrocross.bestlap.claw",
            "astrocross.bestlap.bozo",
            "astrocross.bestlap.bristler.v2",
            "astrocross.bestlap.floopfinity",
            "astrocross.bestlap.itzakadoozie",
            "astrocross.bestlap.kraken",
            "astrocross.bestlap.sharkbait.v2",
            "astrocross.bestlap.treblecliffs.v2",
            "astrocross.bestlap.warble.v2",
            "astrocross.bestlap.wetzel.v2",
        ])
        #expect(Leaderboards.winsID == "astrocross.wins")
    }

    @Test func lapTimesBecomeHundredths() {
        #expect(Leaderboards.hundredths(seconds: 12.345) == 1235)
        #expect(Leaderboards.hundredths(seconds: 12.344) == 1234)
        #expect(Leaderboards.hundredths(seconds: 61) == 6100)
        #expect(Leaderboards.hundredths(seconds: 0) == nil)
        #expect(Leaderboards.hundredths(seconds: -1) == nil)
        #expect(Leaderboards.hundredths(seconds: .infinity) == nil)
        #expect(Leaderboards.hundredths(seconds: .nan) == nil)
    }

    @Test func onlyFirstPlaceAgainstRivalsIsAWin() {
        #expect(Leaderboards.countsAsWin(place: 1, fieldSize: 4))
        #expect(!Leaderboards.countsAsWin(place: 2, fieldSize: 4))
        #expect(!Leaderboards.countsAsWin(place: 1, fieldSize: 1))
    }

    @Test func trackerSubmitsPilotLapsAndWinOnly() {
        var tracker = LeaderboardTracker()
        let first = tracker.consume([
            .lapCompleted(car: 1, lap: 1, seconds: 9),
            .lapCompleted(car: 0, lap: 1, seconds: 10.5),
            .railStrike(car: 0, position: .zero, severity: 0.5, angle: 0.7, impactSpeed: 1),
        ], trackID: "oval", fieldSize: 3)
        #expect(first == [.lap(leaderboardID: "astrocross.bestlap.oval.v2", hundredths: 1050)])

        let finish = tracker.consume([
            .lapCompleted(car: 0, lap: 2, seconds: 9.99),
            .carFinished(car: 0, place: 1),
            .raceFinished(place: 1),
            .lapCompleted(car: 0, lap: 3, seconds: 8),
        ], trackID: "oval", fieldSize: 3)
        #expect(finish == [.lap(leaderboardID: "astrocross.bestlap.oval.v2", hundredths: 999), .raceWon])

        // Autopilot laps after the flag never count.
        #expect(tracker.consume([.lapCompleted(car: 0, lap: 4, seconds: 7)], trackID: "oval", fieldSize: 3).isEmpty)
    }

    @Test func losingOrTimeTrialFinishSubmitsNoWin() {
        var loser = LeaderboardTracker()
        #expect(loser.consume([.raceFinished(place: 2)], trackID: "wedge", fieldSize: 4).isEmpty)
        var trial = LeaderboardTracker()
        #expect(trial.consume([.raceFinished(place: 1)], trackID: "wedge", fieldSize: 1).isEmpty)
    }

    @Test func aPilotWreckedInTheLeadSubmitsNoWin() {
        var tracker = LeaderboardTracker()
        #expect(tracker.consume([
            .carWrecked(car: 0, position: .zero, velocity: .zero, place: 1),
            .raceFinished(place: 1),
        ], trackID: "wedge", fieldSize: 4).isEmpty)
    }

    // MARK: - PersonalBestStore

    @Test func personalBestStoreRecordsAndReturnsNewBests() {
        let defaults = UserDefaults(suiteName: "PersonalBestStoreTest")!
        defaults.removePersistentDomain(forName: "PersonalBestStoreTest")
        let store = PersonalBestStore(defaults: defaults)

        #expect(store.bestHundredths(forTrack: "test") == nil)
        #expect(store.bestSeconds(forTrack: "test") == nil)

        #expect(store.record(hundredths: 1000, forTrack: "test") == true)
        #expect(store.bestHundredths(forTrack: "test") == 1000)
        #expect(store.bestSeconds(forTrack: "test") == 10.0)

        #expect(store.record(hundredths: 1100, forTrack: "test") == false)
        #expect(store.bestHundredths(forTrack: "test") == 1000)

        #expect(store.record(hundredths: 900, forTrack: "test") == true)
        #expect(store.bestHundredths(forTrack: "test") == 900)

        store.clear(forTrack: "test")
        #expect(store.bestHundredths(forTrack: "test") == nil)
    }

    @Test func personalBestStoreRecordsSecondsAsFastestHundredths() {
        let defaults = UserDefaults(suiteName: "PersonalBestStoreTestSeconds")!
        defaults.removePersistentDomain(forName: "PersonalBestStoreTestSeconds")
        let store = PersonalBestStore(defaults: defaults)

        #expect(store.record(seconds: 12.345, forTrack: "test") == true)
        #expect(store.bestHundredths(forTrack: "test") == 1235)

        #expect(store.record(seconds: 12.34, forTrack: "test") == true)
        #expect(store.bestHundredths(forTrack: "test") == 1234)

        #expect(store.record(seconds: 0, forTrack: "test") == false)
        #expect(store.record(seconds: -1, forTrack: "test") == false)
    }
}
