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

    private static let hairpinLane = 0.33

    /// Three-quarters of a turn: a hairpin, a square corner the other way,
    /// and a second hairpin, ending ninety degrees round from where it began.
    private static func lobe(left: Bool) -> [P] {
        let turn = { (radius: Double, degrees: Double, halfWidth: Double) -> P in
            left ? .left(radius, degrees, halfWidth) : .right(radius, degrees, halfWidth)
        }
        let against = { (radius: Double, degrees: Double, halfWidth: Double) -> P in
            left ? .right(radius, degrees, halfWidth) : .left(radius, degrees, halfWidth)
        }
        return [
            turn(0.55, 180, hairpinLane),
            .straight(0.6, hairpinLane),
            against(0.8, 90, wide),
            .straight(1.0, hairpinLane),
            turn(0.55, 180, hairpinLane),
        ]
    }

    public static let builtInBlueprints: [TrackBlueprint] = [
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
                .straight(4.95, 0.43, to: 0.65),
                .left(1.13, 40, 0.72),
                .left(1.13, 50, 0.72, .berm(side: .right, depth: 0.08)),
                .straight(0.45, 0.6),
                .left(0.95, 115, 0.46, to: 0.53, .berm(side: .right, depth: 0.08)),
                .straight(1.1, 0.62),
                .right(0.97, 105, 0.5, to: 0.38, .berm(side: .left, depth: 0.08)),
                .straight(0.3, 0.43),
                .right(0.83, 90, 0.46, to: 0.48, .berm(side: .left, depth: 0.08)),
                .straight(2.2, 0.58),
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
                .left(1.21, 90, 0.31, to: 0.48),
                .straight(0.5, 0.31, teethLeft),
                .left(0.79, 165, 0.43, to: 0.24),
                .straight(0.36, 0.43),
                .right(0.72, 135, 0.43, to: 0.55),
                .right(0.87, 90, 0.43, to: 0.94, teethRight),
                .left(1.17, 60, 0.74, to: 0.65),
                .flex(0.67, to: 0.22),
                .left(0.72, 90, 0.74, to: 0.86),
                .straight(0.36, 0.65),
                .right(0.72, 90, 0.43),
                .straight(0.36, 0.74, to: 0.43),
                .right(0.72, 90, 0.43),
                .straight(0.36, 0.43),
                .left(0.72, 90, 0.94, to: 0.43),
                .straight(2.16, 0.6, to: 0.72),
                .left(0.72, 90, 0.98, to: 1.15),
                .straight(0.36, 0.94, to: 0.89),
                .left(0.72, 90, 0.67, to: 0.89),
                .straight(0.36, 0.43),
                .right(0.72, 90, 0.96),
                .straight(0.36, 1.06),
                .right(0.72, 90, 0.94, to: 0.43),
                .straight(0.36, 0.43),
                .left(0.72, 90, 0.43),
                .straight(0.36, 0.43),
                .left(0.72, 90, 0.43),
                .straight(1.85, 0.29, to: 0.19, kickers),
                .left(0.72, 90, 0.43),
                .straight(0.36, 0.43),
                .right(0.72, 90, 0.43, to: 1.15),
                .straight(0.36, 0.94),
                .right(0.72, 90, 0.91, to: 0.72),
                .straight(0.36, 0.43),
                .left(0.72, 90, 0.43),
                .straight(0.36, 0.43),
                .left(0.72, 90, 0.43),
                .straight(2.16, 0.19),
                .right(0.72, 90, 0.86),
                .straight(0.36, 0.72, to: 0.96),
                .right(0.72, 90, 1.15),
                .straight(2.16, 0.89, to: 0.77),
                .left(0.72, 90, 0.79),
                .straight(0.36, 0.43, to: 0.19),
                .left(0.72, 90, 0.72, to: 0.43),
                .straight(0.36, 0.43),
                .right(0.61, 90, 0.41, to: 0.24),
                .straight(0.36, 0.74),
                .right(0.72, 90, 0.72),
                .straight(0.36, 0.43),
                .left(0.72, 90, 1.1, to: 0.43),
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
            name: "Lasso",
            blurb: "An oval with a loop off the front straight that doubles back over itself.",
            pieces: [
                .flex(wide, kickers),
                .straight(0.3, wide),
                .right(1.0, 45, wide),
                .straight(2.6, wide),
                .right(1.0, 135, wide),
                .right(1.0, 135, wide).bridge,
                .straight(2.6, wide).bridge,
                .right(1.0, 45, wide).bridge,
                .straight(0.6, wide).bridge,
                .left(1.1, 90, wide),
                .flex(wide),
                .left(1.1, 90, wide),
                .straight(6.0, wide),
                .left(1.1, 90, wide),
                .straight(0.4, wide),
                .left(1.1, 90, wide),
            ]
        ),
        TrackBlueprint(
            id: "serpent",
            name: "Serpent",
            blurb: "Seven hairpins snaking wall to wall, then one long drag home.",
            pieces: [
                .flex(wide, kickers),
                .left(0.72, 90, wide),
                .flex(wide),
                .left(0.72, 180, wide),
                .straight(0.36, wide),
                .right(0.72, 180, wide),
                .straight(0.36, wide),
                .left(0.72, 180, wide),
                .straight(0.36, wide),
                .right(0.72, 180, wide),
                .straight(0.36, wide),
                .left(0.72, 180, wide),
                .straight(0.36, wide),
                .right(0.72, 180, wide),
                .straight(0.36, wide),
                .left(0.72, 180, wide),
                .straight(2.16, wide),
                .left(0.72, 90, wide),
            ]
        ),
        TrackBlueprint(
            id: "oval",
            name: "Oval",
            blurb: "Two long straights and two big bends. Flat out, all lines.",
            pieces: [
                .straight(4.0, wide, kickers),
                .left(1.25, 90, wide),
                .flex(wide),
                .left(1.25, 90, wide),
                .flex(wide),
                .left(1.25, 90, wide),
                .straight(0.3, wide),
                .left(1.25, 90, wide),
            ]
        ),
        TrackBlueprint(
            id: "wedge",
            name: "Wedge",
            blurb: "Three turns: a square corner, a sweeper and a hairpin.",
            pieces: [
                .straight(4.6, wide, kickers),
                .left(1.0, 90, wide),
                .flex(wide),
                .left(1.0, 106, wide),
                .flex(wide),
                .left(1.0, 164, wide),
            ]
        ),
        TrackBlueprint(
            id: "kidney",
            name: "Kidney",
            blurb: "An oval with a dip in the back straight to fight over.",
            pieces: [
                .straight(3.8, wide, kickers),
                .left(1.2, 90, wide),
                .flex(wide),
                .left(1.2, 90, wide),
                .straight(0.5, wide),
                .left(1.0, 40, wide),
                .right(1.0, 80, wide),
                .left(1.0, 40, wide),
                .flex(wide),
                .left(1.2, 90, wide),
                .straight(0.3, wide),
                .left(1.2, 90, wide),
            ]
        ),
    ]
 
    nonisolated(unsafe) public static var customBlueprints: [TrackBlueprint] = []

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

    public static var all: [TrackGeometry] {
        let customTracks = customBlueprints.compactMap { bp -> TrackGeometry? in
            guard TrackGeometry.canSolve(blueprint: bp) else { return nil }
            return TrackGeometry(blueprint: bp)
        }
        // Only a custom that actually solves may shadow a built-in, so a
        // half-finished save can never take a stock track off the grid.
        let customIDs = Set(customTracks.map(\.id))
        return builtInTracks.filter { !customIDs.contains($0.id) } + customTracks
    }

    public static let defaultID = "iansmaze"

    public static func contains(_ id: String) -> Bool {
        blueprints.contains { $0.id == id }
    }

    public static func blueprint(id: String) -> TrackBlueprint? {
        blueprints.first { $0.id == id }
    }

    public static func track(id: String) -> TrackGeometry {
        all.first { $0.id == id } ?? builtInTracks[0]
    }
}
