import Testing
import simd
@testable import WARBLECore

@Suite struct LeaderboardTests {
    @Test func bestLapIDsFollowTrackIDs() {
        #expect(Leaderboards.bestLapID(trackID: "serpent") == "astrocross.bestlap.serpent")
        #expect(TrackCatalog.blueprints.map { Leaderboards.bestLapID(trackID: $0.id) } == [
            "astrocross.bestlap.iansmaze",
            "astrocross.bestlap.omega",
            "astrocross.bestlap.crossover",
            "astrocross.bestlap.lasso",
            "astrocross.bestlap.serpent",
            "astrocross.bestlap.oval",
            "astrocross.bestlap.wedge",
            "astrocross.bestlap.kidney",
            "astrocross.bestlap.bristler",
            "astrocross.bestlap.ledtasso",
            "astrocross.bestlap.plove",
            "astrocross.bestlap.sharkbait",
            "astrocross.bestlap.treblecliffs",
            "astrocross.bestlap.warble",
            "astrocross.bestlap.wetzel",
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
        #expect(first == [.lap(leaderboardID: "astrocross.bestlap.oval", hundredths: 1050)])

        let finish = tracker.consume([
            .lapCompleted(car: 0, lap: 2, seconds: 9.99),
            .carFinished(car: 0, place: 1),
            .raceFinished(place: 1),
            .lapCompleted(car: 0, lap: 3, seconds: 8),
        ], trackID: "oval", fieldSize: 3)
        #expect(finish == [.lap(leaderboardID: "astrocross.bestlap.oval", hundredths: 999), .raceWon])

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
            .carWrecked(car: 0, position: .zero, place: 1),
            .raceFinished(place: 1),
        ], trackID: "wedge", fieldSize: 4).isEmpty)
    }
}
