import Foundation

/// A series of races scored on points. One round is a plain race; more and
/// the table carries over, with a champion at the end. Cars are indices on
/// whoever's grid recorded the round: the host's online, the pilot's solo.
public struct GrandPrix: Codable, Equatable, Sendable {
    /// Points by finishing place, first to last; past the table scores nothing.
    public static let pointsTable = [10, 8, 6, 5, 4, 3, 2, 1]
    public static let maximumRounds = 12

    /// Rounds in the series, at least one.
    public var rounds: Int
    /// Ships on the grid, so an unplaced car still has a row.
    public var cars: Int
    /// The finishing order of every round run so far.
    public var results: [[Int]]
    /// The track for each round, first to last. Empty online: the table
    /// votes each one instead.
    public var trackIDs: [String]
    /// The finishing order of the race flown just before this series
    /// started (the last round of the one before, or the last plain race),
    /// so round one can still be gridded in reverse of it.
    public var previousRace: [Int]?
    /// Each car's hull wear going into the next round, by car. Damage
    /// carries through a series, so a pilot who keeps trading paint will
    /// wreck sooner or later; a ship that wrecked starts the next round
    /// repaired (Ian, 2026-11-05). Nil before the first round and after a
    /// restart.
    public var damage: [Double]?
    /// Points on top of the places: one per kill so far (edge bumpers off,
    /// Ian 2026-12-28). Nil until someone scores one.
    public var bonus: [Int]?

    public init(rounds: Int, cars: Int, results: [[Int]] = [], trackIDs: [String] = [], previousRace: [Int]? = nil) {
        self.rounds = max(1, min(GrandPrix.maximumRounds, rounds))
        self.cars = max(1, cars)
        self.results = results
        self.trackIDs = trackIDs
        self.previousRace = previousRace
    }

    /// The order of the last race flown, this series or the one before.
    public var lastRace: [Int]? { results.last ?? previousRace }

    /// A one-race series: today's plain race, no table shown.
    public var isSingleRace: Bool { rounds == 1 }
    public var roundsDone: Int { results.count }
    public var isComplete: Bool { results.count >= rounds }
    /// The round on the grid next, counting from one.
    public var nextRound: Int { min(rounds, results.count + 1) }
    public var isFinalRoundNext: Bool { results.count + 1 >= rounds }

    /// The track the next round flies, if the series has a schedule.
    public var nextTrackID: String? {
        let index = results.count
        return index < trackIDs.count ? trackIDs[index] : nil
    }

    public static func points(forPlace place: Int) -> Int {
        place >= 1 && place <= pointsTable.count ? pointsTable[place - 1] : 0
    }

    /// Rounds pay more as the series goes on: round one the table as it
    /// stands, the last round double, evenly in between, so a pilot behind
    /// on points is never out of it (Ian, 2026-11-05).
    public static func points(forPlace place: Int, round: Int, of rounds: Int) -> Int {
        let base = points(forPlace: place)
        guard rounds > 1 else { return base }
        let step = Double(max(1, min(rounds, round)) - 1) / Double(rounds - 1)
        return Int((Double(base) * (1 + step)).rounded())
    }

    /// How much the place table is scaled this round: 1 in round one, 2 in
    /// the last when there is more than one round.
    public static func pointsMultiplier(round: Int, of rounds: Int) -> Double {
        guard rounds > 1 else { return 1 }
        let step = Double(max(1, min(rounds, round)) - 1) / Double(rounds - 1)
        return 1 + step
    }

    /// A short multiplier for UI, e.g. `×1.5` or `×2`.
    public static func pointsMultiplierLabel(round: Int, of rounds: Int) -> String {
        let scale = pointsMultiplier(round: round, of: rounds)
        if scale >= 1.995 { return "×2" }
        if scale <= 1.005 { return "×1" }
        return String(format: "×%.1f", scale)
    }

    /// The pay table this round, first place to last, as `10·8·6…`.
    public static func pointsTableLabel(round: Int, of rounds: Int, places: Int = pointsTable.count) -> String {
        let count = max(0, min(places, pointsTable.count))
        guard count > 0 else { return "" }
        return (1 ... count)
            .map { "\(points(forPlace: $0, round: round, of: rounds))" }
            .joined(separator: "·")
    }

