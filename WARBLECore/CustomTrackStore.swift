import Foundation
import Observation

@Observable
@MainActor
public final class CustomTrackStore {
    public static let shared = CustomTrackStore()

    private let userDefaultsKey = "AstroCross.CustomTracks"
    /// Where a save that would not read goes, instead of being written over.
    public static let unreadableKey = "AstroCross.CustomTracks.unreadable"
    @ObservationIgnored private let defaults: UserDefaults

    public private(set) var customTracks: [TrackBlueprint] = []
    /// Set when the saved tracks could not be read. They are kept aside
    /// under `unreadableKey`, never overwritten, and the builder says so.
    public private(set) var loadError: String?

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        load()
    }

    public func load() {
        loadError = nil
        defer { TrackCatalog.customBlueprints = customTracks }
        guard let data = defaults.data(forKey: userDefaultsKey) else {
            customTracks = [Self.sampleCustomCircuit]
            saveToDefaults()
            return
        }
        let tracks: [TrackBlueprint]
        do {
            tracks = try JSONDecoder().decode([TrackBlueprint].self, from: data)
        } catch {
            // Never write a sample over tracks a pilot built. Put them aside
            // where a later build can still read them, and say so.
            defaults.set(data, forKey: Self.unreadableKey)
            customTracks = []
            loadError = "Your saved tracks couldn't be read, so they've been set aside rather than lost. (\(error.localizedDescription))"
            return
        }
        guard !tracks.isEmpty else {
            customTracks = [Self.sampleCustomCircuit]
            saveToDefaults()
            return
        }
        // Berms saved on pieces become painted stretches, the only kind
        // the builder edits. The solved track is identical.
        let repaired = Self.freeingBuiltInIDs(tracks).map { Self.recoveringOrigin($0).migratingPieceBerms() }
        customTracks = repaired
        if repaired != tracks { saveToDefaults() }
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
        if copy.origin == nil, TrackCatalog.isBuiltIn(id: blueprint.id) {
            copy.origin = blueprint.id
        }
        copy.id = TrackCatalog.freshCustomID(basedOn: blueprint.id)
        if TrackCatalog.builtInBlueprints.contains(where: { $0.name == copy.name }) {
            copy.name = "\(copy.name) (Custom)"
        }
        return copy
    }

    /// A fork saved before forks remembered their built-in still carries it
    /// in its id (`custom_<built-in>_<timestamp>`), so it can export home.
    static func recoveringOrigin(_ blueprint: TrackBlueprint) -> TrackBlueprint {
        guard blueprint.origin == nil else { return blueprint }
        let home = TrackCatalog.sourceBlueprints
            .map(\.id)
            .filter { id in
                let prefix = "custom_\(id)_"
                return blueprint.id.hasPrefix(prefix)
                    && blueprint.id.dropFirst(prefix.count).allSatisfy { $0.isNumber || $0 == "_" }
            }
            .max { $0.count < $1.count }
        var copy = blueprint
        copy.origin = home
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
                .flex(0.45),
                .left(1.2, 90, 0.45),
                .flex(0.45),
                .left(1.2, 90, 0.45),
                .straight(1.0, 0.45),
                .left(1.2, 90, 0.45),
                .straight(1.0, 0.45),
                .left(1.2, 90, 0.45),
            ],
            berms: [
                // Round the line from the last bend through the first two.
                .init(side: .left, from: .init(piece: 7, along: 0), to: .init(piece: 3, along: 1)),
                .init(side: .left, from: .init(piece: 5, along: 0), to: .init(piece: 5, along: 1)),
            ]
        )
    }
}
