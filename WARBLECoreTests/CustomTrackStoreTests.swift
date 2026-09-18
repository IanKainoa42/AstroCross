import Foundation
import Testing
@testable import WARBLECore

/// Saving a track has to survive the trip out of the builder: onto the grid,
/// into the carousel, and across a relaunch. These cover the three ways it
/// used to get lost between the Save button and the next race.
@MainActor
@Suite(.serialized)
struct CustomTrackStoreTests {
    /// A store on its own defaults, with the catalog put back afterwards.
    private func withStore(_ body: (CustomTrackStore, UserDefaults) throws -> Void) rethrows {
        let suite = "AstroCrossTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        let previous = TrackCatalog.customBlueprints
        defer {
            TrackCatalog.customBlueprints = previous
            defaults.removePersistentDomain(forName: suite)
        }
        try body(CustomTrackStore(defaults: defaults), defaults)
    }

    private var bermed: TrackBlueprint { CustomTrackStore.sampleCustomCircuit }

    @Test("A track saved onto a built-in's id is forked, and the built-in stays itself")
    func savingOntoABuiltInIDForksIt() {
        withStore { store, _ in
            var edit = bermed
            edit.id = "iansmaze"
            edit.name = "Ian's Maze"
            let saved = store.save(blueprint: edit)

            #expect(saved.id != "iansmaze")
            #expect(!TrackCatalog.isBuiltIn(id: saved.id))
            // Told apart in the carousel rather than two cards with one name.
            #expect(saved.name != "Ian's Maze")
            #expect(TrackCatalog.blueprint(id: "iansmaze")?.pieces == TrackCatalog.builtInBlueprints[0].pieces)
            #expect(TrackCatalog.blueprint(id: saved.id)?.pieces == edit.pieces)
        }
    }

    @Test("The track that gets raced is the saved edit, banking and all")
    func theSavedEditIsWhatGetsRaced() {
        withStore { store, _ in
            let saved = store.save(blueprint: bermed)
            let raced = TrackCatalog.track(id: saved.id)

            #expect(raced.id == saved.id)
            #expect(raced.blueprint.pieces == saved.pieces)
            // The berms the pilot equipped are on the track they fly.
            #expect(max(raced.bermLeft.max() ?? 0, raced.bermRight.max() ?? 0) > 0.05)
        }
    }

    @Test("Teeth and kickers survive the save, so the renderer can mark them")
    func warblesSurviveTheSave() {
        withStore { store, _ in
            var edit = bermed
            edit.pieces[1].warble = .teeth(side: .left, spacing: 0.35, depth: 0.06)
            let raced = TrackCatalog.track(id: store.save(blueprint: edit).id)

            let teeth = raced.blueprint.pieces.filter {
                if case .teeth = $0.warble { return true }
                return false
            }
            #expect(teeth.count == 1)
        }
    }

    @Test("A custom track sitting on a built-in's id is freed when it loads")
    func storedCollisionsAreFreedOnLoad() throws {
        try withStore { _, defaults in
            var stale = bermed
            stale.id = "iansmaze"
            defaults.set(try JSONEncoder().encode([stale]), forKey: "AstroCross.CustomTracks")

            let reopened = CustomTrackStore(defaults: defaults)
            #expect(reopened.customTracks.count == 1)
            let freed = reopened.customTracks[0]
            #expect(freed.id != "iansmaze")
            #expect(freed.pieces == stale.pieces)
            #expect(TrackCatalog.blueprint(id: "iansmaze")?.pieces == TrackCatalog.builtInBlueprints[0].pieces)
            // And it is on disk under the new id, not re-migrated every launch.
            #expect(CustomTrackStore(defaults: defaults).customTracks[0].id == freed.id)
        }
    }

    @Test("A custom track stays selected across a relaunch")
    func customSelectionSurvivesRelaunch() {
        withStore { store, defaults in
            let saved = store.save(blueprint: bermed)
            let tuning = TrackTuningStore(defaults: defaults)
            tuning.trackID = saved.id

            // Relaunch: the catalog is loaded first, as WARBLEApp.init does.
            TrackCatalog.customBlueprints = []
            _ = CustomTrackStore(defaults: defaults)
            #expect(TrackTuningStore(defaults: defaults).trackID == saved.id)
        }
    }

    @Test("A track carries the pieces it was solved from")
    func geometryCarriesItsBlueprint() {
        let track = TrackGeometry(blueprint: bermed)
        #expect(track.blueprint == bermed)
    }
}