    /// One line for the grid or lobby: round, multiplier, and the table.
    public static func roundScoringLine(round: Int, of rounds: Int) -> String {
        guard rounds > 1 else { return "PTS \(pointsTableLabel(round: 1, of: 1))" }
        return "PTS \(pointsMultiplierLabel(round: round, of: rounds)) · \(pointsTableLabel(round: round, of: rounds))"
    }

    /// Brief copy for a multi-race setup: later rounds pay more.
    public static func seriesEscalationBlurb(rounds: Int) -> String {
        guard rounds > 1 else { return "" }
        return "LATER ROUNDS PAY MORE · FINAL \(pointsMultiplierLabel(round: rounds, of: rounds))"
    }

    public var nextRoundScoringLine: String {
        Self.roundScoringLine(round: nextRound, of: rounds)
    }

    /// The round whose points `standings` columns label, if any.
    public func scoringLine(forRound round: Int) -> String {
        Self.roundScoringLine(round: round, of: rounds)
    }

    /// What `place` pays in the round on the grid next.
    public func pointsNextRound(forPlace place: Int) -> Int {
        Self.points(forPlace: place, round: nextRound, of: rounds)
    }

    public func points(of car: Int) -> Int {
        // The table can come from another board: a count out of range reads as none.
        let extra = bonus.flatMap { $0.indices.contains(car) ? min(999, max(0, $0[car])) : nil } ?? 0
        return results.enumerated().reduce(extra) { total, round in
            guard let place = round.element.firstIndex(of: car) else { return total }
            return total + Self.points(forPlace: place + 1, round: round.offset + 1, of: rounds)
        }
    }

    /// Best finishing place so far, `Int.max` for a car that never placed.
    private func bestPlace(of car: Int) -> Int {
        results.compactMap { $0.firstIndex(of: car) }.min().map { $0 + 1 } ?? .max
    }

    /// Every car by points, most first. A tie goes to the better best finish,
    /// then to the car that took it first, then to the lower car index.
    public var standings: [Int] {
        (0 ..< cars).sorted { a, b in
            let pa = points(of: a), pb = points(of: b)
            if pa != pb { return pa > pb }
            let ba = bestPlace(of: a), bb = bestPlace(of: b)
            if ba != bb { return ba < bb }
            if ba != .max, let ra = firstRound(where: a, placed: ba), let rb = firstRound(where: b, placed: bb), ra != rb {
                return ra < rb
            }
            return a < b
        }
    }

    private func firstRound(where car: Int, placed place: Int) -> Int? {
        results.firstIndex { $0.firstIndex(of: car) == place - 1 }
    }

    /// The car leading the table.
    public var leader: Int? { standings.first }

    /// Records a round's finishing order. Past the last round the call is
    /// ignored, so a stray results card cannot lengthen a finished series.
    public mutating func record(_ order: [Int], cars: [CarState]? = nil, kills: [Int]? = nil) {
        guard !isComplete else { return }
        results.append(order)
        if let kills, kills.contains(where: { $0 > 0 }) {
            var total = bonus ?? Array(repeating: 0, count: self.cars)
            for (car, count) in kills.enumerated() where car < total.count { total[car] += count }
            bonus = total
        }
        if let cars { damage = cars.map { $0.wrecked ? 0 : $0.damage } }
    }

    /// The table as it would stand with `order` recorded: what the results
    /// card shows before the pilot moves on.
    public func recording(_ order: [Int], kills: [Int]? = nil) -> GrandPrix {
        var next = self
        next.record(order, kills: kills)
        return next
    }

    /// The series again from round one, same length, same grid, same tracks.
    public func restarted() -> GrandPrix {
        GrandPrix(rounds: rounds, cars: cars, trackIDs: trackIDs, previousRace: lastRace)
    }

    /// Round one on `first`, then onward through `catalog` in order, wrapping
    /// round; a track repeats only once the catalog is used up.
    public static func schedule(first: String, rounds: Int, catalog: [String]) -> [String] {
        let rounds = max(1, min(maximumRounds, rounds))
        guard !catalog.isEmpty else { return Array(repeating: first, count: rounds) }
        var tracks = [first]
        var index = catalog.firstIndex(of: first) ?? catalog.count - 1
        while tracks.count < rounds {
            index = (index + 1) % catalog.count
            tracks.append(catalog[index])
        }
        return tracks
    }
}
