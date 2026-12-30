import Foundation

/// The circuits. Each is laid out as pieces and checked by the tests: it
/// closes, its rails never fold even fully bent, and no stretch of it comes
/// close enough to another stretch for a ship to jump the gap.
///
/// Tracks are short and fat: a few big bends that fill the screen, about
/// nine ships wide all the way round, so the racing is about lines and passes.
public enum TrackCatalog {
    public typealias P = TrackBlueprint.Piece

    private static let wide = 0.45
    private static let kickers = TrackBlueprint.Warble.alternating(wavelength: 0.9, depth: 0.04)
    private static let teethLeft = TrackBlueprint.Warble.teeth(side: .left, spacing: 0.35, depth: 0.06)
    private static let teethRight = TrackBlueprint.Warble.teeth(side: .right, spacing: 0.35, depth: 0.06)
    private static let rollers = TrackBlueprint.Warble.whoops(wavelength: 0.8, depth: 0.05)
    /// A corner is banked on its outside wall, so a left turn berms the right
    /// rail and a right turn the left. Bunkers go on the straights instead:
    /// a piece carries one warble, so a bermed corner has no room for teeth.
    private static let bermLeft = TrackBlueprint.Warble.berm(side: .left, depth: 0.08)
    private static let bermRight = TrackBlueprint.Warble.berm(side: .right, depth: 0.08)

    private static let hairpinLane = 0.33

    /// Three-quarters of a turn: a hairpin, a square corner the other way,
    /// and a second hairpin, ending ninety degrees round from where it began.
    private static func lobe(left: Bool) -> [P] {
        let turn = { (radius: Double, degrees: Double, halfWidth: Double, warble: TrackBlueprint.Warble?) -> P in
            left ? .left(radius, degrees, halfWidth, warble) : .right(radius, degrees, halfWidth, warble)
        }
        let against = { (radius: Double, degrees: Double, halfWidth: Double, warble: TrackBlueprint.Warble?) -> P in
            left ? .right(radius, degrees, halfWidth, warble) : .left(radius, degrees, halfWidth, warble)
        }
        // The lobe mirrors, so its furniture mirrors with it: the bank is
        // always on the outside of the corner and the teeth on the inside.
        let turnBerm = left ? bermRight : bermLeft
        let againstBerm = left ? bermLeft : bermRight
        let insideTeeth = left ? teethLeft : teethRight
        return [
            turn(0.55, 180, hairpinLane, turnBerm),
            .straight(0.6, hairpinLane, insideTeeth),
            against(0.8, 90, wide, againstBerm),
            .straight(1.0, hairpinLane, rollers),
            turn(0.55, 180, hairpinLane, turnBerm),
        ]
    }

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

