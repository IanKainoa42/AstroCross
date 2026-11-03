import Foundation

// The lobby is the shared picture of who is at the track right now. Game
// Center can tell you who your friends are; it cannot tell you which of them
// has the app open at this moment, and that is the whole difference between
// "invite somebody and hope" and "invite the two people who are clearly
// standing on the grid".
//
// The types here are the pure record shapes. The app keeps them in CloudKit
// and never lets this file know.

/// What a pilot is doing, as they publish it to the lobby.
public enum PilotActivity: String, Codable, Equatable, Sendable, CaseIterable {
    /// In the garage or on the home screen. Free to be invited.
    case idle
    /// Searching for a quick match or waiting on an invite they sent.
    case matching
    /// Racing online against other pilots.
    case racing
    /// Racing the AI. Visible, and still reachable by an invite.
    case solo

    public var label: String {
        switch self {
        case .idle: "IN THE GARAGE"
        case .matching: "LOOKING FOR A RACE"
        case .racing: "ON THE GRID"
        case .solo: "RUNNING LAPS"
        }
    }
}

/// One pilot's heartbeat. The lobby treats a presence older than
/// `LobbySnapshot.staleAfter` as offline, so a pilot who force-quits simply
/// fades out; nothing has to tear it down.
public struct PilotPresence: Codable, Equatable, Sendable, Identifiable {
    /// Number of car colour slots in `ShipPalette.rgb`. Packing `build * 8 + car`
    /// into CloudKit's `car` integer field keeps `raw % 8` identical for older
    /// builds (`CarSwatch.color`) while letting newer builds read the pilot's
    /// `CFBundleVersion` without changing the production CloudKit schema.
    public static let carPaletteStride = 8

    /// Game Center `gamePlayerID`, stable per player per game.
    public var id: String
    public var name: String
    /// Car colour index, so a pilot's row looks like the car they race.
    public var car: Int
    public var activity: PilotActivity
    public var updatedAt: Date
    /// The pilot's app build number (`CFBundleVersion`), if published.
    public var build: Int?

    public init(
        id: String,
        name: String,
        car: Int,
        activity: PilotActivity,
        updatedAt: Date,
        build: Int? = nil
    ) {
        self.id = id
        self.name = name
        self.car = car
        self.activity = activity
        self.updatedAt = updatedAt
        self.build = build
    }

    public static func encodeCarField(car: Int, build: Int?) -> Int {
        let safeCar = ((car % carPaletteStride) + carPaletteStride) % carPaletteStride
        guard let build, build > 0 else { return safeCar }
        return build * carPaletteStride + safeCar
    }

    public static func decodeCarField(_ raw: Int) -> (car: Int, build: Int?) {
        let safeRaw = max(0, raw)
        let car = safeRaw % carPaletteStride
        let build = safeRaw >= carPaletteStride ? (safeRaw / carPaletteStride) : nil
        return (car, build)
    }
}

/// Everyone the lobby can currently see. Rebuilt from the records on every
/// read, so nothing here is incrementally maintained state that could drift.
public struct LobbySnapshot: Equatable, Sendable {
    /// A heartbeat older than this means the pilot is gone.
    public static let staleAfter: TimeInterval = 90

    public var pilots: [PilotPresence]

    public init(pilots: [PilotPresence] = []) {
        self.pilots = pilots
    }

    /// Other pilots seen recently, friends first, then by name.
    public func onlinePilots(at now: Date, friends: Set<String>, excluding localID: String) -> [PilotPresence] {
        pilots
            .filter { $0.id != localID && now.timeIntervalSince($0.updatedAt) <= Self.staleAfter }
            .sorted { lhs, rhs in
                let lhsFriend = friends.contains(lhs.id), rhsFriend = friends.contains(rhs.id)
                if lhsFriend != rhsFriend { return lhsFriend }
                return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
            }
    }
}
