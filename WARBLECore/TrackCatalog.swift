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

    public static let blueprints: [TrackBlueprint] = [
        // Ian's, from the Track Builder: tapered lanes, teeth, 30 pieces.
        TrackBlueprint(
            id: "iansmaze",
            name: "Ian's Maze",
            blurb: "Built in the Track Builder.",
            pieces: [
                .flex(0.7, to: 0.43, kickers),
                .left(2.11, 105, 0.62, to: 0.48, teethLeft),
                .right(0.99, 130, 0.5, to: 0.46),
                .right(0.71, 55, 0.46),
                .flex(0.38, to: 0.53, teethLeft),
                .left(0.99, 80, 0.55, to: 0.5, teethLeft),
                .straight(0.15, 0.48),
                .left(1.05, 125, 0.48),
                .straight(3.1, 0.62, to: 0.34, kickers),
                .left(1.17, 45, 0.38),
                .straight(4.95, 0.43, to: 0.65),
                .left(1.13, 90, 0.6),
                .straight(0.45, 0.6),
                .left(0.95, 115, 0.46, to: 0.53),
                .straight(1.1, 0.62),
                .right(0.97, 105, 0.5, to: 0.38),
                .straight(0.3, 0.43),
                .right(0.83, 90, 0.46, to: 0.48),
                .straight(2.2, 0.58),
                .right(1.25, 65, 0.43),
                .straight(2.5, 0.43, to: 0.29, kickers),
                .left(1.19, 65, 0.43),
                .straight(0.3, 0.41),
                .left(0.93, 105, 0.46),
                .straight(0.4, 0.43),
                .left(1.07, 75, 0.43),
                .right(1.03, 115, 0.5, teethRight),
                .right(0.81, 50, 0.36),
                .left(0.99, 75, 0.43, teethLeft),
                .left(1.03, 90, 0.55, to: 0.6, teethRight),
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

    public static let all: [TrackGeometry] = blueprints.map(TrackGeometry.init(blueprint:))

    public static let defaultID = "iansmaze"

    public static func contains(_ id: String) -> Bool {
        blueprints.contains { $0.id == id }
    }

    public static func blueprint(id: String) -> TrackBlueprint? {
        blueprints.first { $0.id == id }
    }

    public static func track(id: String) -> TrackGeometry {
        all.first { $0.id == id } ?? all[0]
    }
}
