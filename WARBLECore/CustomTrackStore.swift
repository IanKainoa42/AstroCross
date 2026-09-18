import Foundation
import Observation

@Observable
@MainActor
public final class CustomTrackStore {
    public static let shared = CustomTrackStore()

    private let userDefaultsKey = "AstroCross.CustomTracks"
    @ObservationIgnored private let defaults: UserDefaults

    public private(set) var customTracks: [TrackBlueprint] = []

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        load()
    }

    public func load() {
        if let data = defaults.data(forKey: userDefaultsKey),
           let tracks = try? JSONDecoder().decode([TrackBlueprint].self, from: data),
           !tracks.isEmpty {
            let repaired = Self.freeingBuiltInIDs(tracks)
            customTracks = repaired
            if repaired != tracks { saveToDefaults() }
        } else {
            customTracks = [Self.sampleCustomCircuit]
            saveToDefaults()
        }
        TrackCatalog.customBlueprints = customTracks
    }

    /// Saves, and hands back what was actually stored: a track saved onto a
    /// built-in's id is forked onto an id of its own first, so the edits are
    /// raceable instead of being shadowed by the stock track forever.
    @discardableResult
    public func save(blueprint: TrackBlueprint) -> TrackBlueprint {
        var stored = blueprint
        if TrackCatalog.isBuiltIn(id: stored.id) {
            stored = Self.forked(stored)
        }
        if let idx = customTracks.firstIndex(where: { $0.id == stored.id }) {
            customTracks[idx] = stored
        } else {
            customTracks.append(stored)
        }
        saveToDefaults()
        TrackCatalog.customBlueprints = customTracks
        return stored
    }

    /// The same track under a fresh custom id, named apart from the built-in
    /// it came from so the two are tellable apart in the carousel.
    public static func forked(_ blueprint: TrackBlueprint) -> TrackBlueprint {
        var copy = blueprint
        copy.id = TrackCatalog.freshCustomID(basedOn: blueprint.id)
        if TrackCatalog.builtInBlueprints.contains(where: { $0.name == copy.name }) {
            copy.name = "\(copy.name) (Custom)"
        }
        return copy
    }

    /// Moves any stored track that is sitting on a built-in's id — saved by a
    /// build that let that happen — onto an id of its own, and drops
    /// duplicates. This is what makes an edit saved back then show up.
    private static func freeingBuiltInIDs(_ tracks: [TrackBlueprint]) -> [TrackBlueprint] {
        var seen = Set<String>()
        var repaired: [TrackBlueprint] = []
        for track in tracks {
            var fixed = track
            while TrackCatalog.isBuiltIn(id: fixed.id) || seen.contains(fixed.id) {
                fixed = forked(fixed)
            }
            seen.insert(fixed.id)
            repaired.append(fixed)
        }
        return repaired
    }

    public func delete(id: String) {
        customTracks.removeAll { $0.id == id }
        saveToDefaults()
        TrackCatalog.customBlueprints = customTracks
    }

    private func saveToDefaults() {
        if let encoded = try? JSONEncoder().encode(customTracks) {
            defaults.set(encoded, forKey: userDefaultsKey)
        }
    }

    public static var sampleCustomCircuit: TrackBlueprint {
        TrackBlueprint(
            id: "custom_berm_circuit",
            name: "Berm Odyssey",
            blurb: "Banked gravity berms and glowing racing lines on every bend.",
            pieces: [
                .flex(0.45, .berm(side: .left, depth: 0.08)),
                .left(1.2, 90, 0.45, .berm(side: .left, depth: 0.08)),
                .flex(0.45, .berm(side: .left, depth: 0.08)),
                .left(1.2, 90, 0.45, .berm(side: .left, depth: 0.08)),
                .straight(1.0, 0.45),
                .left(1.2, 90, 0.45, .berm(side: .left, depth: 0.08)),
                .straight(1.0, 0.45),
                .left(1.2, 90, 0.45, .berm(side: .left, depth: 0.08)),
            ]
        )
    }
}
