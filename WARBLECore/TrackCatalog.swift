import Foundation

/// The circuits. Each is laid out as pieces and checked by the tests: it
/// closes, its rails never fold even fully bent, and no stretch of it comes
/// close enough to another stretch for a ship to jump the gap.
///
/// Tracks are short and fat: a few big bends that fill the screen, about
/// nine ships wide all the way round, so the racing is about lines and passes.
public enum TrackCatalog {
    public typealias P = TrackBlueprint.Piece

    /// The stock tracks: each as reshaped in the builder and exported into
    /// `WARBLECore/Tracks/<id>.json` where it has been, otherwise as laid out
    /// in `sourceBlueprints`, then every exported track with an id of its own
    /// after them. These are what race online, so a reshaped or added
    /// built-in ships to every pilot at once.
    public static let builtInBlueprints: [TrackBlueprint] = {
        var bundled: [String: TrackBlueprint] = [:]
        var added: [TrackBlueprint] = []
        for blueprint in bundledBlueprints where bundled[blueprint.id] == nil {
            bundled[blueprint.id] = blueprint
            if !sourceBlueprints.contains(where: { $0.id == blueprint.id }) { added.append(blueprint) }
        }
        return sourceBlueprints.map { bundled[$0.id] ?? $0 } + added
    }()

    /// The basic layouts, as laid out in code before any reshape: what the
    /// builder offers to start a track from.
    public static var templates: [TrackBlueprint] { sourceBlueprints }

