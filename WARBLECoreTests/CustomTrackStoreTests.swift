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

    @Test("Saved tracks that won't read are set aside, said so, and never written over")
    func unreadableSaveIsKept() {
        withStore { _, defaults in
            let garbage = Data("[{\"id\": 7}]".utf8)
            defaults.set(garbage, forKey: "AstroCross.CustomTracks")

            let store = CustomTrackStore(defaults: defaults)
            #expect(store.loadError != nil)
            #expect(store.customTracks.isEmpty)
            #expect(defaults.data(forKey: CustomTrackStore.unreadableKey) == garbage)
            // Loading wrote nothing over it.
            #expect(defaults.data(forKey: "AstroCross.CustomTracks") == garbage)
        }
    }

    @Test("Berms saved on pieces load as painted stretches, on the same track")
    func pieceBermsMigrateOnLoad() throws {
        try withStore { _, defaults in
            let old = TrackBlueprint(
                id: "custom_old",
                name: "Old",
                blurb: "",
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
            defaults.set(try JSONEncoder().encode([old]), forKey: "AstroCross.CustomTracks")
            let loaded = CustomTrackStore(defaults: defaults).customTracks[0]
            #expect(loaded.berms.count == 6)
            #expect(!loaded.pieces.contains { if case .berm = $0.warble { return true }; return false })
            let before = TrackGeometry(blueprint: old)
            let after = TrackGeometry(blueprint: loaded)
            #expect(before.leftWidth == after.leftWidth)
            #expect(before.bermLeft == after.bermLeft)
            // Written back, so it isn't migrated every launch.
            let stored = try JSONDecoder().decode([TrackBlueprint].self, from: defaults.data(forKey: "AstroCross.CustomTracks")!)
            #expect(stored[0].berms.count == 6)
            // Berm Odyssey, painted, is the track it was when berms sat on pieces.
            let odyssey = TrackGeometry(blueprint: CustomTrackStore.sampleCustomCircuit)
            #expect(odyssey.leftWidth == before.leftWidth)
            #expect(odyssey.bermLeft == before.bermLeft)
        }
    }

    @Test("A fork remembers its built-in, and exports back under the built-in's id and name")
    func forkExportsHome() throws {
        let stock = TrackCatalog.builtInBlueprints[0]
        var fork = CustomTrackStore.forked(stock)
        #expect(fork.origin == stock.id)
        #expect(fork.id != stock.id)
        fork.handles = [.init(side: .left, at: .init(piece: 0, along: 0.5), offset: 0.1)]
        let back = try JSONDecoder().decode(TrackBlueprint.self, from: TrackCatalog.exportData(fork))
        #expect(back.id == stock.id)
        #expect(back.name == stock.name)
        #expect(back.origin == nil)
        #expect(back.handles == fork.handles)
        // A fork of a fork still goes home.
        #expect(CustomTrackStore.forked(fork).origin == stock.id)
        // A track built from scratch exports as itself.
        #expect(TrackCatalog.exported(bermed).id == bermed.id)
    }

    @Test("A renamed fork exports under its own name, or reshapes the built-in it is named for")
    func renamedForkKeepsItsName() {
        let oval = TrackCatalog.builtInBlueprints.first { $0.id == "oval" }!
        var fork = CustomTrackStore.forked(oval)
        fork.name = "Floop Finity 2"
        let out = TrackCatalog.exported(fork)
        #expect(out.name == "Floop Finity 2")
        #expect(out.id == "floopfinity2")
        #expect(out.origin == nil)
        // Named for another built-in: that built-in is the one reshaped.
        let claw = TrackCatalog.builtInBlueprints.first { $0.id == "claw" }!
        fork.name = claw.name
        #expect(TrackCatalog.exported(fork).id == "claw")
        #expect(TrackCatalog.exported(fork).name == claw.name)
    }

    @Test("A fork saved before forks remembered their built-in still exports home")
    func legacyForkFindsItsWayHome() throws {
        try withStore { _, defaults in
            let stock = TrackCatalog.builtInBlueprints[0]
            var legacy = stock
            legacy.id = "custom_\(stock.id)_1789752301"
            legacy.name = "\(stock.name) (Custom)"
            var scratch = bermed
            scratch.id = "custom_berm_circuit_1789752301"
            defaults.set(try JSONEncoder().encode([legacy, scratch]), forKey: "AstroCross.CustomTracks")

            let loaded = CustomTrackStore(defaults: defaults).customTracks
            #expect(loaded[0].origin == stock.id)
            #expect(TrackCatalog.exported(loaded[0]).id == stock.id)
            #expect(loaded[1].origin == nil)
        }
    }

    @Test("Every exported built-in in the bundle reads, and is the one that races")
    func bundledTracksRead() throws {
        // Every file in the repo made it into the bundle, so an empty bundle
        // can't pass this by having nothing to check.
        let folder = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "WARBLECore/Tracks")
        let inRepo = try FileManager.default.contentsOfDirectory(atPath: folder.path()).filter { $0.hasSuffix(".json") }
        #expect(TrackCatalog.bundledTrackFiles.map(\.lastPathComponent) == inRepo.sorted())
        for url in TrackCatalog.bundledTrackFiles {
            let blueprint = try TrackCatalog.readBundled(url)
            #expect(url.deletingPathExtension().lastPathComponent == blueprint.id)
            #expect(TrackCatalog.builtInBlueprints.first { $0.id == blueprint.id }?.handles == blueprint.handles)
        }
        #expect(Array(TrackCatalog.builtInBlueprints.map(\.id).prefix(TrackCatalog.sourceBlueprints.count)) == TrackCatalog.sourceBlueprints.map(\.id))
        #expect(Set(TrackCatalog.builtInBlueprints.map(\.id)).count == TrackCatalog.builtInBlueprints.count)
    }

    @Test("A track carries the pieces it was solved from")
    func geometryCarriesItsBlueprint() {
        let track = TrackGeometry(blueprint: bermed)
        #expect(track.blueprint == bermed)
    }

    @Test("Berm hold and squish survive save, catalog lookup, and a fresh store load")
    func bermHoldAndSquishSurviveSaveAndReload() {
        withStore { store, defaults in
            var track = bermed
            #expect(!track.berms.isEmpty)
            track.berms[0].hold = 0.4
            track.berms[0].squish = 0.65
            if track.berms.count > 1 {
                track.berms[1].hold = 0.25
                track.berms[1].squish = 0.5
            }
            let saved = store.save(blueprint: track)
            #expect(saved.berms[0].hold == 0.4)
            #expect(saved.berms[0].squish == 0.65)
            #expect(TrackCatalog.blueprint(id: saved.id)?.berms[0].hold == 0.4)
            #expect(TrackCatalog.blueprint(id: saved.id)?.berms[0].squish == 0.65)

            // What a relaunch reads: a new store on the same defaults.
            let reloaded = CustomTrackStore(defaults: defaults).customTracks
            let loaded = reloaded.first { $0.id == saved.id }
            #expect(loaded?.berms[0].hold == 0.4)
            #expect(loaded?.berms[0].squish == 0.65)
            if track.berms.count > 1 {
                #expect(loaded?.berms[1].hold == 0.25)
                #expect(loaded?.berms[1].squish == 0.5)
            }

            // The raw JSON on disk still has the keys, so they cannot be
            // dropped on encode and defaulted back to 100% hold / 0% squish.
            let data = defaults.data(forKey: "AstroCross.CustomTracks")
            let json = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
            #expect(json.contains("\"hold\":"))
            #expect(json.contains("\"squish\":"))

            // Opening the builder runs these migrations; they must keep feel.
            let prepared = saved.migratingPieceBerms().paintingInsideBerms(from: TrackGeometry(blueprint: saved))
            #expect(prepared.berms[0].hold == 0.4)
            #expect(prepared.berms[0].squish == 0.65)
        }
    }
}
