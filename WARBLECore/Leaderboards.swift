import Foundation

/// Game Center leaderboard IDs and the arithmetic behind every score, kept
/// free of GameKit so it runs under `swift test`.
public enum Leaderboards {
    /// Integer, high to low: races the pilot has won, all time.
    public static let winsID = "astrocross.wins"

    /// Time, low to high, one board per track. App Store Connect IDs can
    /// diverge from the in-game track id (e.g. Superpent still races as
    /// `serpent`; v2 boards append `.v2` to the slug).
    public static func bestLapID(trackID: String) -> String {
        "astrocross.bestlap.\(bestLapSlug(forTrackID: trackID))"
    }

    /// App Store Connect slug for a track's best-lap board. Unlisted built-ins
    /// and custom tracks keep their track id; see `bestLapID(trackID:)`.
    public static func bestLapSlug(forTrackID trackID: String) -> String {
        switch trackID {
        case "serpent":
            // Reshaped Superpent still uses id `serpent`; the old serpent board is gone.
            "superpent"
        case "iansmaze", "omega", "crossover", "lasso", "oval", "wedge",
             "sharkbait", "treblecliffs", "warble", "bristler", "wetzel":
            "\(trackID).v2"
        default:
            trackID
        }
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
            case .carWrecked(0, _, _, _) where !pilotFinished:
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

/// Local personal best times per track. GameKit-free, so testable under `swift test`.
/// Used to detect when a new PB is set so the UI can show a toast.
public final class PersonalBestStore: @unchecked Sendable {
    public static let shared = PersonalBestStore()

    private static let keyPrefix = "AstroCross.PersonalBest."
    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// Returns the current personal best for a track in hundredths, or nil if none.
    public func bestHundredths(forTrack trackID: String) -> Int? {
        let value = defaults.integer(forKey: Self.keyPrefix + trackID)
        return value > 0 ? value : nil
    }

    /// Returns the current personal best for a track in seconds, or nil if none.
    public func bestSeconds(forTrack trackID: String) -> Double? {
        bestHundredths(forTrack: trackID).map { Double($0) / 100.0 }
    }

    /// Records a lap time and returns true if it's a new personal best.
    @discardableResult
    public func record(hundredths: Int, forTrack trackID: String) -> Bool {
        guard hundredths > 0 else { return false }
        let current = bestHundredths(forTrack: trackID)
        if current == nil || hundredths < current! {
            defaults.set(hundredths, forKey: Self.keyPrefix + trackID)
            return true
        }
        return false
    }

    /// Records a lap time and returns true if it's a new personal best.
    @discardableResult
    public func record(seconds: Double, forTrack trackID: String) -> Bool {
        guard let hundredths = Leaderboards.hundredths(seconds: seconds) else { return false }
        return record(hundredths: hundredths, forTrack: trackID)
    }

    /// Clears the personal best for a track (for testing).
    public func clear(forTrack trackID: String) {
        defaults.removeObject(forKey: Self.keyPrefix + trackID)
    }
}
