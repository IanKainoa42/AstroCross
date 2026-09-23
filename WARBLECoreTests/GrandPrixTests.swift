import Foundation
import Testing
@testable import WARBLECore

@Suite("Grand Prix") struct GrandPrixTests {
    @Test("Points follow the table and stop past it")
    func pointsTable() {
        #expect(GrandPrix.points(forPlace: 1) == 10)
        #expect(GrandPrix.points(forPlace: 2) == 8)
        #expect(GrandPrix.points(forPlace: 8) == 1)
        #expect(GrandPrix.points(forPlace: 9) == 0)
        #expect(GrandPrix.points(forPlace: 0) == 0)
    }

    @Test("Points add up across rounds and the leader tops the table")
    func standingsAccumulate() {
        var series = GrandPrix(rounds: 3, cars: 3)
        series.record([0, 1, 2])
        series.record([1, 0, 2])
        #expect(series.points(of: 0) == 18)
        #expect(series.points(of: 1) == 18)
        #expect(series.points(of: 2) == 12)
        // Tied on points and on best finish: car 0 won first.
        #expect(series.standings == [0, 1, 2])
        #expect(series.nextRound == 3)
        #expect(series.isFinalRoundNext)
        #expect(!series.isComplete)
        series.record([2, 1, 0])
        #expect(series.isComplete)
        #expect(series.leader == 1)
        // Recording past the end is ignored.
        series.record([2, 1, 0])
        #expect(series.roundsDone == 3)
    }

    @Test("A better best finish breaks a points tie")
    func bestFinishBreaksTies() {
        var series = GrandPrix(rounds: 2, cars: 4)
        series.record([0, 1, 2, 3])   // 10 8 6 5
        series.record([3, 2, 1, 0])   // 5 6 8 10 → all at 15 (car 3), 14, 14, 15
        #expect(series.points(of: 0) == 15)
        #expect(series.points(of: 3) == 15)
        #expect(series.standings.prefix(2) == [0, 3])
    }

    @Test("Recording previews the table without committing it")
    func previewDoesNotCommit() {
        let series = GrandPrix(rounds: 2, cars: 2)
        let preview = series.recording([1, 0])
        #expect(preview.roundsDone == 1)
        #expect(series.roundsDone == 0)
        #expect(preview.points(of: 1) == 10)
    }

    @Test("A schedule starts on the chosen track and walks the catalog")
    func scheduleWalksCatalog() {
        let catalog = ["a", "b", "c"]
        #expect(GrandPrix.schedule(first: "b", rounds: 4, catalog: catalog) == ["b", "c", "a", "b"])
        #expect(GrandPrix.schedule(first: "custom", rounds: 3, catalog: catalog) == ["custom", "a", "b"])
        #expect(GrandPrix.schedule(first: "a", rounds: 1, catalog: catalog) == ["a"])
        #expect(GrandPrix.schedule(first: "a", rounds: 2, catalog: []) == ["a", "a"])
    }

    @Test("Rounds are clamped and one round is a plain race")
    func clamping() {
        #expect(GrandPrix(rounds: 0, cars: 0).isSingleRace)
        #expect(GrandPrix(rounds: 99, cars: 2).rounds == GrandPrix.maximumRounds)
    }

    @Test("The series rides the lobby and the go on the wire")
    func seriesOnTheWire() throws {
        let codec = WireCodec()
        var series = GrandPrix(rounds: 4, cars: 3)
        series.record([2, 0, 1])
        let lobby = OnlineLobby(race: 2, series: series)
        let round = try codec.decode(codec.encode(WireEnvelope(sequence: 1, payload: .lobby(lobby))))
        #expect(round.payload == .lobby(lobby))
        let go = WireEnvelope(sequence: 2, payload: .go(race: 2, tuning: .defaults, series: series))
        #expect(try codec.decode(codec.encode(go)).payload == go.payload)
    }
}
