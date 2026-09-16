import Foundation
import Observation

@Observable
@MainActor
public final class CustomTrackStore {
    public static let shared = CustomTrackStore()

    private let userDefaultsKey = "AstroCross.CustomTracks"

    public private(set) var customTracks: [TrackBlueprint] = []

    public init() {
        load()
    }

    public func load() {
        if let data = UserDefaults.standard.data(forKey: userDefaultsKey),
           let tracks = try? JSONDecoder().decode([TrackBlueprint].self, from: data),
           !tracks.isEmpty {
            customTracks = tracks
        } else {
            customTracks = [Self.sampleCustomCircuit]
            saveToDefaults()
        }
        TrackCatalog.customBlueprints = customTracks
    }

    public func save(blueprint: TrackBlueprint) {
        if let idx = customTracks.firstIndex(where: { $0.id == blueprint.id }) {
            customTracks[idx] = blueprint
        } else {
            customTracks.append(blueprint)
        }
        saveToDefaults()
        TrackCatalog.customBlueprints = customTracks
    }

    public func delete(id: String) {
        customTracks.removeAll { $0.id == id }
        saveToDefaults()
        TrackCatalog.customBlueprints = customTracks
    }

    private func saveToDefaults() {
        if let encoded = try? JSONEncoder().encode(customTracks) {
            UserDefaults.standard.set(encoded, forKey: userDefaultsKey)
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
