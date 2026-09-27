import Foundation

/// Game Center leaderboard IDs and the arithmetic behind every score, kept
/// free of GameKit so it runs under `swift test`.
public enum Leaderboards {
    /// Integer, high to low: races the pilot has won, all time.
    public static let winsID = "astrocross.wins"

    /// Time, low to high, one board per track. New tracks follow the pattern.
    public static func bestLapID(trackID: String) -> String {
        "astrocross.bestlap.\(trackID)"
    }

    /// Game Center time boards store hundredths of a second as the score.
    /// Nil for anything that is not a real lap time.
    public static func hundredths(seconds: Double) -> Int? {
        guard seconds.isFinite, seconds > 0 else { return nil }
        return Int((seconds * 100).rounded())
    }

    /// A time trial has nobody to beat, so taking its flag is not a win.
    public static func countsAsWin(place: Int, fieldSize: Int) -> Bool {
        place == 1 && fieldSize > 1
    }
}

public enum LeaderboardSubmission: Equatable, Sendable {
    case lap(leaderboardID: String, hundredths: Int)
    case raceWon
}

/// Turns one race's engine events into scores. Laps the autopilot flies for
/// the pilot after the flag are not the pilot's, so they never submit.
public struct LeaderboardTracker: Sendable {
    private var pilotFinished = false

    public init() {}

    public mutating func consume(_ events: [TrackEvent], trackID: String, fieldSize: Int) -> [LeaderboardSubmission] {
        var submissions: [LeaderboardSubmission] = []
        for event in events {
            switch event {
            case let .lapCompleted(car, _, seconds) where car == 0 && !pilotFinished:
                if let score = Leaderboards.hundredths(seconds: seconds) {
                    submissions.append(.lap(leaderboardID: Leaderboards.bestLapID(trackID: trackID), hundredths: score))
                }
            // Blown up in Crash Out: the race ends there, and a wreck is
            // never a win, whatever place it was in when it went up.
            case .carWrecked(0, _, _) where !pilotFinished:
                pilotFinished = true
            case let .raceFinished(place) where !pilotFinished:
                pilotFinished = true
                if Leaderboards.countsAsWin(place: place, fieldSize: fieldSize) {
                    submissions.append(.raceWon)
                }
            default:
                break
            }
        }
        return submissions
    }
}