    static let sourceBlueprints: [TrackBlueprint] = [
        // Ian's, from the Track Builder: tapered lanes, teeth, and a Gravity Berm.
        TrackBlueprint(
            id: "iansmaze",
            name: "Ian's Maze",
            blurb: "Banked Gravity Berms and racing lines the entire course.",
            pieces: [
                .flex(0.7, to: 0.43, kickers),
                .left(2.11, 105, 0.62, to: 0.48, .berm(side: .right, depth: 0.08)),
                .right(0.99, 130, 0.5, to: 0.46, .berm(side: .left, depth: 0.08)),
                .right(0.71, 55, 0.46, .berm(side: .left, depth: 0.08)),
                .flex(0.38, to: 0.53),
                .left(0.99, 80, 0.55, to: 0.5, .berm(side: .right, depth: 0.08)),
                .straight(0.15, 0.48),
                .left(1.05, 125, 0.48, .berm(side: .right, depth: 0.08)),
                .straight(3.1, 0.62, to: 0.34, kickers),
                .left(1.17, 45, 0.38, .berm(side: .right, depth: 0.08)),
                .straight(4.95, 0.43, to: 0.65, teethLeft),
                .left(1.13, 40, 0.72, bermRight),
                .left(1.13, 50, 0.72, .berm(side: .right, depth: 0.08)),
                .straight(0.45, 0.6),
                .left(0.95, 115, 0.46, to: 0.53, .berm(side: .right, depth: 0.08)),
                .straight(1.1, 0.62, rollers),
                .right(0.97, 105, 0.5, to: 0.38, .berm(side: .left, depth: 0.08)),
                .straight(0.3, 0.43),
                .right(0.83, 90, 0.46, to: 0.48, .berm(side: .left, depth: 0.08)),
                .straight(2.2, 0.58, teethRight),
                .right(1.25, 65, 0.43, .berm(side: .left, depth: 0.08)),
                .straight(2.5, 0.43, to: 0.29, kickers),
                .left(1.19, 65, 0.43, .berm(side: .right, depth: 0.08)),
                .straight(0.3, 0.41),
                .left(0.93, 105, 0.46, .berm(side: .right, depth: 0.08)),
                .straight(0.4, 0.43),
                .left(1.07, 75, 0.43, .berm(side: .right, depth: 0.08)),
                .right(1.03, 115, 0.5, .berm(side: .left, depth: 0.08)),
                .right(0.81, 50, 0.36, .berm(side: .left, depth: 0.08)),
                .left(0.99, 75, 0.43, .berm(side: .right, depth: 0.08)),
                .left(1.03, 90, 0.55, to: 0.6, .berm(side: .right, depth: 0.08)),
            ]
        ),
        // Ian's second, from the Track Builder: 54 pieces.
        TrackBlueprint(
            id: "omega",
            name: "Omega",
            blurb: "Built in the Track Builder.",
            pieces: [
                .flex(0.6, to: 0.26, teethLeft),
                .left(1.21, 90, 0.31, to: 0.48, bermRight),
                .straight(0.5, 0.31, teethLeft),
                .left(0.79, 165, 0.43, to: 0.24, bermRight),
                .straight(0.36, 0.43),
                .right(0.72, 135, 0.43, to: 0.55, bermLeft),
                .right(0.87, 90, 0.43, to: 0.94, teethRight),
                .left(1.17, 60, 0.74, to: 0.65, bermRight),
                .flex(0.67, to: 0.22),
                .left(0.72, 90, 0.74, to: 0.86, bermRight),
                .straight(0.36, 0.65),
                .right(0.72, 90, 0.43, bermLeft),
                .straight(0.36, 0.74, to: 0.43),
                .right(0.72, 90, 0.43, bermLeft),
                .straight(0.36, 0.43),
                .left(0.72, 90, 0.94, to: 0.43, bermRight),
                .straight(2.16, 0.6, to: 0.72, rollers),
                .left(0.72, 90, 0.98, to: 1.15, bermRight),
                .straight(0.36, 0.94, to: 0.89),
                .left(0.72, 90, 0.67, to: 0.89, bermRight),
                .straight(0.36, 0.43),
                .right(0.72, 90, 0.96, bermLeft),
                .straight(0.36, 1.06),
                .right(0.72, 90, 0.94, to: 0.43, bermLeft),
                .straight(0.36, 0.43),
                .left(0.72, 90, 0.43, bermRight),
                .straight(0.36, 0.43),
                .left(0.72, 90, 0.43, bermRight),
                .straight(1.85, 0.29, to: 0.19, kickers),
                .left(0.72, 90, 0.43, bermRight),
                .straight(0.36, 0.43),
                .right(0.72, 90, 0.43, to: 1.15, bermLeft),
                .straight(0.36, 0.94),
                .right(0.72, 90, 0.91, to: 0.72, bermLeft),
                .straight(0.36, 0.43),
                .left(0.72, 90, 0.43, bermRight),
                .straight(0.36, 0.43),
                .left(0.72, 90, 0.43, bermRight),
                .straight(2.16, 0.19),
                .right(0.72, 90, 0.86, bermLeft),
                .straight(0.36, 0.72, to: 0.96),
                .right(0.72, 90, 1.15, bermLeft),
                .straight(2.16, 0.89, to: 0.77, teethLeft),
                .left(0.72, 90, 0.79, bermRight),
                .straight(0.36, 0.43, to: 0.19),
                .left(0.72, 90, 0.72, to: 0.43, bermRight),
                .straight(0.36, 0.43),
                .right(0.61, 90, 0.41, to: 0.24, bermLeft),
                .straight(0.36, 0.74),
                .right(0.72, 90, 0.72, bermLeft),
                .straight(0.36, 0.43),
                .left(0.72, 90, 1.1, to: 0.43, bermRight),
                .straight(0.36, 0.86, to: 0.43),
                .left(0.72, 90, 0.29),
            ]
        ),
        // A figure eight: the back leg flies over the front one. Each lobe is
        // two tight hairpins you take by turning the nose and burning.
        TrackBlueprint(
            id: "crossover",
            name: "Crossover",
            blurb: "A figure eight with a bridge over the middle and four hairpins.",
            pieces: [.flex(wide, kickers)] + lobe(left: true)
                + [.flex(wide).bridge] + lobe(left: false)
        ),
        // An oval with a loop hanging off the front straight: round the loop
        // and back over your own road on a bridge.
        TrackBlueprint(
            id: "lasso",
            name: "Led Tasso",
            blurb: "An oval with a loop off the front straight that doubles back over itself.",
            pieces: [
                .flex(wide, kickers),
                .straight(0.3, wide),
                .right(1.0, 45, wide, bermLeft),
                .straight(2.6, wide, teethRight),
                .right(1.0, 135, wide, bermLeft),
                .right(1.0, 135, wide, bermLeft).bridge,
                .straight(2.6, wide, rollers).bridge,
                .right(1.0, 45, wide, bermLeft).bridge,
                .straight(0.6, wide).bridge,
                .left(1.1, 90, wide, bermRight),
                .flex(wide),
                .left(1.1, 90, wide, bermRight),
                .straight(6.0, wide, kickers),
                .left(1.1, 90, wide, bermRight),
                .straight(0.4, wide),
                .left(1.1, 90, wide, bermRight),
            ]
        ),
        TrackBlueprint(
            id: "serpent",
            name: "Serpent",
            blurb: "Seven hairpins snaking wall to wall, then one long drag home.",
            pieces: [
                .flex(wide, kickers),
                .left(0.72, 90, wide, bermRight),
                .flex(wide),
                .left(0.72, 180, wide, bermRight),
                .straight(0.36, wide, teethLeft),
                .right(0.72, 180, wide, bermLeft),
                .straight(0.36, wide, teethRight),
                .left(0.72, 180, wide, bermRight),
                .straight(0.36, wide, teethLeft),
                .right(0.72, 180, wide, bermLeft),
                .straight(0.36, wide, teethRight),
                .left(0.72, 180, wide, bermRight),
                .straight(0.36, wide, teethLeft),
                .right(0.72, 180, wide, bermLeft),
                .straight(0.36, wide, teethRight),
                .left(0.72, 180, wide, bermRight),
                .straight(2.16, wide, rollers),
                .left(0.72, 90, wide, bermRight),
            ]
        ),
        TrackBlueprint(
            id: "oval",
            name: "Oval",
            blurb: "Two long straights and two big bends. Flat out, all lines.",
            // Two pieces here are measuring instruments as much as track: the
            // opening straight's bare rhythm section is what the kicker test
            // reads its rail dips from, and the second flex is the dead-flat
            // stretch nine physics tests set their ships down on. Leave both
            // exactly as they are when adding furniture.
            pieces: [
                .straight(4.0, wide, kickers),
                .left(1.25, 90, wide, bermRight),
                .flex(wide, teethRight),
                .left(1.25, 90, wide, bermRight),
                .flex(wide),
                .left(1.25, 90, wide, bermRight),
                .straight(0.3, wide),
                .left(1.25, 90, wide, bermRight),
            ]
        ),
        TrackBlueprint(
            id: "wedge",
            name: "Wedge E",
            blurb: "Three turns: a square corner, a sweeper and a hairpin.",
            pieces: [
                .straight(4.6, wide, kickers),
                .left(1.0, 90, wide, bermRight),
                .flex(wide, teethLeft),
                .left(1.0, 106, wide, bermRight),
                .flex(wide),
                .left(1.0, 164, wide, bermRight),
            ]
        ),
        TrackBlueprint(
            id: "claw",
            name: "DaClaww",
            blurb: "An oval with a dip in the back straight to fight over.",
            pieces: [
                .straight(3.8, wide, kickers),
                .left(1.2, 90, wide, bermRight),
                .flex(wide),
                .left(1.2, 90, wide, bermRight),
                .straight(0.5, wide, teethLeft),
                .left(1.0, 40, wide, bermRight),
                .right(1.0, 80, wide, bermLeft),
                .left(1.0, 40, wide, bermRight),
                .flex(wide),
                .left(1.2, 90, wide, bermRight),
                .straight(0.3, wide),
                .left(1.2, 90, wide, bermRight),
            ]
        ),
    ]
 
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