    /// Every exported track file shipped in the bundle.
    static var bundledTrackFiles: [URL] {
        #if SWIFT_PACKAGE
        let bundle = Bundle.module
        #else
        let bundle = Bundle(for: TrackBundleToken.self)
        #endif
        return (bundle.urls(forResourcesWithExtension: "json", subdirectory: "Tracks") ?? [])
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    enum BundledTrackError: Error, CustomStringConvertible {
        case unsolvable(file: String, problem: String)
        case unknownID(file: String, id: String)
        case misnamed(file: String, id: String)

        var description: String {
            switch self {
            case let .unsolvable(file, problem): "\(file) does not solve: \(problem)"
            case let .unknownID(file, id): "\(file) is \(id), a custom track's id"
            case let .misnamed(file, id): "\(file) holds \(id), so it should be \(id).json"
            }
        }
    }

    /// One exported track, only if it would race: a built-in's own id (a
    /// stock one, or a new one named after its file), and a loop that closes.
    static func readBundled(_ url: URL) throws -> TrackBlueprint {
        let blueprint = try JSONDecoder().decode(TrackBlueprint.self, from: Data(contentsOf: url))
        guard !blueprint.id.hasPrefix("custom_") else {
            throw BundledTrackError.unknownID(file: url.lastPathComponent, id: blueprint.id)
        }
        guard url.deletingPathExtension().lastPathComponent == blueprint.id else {
            throw BundledTrackError.misnamed(file: url.lastPathComponent, id: blueprint.id)
        }
        if let problem = TrackGeometry.validate(blueprint: blueprint) {
            throw BundledTrackError.unsolvable(file: url.lastPathComponent, problem: problem)
        }
        return blueprint
    }

    private static var bundledBlueprints: [TrackBlueprint] {
        bundledTrackFiles.compactMap { url in
            do {
                return try readBundled(url)
            } catch {
                // The track as laid out in code races instead. The catalog
                // tests fail on a file like this, so it never ships.
                print("AstroCross: skipping bundled track \(url.lastPathComponent): \(error)")
                return nil
            }
        }
    }

    /// Professional layouts in code (`ProfessionalLayouts.swift`). Bundled
    /// `Tracks/<id>.json` exports, when present, still override a matching id.
    static let sourceBlueprints: [TrackBlueprint] = ProfessionalLayouts.all
 
    nonisolated(unsafe) public static var customBlueprints: [TrackBlueprint] = []

    /// A track as it goes into the repo from the builder. A fork still under
    /// its built-in's name ("Oval" or "Oval (Custom)") goes home as that
    /// built-in. A fork renamed to another built-in's name reshapes that one.
    /// Any other name is a new track: the pilot's name kept, its id made from it.
    public static func exported(_ blueprint: TrackBlueprint) -> TrackBlueprint {
        var copy = blueprint
        if let origin = blueprint.origin, let source = builtInBlueprints.first(where: { $0.id == origin }) {
            if blueprint.name == source.name || blueprint.name == "\(source.name) (Custom)" {
                copy.id = origin
                copy.name = source.name
            } else if let named = builtInBlueprints.first(where: { $0.name == blueprint.name }) {
                copy.id = named.id
            } else {
                let slug = String(blueprint.name.lowercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) })
                copy.id = slug.isEmpty ? origin : slug
            }
        }
        copy.origin = nil
        return copy.migratingPieceBerms()
    }

    public static func exportData(_ blueprint: TrackBlueprint) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(exported(blueprint))
    }

    /// Built-in ids are reserved: a custom track may never take one, or every
    /// lookup here would hand back the built-in and the pilot's edits would
    /// vanish between the builder and the grid.
    public static func isBuiltIn(id: String) -> Bool {
        builtInBlueprints.contains { $0.id == id }
    }

    /// An id no track in the catalog is using, seeded from `base`.
    public static func freshCustomID(basedOn base: String) -> String {
        let root = base.hasPrefix("custom_") ? base : "custom_\(base)"
        var candidate = "\(root)_\(Int(Date().timeIntervalSince1970))"
        var bump = 1
        while contains(candidate) {
            candidate = "\(root)_\(Int(Date().timeIntervalSince1970))_\(bump)"
            bump += 1
        }
        return candidate
    }

    /// Every track, one entry per id. A custom track always wins its id, so a
    /// saved edit is what gets raced, listed and voted on.
    public static var blueprints: [TrackBlueprint] {
        let customIDs = Set(customBlueprints.map(\.id))
        return builtInBlueprints.filter { !customIDs.contains($0.id) } + customBlueprints
    }

    private static let builtInTracks: [TrackGeometry] = builtInBlueprints.map(TrackGeometry.init(blueprint:))

    /// The customs as last solved, next to the blueprints they were solved
    /// from. `all` and `track(id:)` are read several times a garage render
    /// and solving a track is the expensive part, so it is redone only when
    /// `customBlueprints` holds different values.
    private final class SolvedCustoms: @unchecked Sendable {
        private let lock = NSLock()
        private var blueprints: [TrackBlueprint] = []
        private var tracks: [TrackGeometry] = []

        func tracks(for wanted: [TrackBlueprint]) -> [TrackGeometry] {
            lock.lock()
            let hit = wanted == blueprints ? tracks : nil
            lock.unlock()
            if let hit { return hit }
            let solved = wanted.compactMap { bp -> TrackGeometry? in
                guard TrackGeometry.canSolve(blueprint: bp) else { return nil }
                return TrackGeometry(blueprint: bp)
            }
            lock.lock()
            (blueprints, tracks) = (wanted, solved)
            lock.unlock()
            return solved
        }
    }

    private static let solvedCustoms = SolvedCustoms()

    public static var all: [TrackGeometry] {
        let customTracks = solvedCustoms.tracks(for: customBlueprints)
        // Only a custom that actually solves may shadow a built-in, so a
        // half-finished save can never take a stock track off the grid.
        let customIDs = Set(customTracks.map(\.id))
        return builtInTracks.filter { !customIDs.contains($0.id) } + customTracks
    }

    public static let defaultID = "soggygram"

    public static func contains(_ id: String) -> Bool {
        blueprints.contains { $0.id == id }
    }

    // Never insert a host's blueprint into the guest's garage. Compare the
    // entire blueprint so edits under an existing ID invalidate the cache.
    private static let solvedMatch = SolvedCustoms()

    public static func matchTrack(_ course: OnlineCourse) -> TrackGeometry {
        solvedMatch.tracks(for: [course.blueprint])[0]
    }

    /// Tracks that can be voted on and loaded by ID alone.
    public static var onlineTracks: [TrackGeometry] { builtInTracks }

    /// Forces every online geometry to load now so the first GO after a
    /// lobby does not pay that cost on a race frame.
    @discardableResult
    public static func prewarmOnlineTracks() -> Int {
        onlineTracks.count
    }

    public static func racesOnline(_ id: String) -> Bool {
        isBuiltIn(id: id)
    }

    public static func blueprint(id: String) -> TrackBlueprint? {
        blueprints.first { $0.id == id }
    }

    public static func track(id: String) -> TrackGeometry {
        all.first { $0.id == id } ?? builtInTracks[0]
    }
}

/// Finds the framework's own bundle when built by Xcode rather than SwiftPM.
private final class TrackBundleToken {}

public extension TrackCatalog {
    /// Auto laps race about the same distance everywhere: seven laps of Oval
    /// (two thirds of the old ten, Ian 2026-12-21).
    static let autoLapDistance = 160.0
    static let autoLapRange = 2 ... 7

    /// Two laps on the long tracks, up to seven on short ones like Oval; a
    /// track sitting halfway between two counts gets the extra lap.
    static func laps(forLength length: Double) -> Int {
        guard length > 0 else { return autoLapRange.lowerBound }
        let count = Int((autoLapDistance / length).rounded(.toNearestOrAwayFromZero))
        return min(autoLapRange.upperBound, max(autoLapRange.lowerBound, count))
    }
}
