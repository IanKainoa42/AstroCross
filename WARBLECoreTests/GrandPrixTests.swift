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

    @Test("Points add up across rounds, later rounds pay more, and the leader tops the table")
    func standingsAccumulate() {
        var series = GrandPrix(rounds: 3, cars: 3)
        series.record([0, 1, 2])          // ×1: 10 8 6
        series.record([1, 0, 2])          // ×1.5: 15 12 9
        #expect(series.points(of: 0) == 22)
        #expect(series.points(of: 1) == 23)
        #expect(series.points(of: 2) == 15)
        #expect(series.standings == [1, 0, 2])
        #expect(series.nextRound == 3)
        #expect(series.isFinalRoundNext)
        #expect(series.pointsNextRound(forPlace: 1) == 20)
        #expect(!series.isComplete)
        series.record([2, 1, 0])          // ×2: 20 16 12
        #expect(series.isComplete)
        #expect(series.leader == 1)
        // Recording past the end is ignored.
        series.record([2, 1, 0])
        #expect(series.roundsDone == 3)
    }

    @Test("Scoring copy matches the ramp")
    func scoringCopy() {
        #expect(GrandPrix.pointsMultiplier(round: 1, of: 5) == 1)
        #expect(GrandPrix.pointsMultiplier(round: 5, of: 5) == 2)
        #expect(GrandPrix.pointsMultiplierLabel(round: 3, of: 5) == "×1.5")
        #expect(GrandPrix.roundScoringLine(round: 3, of: 5)
            == "PTS ×1.5 · \(GrandPrix.pointsTableLabel(round: 3, of: 5))")
        var series = GrandPrix(rounds: 4, cars: 2)
        series.record([0, 1])
        #expect(series.nextRoundScoringLine == GrandPrix.roundScoringLine(round: 2, of: 4))
    }

    @Test("The last round pays double, round one the plain table")
    func roundsRamp() {
        #expect(GrandPrix.points(forPlace: 1, round: 1, of: 10) == 10)
        #expect(GrandPrix.points(forPlace: 1, round: 10, of: 10) == 20)
        #expect(GrandPrix.points(forPlace: 8, round: 10, of: 10) == 2)
        #expect(GrandPrix.points(forPlace: 1, round: 1, of: 1) == 10)
        let ramp = (1 ... 10).map { GrandPrix.points(forPlace: 1, round: $0, of: 10) }
        #expect(ramp == ramp.sorted())
    }

    @Test("A better best finish breaks a points tie")
    func bestFinishBreaksTies() {
        var series = GrandPrix(rounds: 2, cars: 8)
        series.record([0, 1, 2, 3, 4, 5, 6, 7])   // car 0: 10, car 6: 2
        series.record([1, 2, 3, 6, 4, 5, 7, 0])   // ×2 — car 6: P4 10, car 0: P8 2
        #expect(series.points(of: 0) == 12)
        #expect(series.points(of: 6) == 12)
        let table = series.standings
        #expect(table.firstIndex(of: 0)! < table.firstIndex(of: 6)!)
    }

    @Test("Hull wear carries into the next round; a wreck starts repaired")
    func damageCarries() {
        var series = GrandPrix(rounds: 3, cars: 2)
        var worn = CarState(position: .zero, heading: 0, sampleIndex: 0, lapProgress: 0, lastProgress: 0)
        worn.damage = 0.4
        var wrecked = worn
        wrecked.damage = 1
        wrecked.wrecked = true
        series.record([0, 1], cars: [worn, wrecked])
        #expect(series.damage == [0.4, 0])
        #expect(series.restarted().damage == nil)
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
