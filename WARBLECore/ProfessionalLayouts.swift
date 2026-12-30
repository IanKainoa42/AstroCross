import Foundation

/// Clean racing-circuit blueprints for the built-in catalog.
/// Each layout closes with exactly two flex straights, banks the outside of
/// every corner, and keeps bunkers on the straights.
enum ProfessionalLayouts {
    typealias P = TrackBlueprint.Piece

    private static let wide = 0.45
    /// Bristler's rhythm boxes need more road than the default lane so pockets
    /// and parallel straights stay passable.
    private static let stadiumLane = 0.52
    private static let hairpinLane = 0.33
    private static let kickers = TrackBlueprint.Warble.alternating(wavelength: 0.9, depth: 0.04)
    private static let teethLeft = TrackBlueprint.Warble.teeth(side: .left, spacing: 0.35, depth: 0.06)
    private static let teethRight = TrackBlueprint.Warble.teeth(side: .right, spacing: 0.35, depth: 0.06)
    private static let rollers = TrackBlueprint.Warble.whoops(wavelength: 0.8, depth: 0.05)
    /// A corner is banked on its outside wall, so a left turn berms the right
    /// rail and a right turn the left. Bunkers go on the straights instead:
    /// a piece carries one warble, so a bermed corner has no room for teeth.
    private static let bermLeft = TrackBlueprint.Warble.berm(side: .left, depth: 0.08)
    private static let bermRight = TrackBlueprint.Warble.berm(side: .right, depth: 0.08)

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

    /// Same hairpin lobe as `lobe(left:)`, stretched so a figure eight can
    /// land in the 35–42 lap-length band without changing the turn count.
    private static func longLobe(left: Bool) -> [P] {
        let turn = { (radius: Double, degrees: Double, halfWidth: Double, warble: TrackBlueprint.Warble?) -> P in
            left ? .left(radius, degrees, halfWidth, warble) : .right(radius, degrees, halfWidth, warble)
        }
        let against = { (radius: Double, degrees: Double, halfWidth: Double, warble: TrackBlueprint.Warble?) -> P in
            left ? .right(radius, degrees, halfWidth, warble) : .left(radius, degrees, halfWidth, warble)
        }
        let turnBerm = left ? bermRight : bermLeft
        let againstBerm = left ? bermLeft : bermRight
        let insideTeeth = left ? teethLeft : teethRight
        return [
            turn(0.75, 180, hairpinLane, turnBerm),
            .straight(1.3, hairpinLane, insideTeeth),
            against(1.05, 90, wide, againstBerm),
            .straight(2.0, hairpinLane, rollers),
            turn(0.75, 180, hairpinLane, turnBerm),
        ]
    }

    static let all: [TrackBlueprint] = [
        berbymedo, bozo, bristler, claw, command, croikey, crossover,
        floopfinity, gatepick, iansmaze, itzakadoozie, koru, kraken,
        ladylamp, lasso, meollow, omega, outerbowl, oval, pinwheel,
        ribbon, serpent, sharkbait, shaveice, snapback, soggygram,
        treblecliffs, warble, warpular, wedge, wetzel, whoopyard, wigglywoo,
    ].sorted { $0.id < $1.id }

    // MARK: - Physics oval (indices pinned)

    /// Two pieces here are measuring instruments as much as track: the
    /// opening straight's bare kickers, and the second flex, a dead-flat
    /// stretch the physics tests set their ships down on.
    private static let oval = TrackBlueprint(
        id: "oval",
        name: "Oval",
        blurb: "Two long straights and two big bends. Flat out, all lines.",
        pieces: [
            .straight(5.2, wide, kickers),
            .left(1.55, 90, wide, bermRight),
            .flex(wide, teethRight),
            .left(1.55, 90, wide, bermRight),
            .flex(wide),
            .left(1.55, 90, wide, bermRight),
            .straight(5.2, wide),
            .left(1.55, 90, wide, bermRight),
        ]
    )

    // MARK: - Stadium family

    private static let soggygram = TrackBlueprint(
        id: "soggygram",
        name: "Soggy Gram",
        blurb: "Two long straights and two big bends. Flat out, all lines.",
        pieces: [
            .straight(6.4, wide, kickers),
            .left(1.6, 90, wide, bermRight),
            .flex(wide, teethRight),
            .left(1.6, 90, wide, bermRight),
            .flex(wide),
            .left(1.6, 90, wide, bermRight),
            .straight(6.4, wide, rollers),
            .left(1.6, 90, wide, bermRight),
        ]
    )

    private static let ladylamp = TrackBlueprint(
        id: "ladylamp",
        name: "Lady Lamp",
        blurb: "Two long straights and two big bends. Flat out, all lines.",
        pieces: [
            .straight(6.6, wide, kickers),
            .left(1.55, 90, wide, bermRight),
            .flex(wide, teethLeft),
            .left(1.55, 90, wide, bermRight),
            .flex(wide),
            .left(1.55, 90, wide, bermRight),
            .straight(6.2, wide, rollers),
            .left(1.55, 90, wide, bermRight),
        ],
        islands: [
            TrackBlueprint.Island(at: TrackBlueprint.Spot(piece: 0, along: 0.35), across: -0.28, length: 0.5, width: 0.12),
            TrackBlueprint.Island(at: TrackBlueprint.Spot(piece: 0, along: 0.68), across: 0.28, length: 0.5, width: 0.12),
        ]
    )

    private static let meollow = TrackBlueprint(
        id: "meollow",
        name: "Meollow",
        blurb: "Two long straights and two big bends. Flat out, all lines.",
        pieces: [
            .straight(7.0, wide, kickers),
            .left(1.5, 90, wide, bermRight),
            .flex(wide, teethRight),
            .left(1.5, 90, wide, bermRight),
            .flex(wide),
            .left(1.5, 90, wide, bermRight),
            .straight(6.0, wide, rollers),
            .left(1.5, 90, wide, bermRight),
        ],
        rideLines: [
            TrackBlueprint.RideLine(
                points: [
                    TrackBlueprint.InsideLine.Point(at: TrackBlueprint.Spot(piece: 0, along: 0.22), across: 0.12),
                    TrackBlueprint.InsideLine.Point(at: TrackBlueprint.Spot(piece: 0, along: 0.50), across: -0.08),
                    TrackBlueprint.InsideLine.Point(at: TrackBlueprint.Spot(piece: 0, along: 0.78), across: 0.10),
                ],
                curve: true
            ),
        ]
    )

    private static let claw = TrackBlueprint(
        id: "claw",
        name: "DaClaww",
        blurb: "An oval with a dip in the back straight to fight over.",
        pieces: [
            .straight(0.4, wide),
            .straight(12.4, wide, kickers),
            .left(1.45, 90, wide, bermRight),
            .flex(wide, teethRight),
            .left(1.45, 90, wide, bermRight),
            .straight(2.0, wide),
            .left(1.1, 40, wide, bermRight),
            .right(1.1, 80, wide, bermLeft),
            .left(1.1, 40, wide, bermRight),
            .straight(2.0, wide, teethLeft),
            .flex(wide),
            .left(1.45, 90, wide, bermRight),
            .straight(0.35, wide),
            .left(1.45, 90, wide, bermRight),
        ],
        rhythms: [TrackBlueprint.Rhythm(piece: 4, count: 2, depth: 0.24, width: 1.15, toss: 0.35)]
    )

    // MARK: - Figure eights

    private static let crossover = TrackBlueprint(
        id: "crossover",
        name: "Crossover",
        blurb: "A figure eight with a bridge over the middle and four hairpins.",
        pieces: [.flex(wide, kickers)] + longLobe(left: true)
            + [.flex(wide).bridge] + longLobe(left: false)
    )

    private static let shaveice = TrackBlueprint(
        id: "shaveice",
        name: "Shave Ice",
        blurb: "A figure eight with a bridge over the middle and four hairpins.",
        pieces: [.flex(wide, kickers)] + longLobe(left: true)
            + [.flex(wide).bridge] + longLobe(left: false)
    )

    private static let wigglywoo = TrackBlueprint(
        id: "wigglywoo",
        name: "Wiggly Woo",
        blurb: "A figure eight with a bridge over the middle and four hairpins.",
        pieces: [.flex(wide, kickers)] + longLobe(left: false)
            + [.flex(wide).bridge] + longLobe(left: true),
        islands: [
            TrackBlueprint.Island(at: TrackBlueprint.Spot(piece: 2, along: 0.5), across: 0.0, length: 0.45, width: 0.12),
        ]
    )

    // MARK: - Bridged loops

    private static let lasso = TrackBlueprint(
        id: "lasso",
        name: "Led Tasso",
        blurb: "Lasso gone heavy: a loop off the front straight that doubles back over itself.",
        pieces: [
            .flex(wide, kickers),
            .straight(0.4, wide),
            .right(1.15, 45, wide, bermLeft),
            .straight(4.0, wide, teethRight),
            .right(1.15, 135, wide, bermLeft),
            .right(1.15, 135, wide, bermLeft).bridge,
            .straight(4.0, wide, rollers).bridge,
            .right(1.15, 45, wide, bermLeft).bridge,
            .straight(0.7, wide).bridge,
            .left(1.25, 90, wide, bermRight),
            .flex(wide),
            .left(1.25, 90, wide, bermRight),
            .straight(8.4, wide, kickers),
            .left(1.25, 90, wide, bermRight),
            .straight(0.45, wide),
            .left(1.25, 90, wide, bermRight),
        ]
    )

    private static let warpular = TrackBlueprint(
        id: "warpular",
        name: "Warpular",
        blurb: "An oval with a loop off the front straight that doubles back over itself.",
        pieces: [
            .flex(wide, kickers),
            .straight(0.4, wide),
            .right(1.15, 45, wide, bermLeft),
            .straight(3.8, wide, teethRight),
            .right(1.15, 135, wide, bermLeft),
            .right(1.15, 135, wide, bermLeft).bridge,
            .straight(3.8, wide, rollers).bridge,
            .right(1.15, 45, wide, bermLeft).bridge,
            .straight(0.7, wide).bridge,
            .left(1.25, 90, wide, bermRight),
            .flex(wide),
            .left(1.25, 90, wide, bermRight),
            .straight(8.8, wide, kickers),
            .left(1.25, 90, wide, bermRight),
            .straight(0.45, wide),
            .left(1.25, 90, wide, bermRight),
        ],
        pads: [
            TrackBlueprint.SlopePad(at: TrackBlueprint.Spot(piece: 12, along: 0.35), warp: 0.6),
            TrackBlueprint.SlopePad(at: TrackBlueprint.Spot(piece: 12, along: 0.70), warp: 0.6),
        ]
    )

    // MARK: - Hairpin chains

    private static let serpent = TrackBlueprint(
        id: "serpent",
        name: "Superpent",
        blurb: "Seven hairpins snaking wall to wall, then one long drag home.",
        pieces: [
            .straight(5.4, wide, kickers),
            .flex(wide),
            .left(0.95, 90, wide, bermRight),
            .flex(wide),
            .left(0.95, 180, hairpinLane, bermRight),
            .straight(0.75, hairpinLane, teethLeft),
            .right(0.95, 180, hairpinLane, bermLeft),
            .straight(0.75, hairpinLane, teethRight),
            .left(0.95, 180, hairpinLane, bermRight),
            .straight(0.75, hairpinLane, teethLeft),
            .right(0.95, 180, hairpinLane, bermLeft),
            .straight(0.75, hairpinLane, teethRight),
            .left(0.95, 180, hairpinLane, bermRight),
            .straight(6.5, wide, rollers),
            .left(0.95, 90, wide, bermRight),
        ],
        rhythms: [TrackBlueprint.Rhythm(piece: 0, count: 2)]
    )

    private static let koru = TrackBlueprint(
        id: "koru",
        name: "Koru",
        blurb: "Seven hairpins snaking wall to wall, then one long drag home.",
        pieces: [
            .flex(wide, kickers),
            .left(1.05, 90, wide, bermRight),
            .flex(wide, teethRight),
            .left(0.95, 180, hairpinLane, bermRight),
            .straight(0.75, hairpinLane, teethLeft),
            .right(0.95, 180, hairpinLane, bermLeft),
            .straight(0.75, hairpinLane, rollers),
            .left(0.95, 180, hairpinLane, bermRight),
            .straight(0.75, hairpinLane, teethRight),
            .right(0.95, 180, hairpinLane, bermLeft),
            .straight(0.75, hairpinLane, teethLeft),
            .left(0.95, 180, hairpinLane, bermRight),
            .straight(6.2, wide, kickers),
            .left(1.05, 90, wide, bermRight),
        ]
    )

    private static let croikey = TrackBlueprint(
        id: "croikey",
        name: "Croikey!",
        blurb: "Seven hairpins snaking wall to wall, then one long drag home.",
        pieces: [
            .flex(wide, rollers),
            .left(1.0, 90, wide, bermRight),
            .flex(wide),
            .left(0.85, 180, hairpinLane, bermRight),
            .straight(0.7, hairpinLane, teethLeft),
            .right(0.85, 180, hairpinLane, bermLeft),
            .straight(0.7, hairpinLane, teethRight),
            .left(0.85, 180, hairpinLane, bermRight),
            .straight(0.7, hairpinLane, teethLeft),
            .right(0.85, 180, hairpinLane, bermLeft),
            .straight(0.7, hairpinLane, teethRight),
            .left(0.85, 180, hairpinLane, bermRight),
            .straight(7.4, wide, kickers),
            .left(1.0, 90, wide, bermRight),
        ]
    )

    // MARK: - Compact / rhythm

    private static let bristler = TrackBlueprint(
        id: "bristler",
        name: "Bristler",
        blurb: "Tight and bristling: three rhythm sections packed into a small box.",
        pieces: [
            .straight(8.4, stadiumLane, kickers),
            .left(1.5, 90, stadiumLane, bermRight),
            .flex(stadiumLane, teethRight),
            .left(1.5, 90, stadiumLane, bermRight),
            .flex(stadiumLane),
            .left(1.5, 90, stadiumLane, bermRight),
            .straight(8.4, stadiumLane, rollers),
            .left(1.5, 90, stadiumLane, bermRight),
        ],
        rhythms: [
            TrackBlueprint.Rhythm(piece: 0, count: 2, depth: 0.18, width: 1.35),
            TrackBlueprint.Rhythm(piece: 2, count: 2, depth: 0.18, width: 1.35),
            TrackBlueprint.Rhythm(piece: 6, count: 2, depth: 0.18, width: 1.35),
        ]
    )

    // MARK: - Bridge + hairpins

    private static let floopfinity = TrackBlueprint(
        id: "floopfinity",
        name: "Floopfinity",
        blurb: "Hairpins looping over and under a raised crossing, with gravity slopes in the bends.",
        pieces: [
            .flex(wide, kickers),
            .straight(0.4, wide),
            .right(1.15, 45, wide, bermLeft),
            .straight(3.2, wide, teethRight),
            .right(1.15, 135, wide, bermLeft),
            .right(1.15, 135, wide, bermLeft).bridge,
            .straight(3.2, wide, rollers).bridge,
            .right(1.15, 45, wide, bermLeft).bridge,
            .straight(0.7, wide).bridge,
            .left(1.25, 90, wide, bermRight),
            .flex(wide),
            .left(1.25, 90, wide, bermRight),
            .straight(3.2, wide, kickers),
            .left(0.9, 180, hairpinLane, bermRight),
            .straight(0.7, hairpinLane, teethLeft),
            .right(0.9, 180, hairpinLane, bermLeft),
            .straight(4.2, wide, kickers),
            .left(1.25, 90, wide, bermRight),
            .straight(0.45, wide),
            .left(1.25, 90, wide, bermRight),
        ]
    )

    private static let bozo = TrackBlueprint(
        id: "bozo",
        name: "Bozo",
        blurb: "Sweeping bends, tight hairpins and a raised crossing, with berms and lasso handles.",
        pieces: [
            .flex(wide, kickers),
            .straight(0.4, wide),
            .right(1.2, 45, wide, bermLeft),
            .straight(3.2, wide, teethLeft),
            .right(1.2, 135, wide, bermLeft),
            .right(1.2, 135, wide, bermLeft).bridge,
            .straight(3.2, wide, rollers).bridge,
            .right(1.2, 45, wide, bermLeft).bridge,
            .straight(0.7, wide).bridge,
            .left(1.3, 90, wide, bermRight),
            .flex(wide),
            .left(1.3, 90, wide, bermRight),
            .straight(3.2, wide, kickers),
            .left(0.95, 180, hairpinLane, bermRight),
            .straight(0.75, hairpinLane, rollers),
            .right(0.95, 180, hairpinLane, bermLeft),
            .straight(3.4, wide, kickers),
            .left(1.3, 90, wide, bermRight),
            .straight(0.45, wide),
            .left(1.3, 90, wide, bermRight),
        ]
    )

    private static let warble = TrackBlueprint(
        id: "warble",
        name: "Warble",
        blurb: "The long one: crossovers, bridges and a double to throw you.",
        pieces: [.flex(wide, kickers)] + longLobe(left: true)
            + [.flex(wide).bridge] + longLobe(left: false),
        rhythms: [TrackBlueprint.Rhythm(piece: 0, count: 2)]
    )

    // MARK: - Bowls, cliffs, wedges

    private static let berbymedo = TrackBlueprint(
        id: "berbymedo",
        name: "berby medo",
        blurb: "The bowl's outer wall is the jumps, even when that wall is up at the top of the screen.",
        pieces: [
            .straight(6.2, wide, kickers),
            .left(2.2, 120, wide, bermRight),
            .flex(wide, teethRight),
            .left(2.2, 120, wide, bermRight),
            .flex(wide),
            .left(1.5, 60, wide, bermRight),
            .straight(5.0, wide, rollers),
            .left(1.5, 60, wide, bermRight),
        ],
        pads: [
            TrackBlueprint.SlopePad(at: TrackBlueprint.Spot(piece: 0, along: 0.45), warp: 0.6),
            TrackBlueprint.SlopePad(at: TrackBlueprint.Spot(piece: 6, along: 0.55), warp: 0.6),
        ]
    )

    private static let treblecliffs = TrackBlueprint(
        id: "treblecliffs",
        name: "Treble Cliffs",
        blurb: "A long climb and a spiral down, with jumps off the cliffs.",
        pieces: [
            .straight(7.2, wide, kickers),
            .left(1.7, 90, wide, bermRight),
            .flex(wide, teethLeft),
            .left(1.7, 90, wide, bermRight),
            .flex(wide),
            .left(1.6, 90, wide, bermRight),
            .straight(5.6, wide, rollers),
            .left(1.6, 90, wide, bermRight),
        ],
        slopes: [
            TrackBlueprint.BermStretch(
                side: .right,
                from: TrackBlueprint.Spot(piece: 1, along: 0),
                to: TrackBlueprint.Spot(piece: 1, along: 1),
                angle: 0
            ),
            TrackBlueprint.BermStretch(
                side: .right,
                from: TrackBlueprint.Spot(piece: 5, along: 0),
                to: TrackBlueprint.Spot(piece: 5, along: 1),
                angle: 0
            ),
        ]
    )

    private static let wedge = TrackBlueprint(
        id: "wedge",
        name: "Wedge E",
        blurb: "Three turns: a square corner, a sweeper and a hairpin.",
        pieces: [
            .straight(12.0, wide, kickers),
            .left(1.25, 90, wide, bermRight),
            .flex(wide, teethLeft),
            .left(1.45, 106, wide, bermRight),
            .straight(9.0, wide, rollers),
            .flex(wide),
            .left(1.15, 164, wide, bermRight),
        ]
    )

    private static let omega = TrackBlueprint(
        id: "omega",
        name: "Omega",
        blurb: "Built in the Track Builder.",
        pieces: [
            .straight(8.6, wide, kickers),
            .left(1.55, 60, wide, bermRight),
            .flex(wide, teethLeft),
            .left(1.7, 120, wide, bermRight),
            .straight(3.0, wide, rollers),
            .right(1.25, 40, wide, bermLeft),
            .flex(wide),
            .left(1.45, 130, wide, bermRight),
            .straight(6.0, wide, teethRight),
            .left(1.4, 90, wide, bermRight),
        ]
    )

    // MARK: - Flowing 6–10 piece circuits

    private static let iansmaze = TrackBlueprint(
        id: "iansmaze",
        name: "Ian's Maze",
        blurb: "Banked Gravity Berms and racing lines the entire course.",
        pieces: [
            .straight(9.4, wide, kickers),
            .left(1.45, 75, wide, bermRight),
            .flex(wide, teethRight),
            .left(1.5, 105, wide, bermRight),
            .straight(2.8, wide, rollers),
            .right(1.25, 45, wide, bermLeft),
            .flex(wide),
            .left(1.4, 125, wide, bermRight),
            .straight(5.8, wide, teethLeft),
            .left(1.35, 100, wide, bermRight),
        ]
    )

    private static let sharkbait = TrackBlueprint(
        id: "sharkbait",
        name: "Shark Bait",
        blurb: "Ian's Maze with teeth: every line is bitten into by the rails.",
        pieces: [
            .straight(10.2, wide, teethLeft),
            .left(1.4, 80, wide, bermRight),
            .flex(wide, teethRight),
            .left(1.45, 100, wide, bermRight),
            .straight(2.6, wide, teethLeft),
            .right(1.2, 40, wide, bermLeft),
            .flex(wide, teethRight),
            .left(1.35, 120, wide, bermRight),
            .straight(5.6, wide, teethLeft),
            .left(1.3, 100, wide, bermRight),
        ]
    )

    private static let wetzel = TrackBlueprint(
        id: "wetzel",
        name: "Wetzel",
        blurb: "Banked gravity berms and glowing racing lines on every bend.",
        pieces: [
            .straight(8.6, wide, kickers),
            .left(1.5, 70, wide, bermRight),
            .flex(wide, teethLeft),
            .left(1.55, 110, wide, bermRight),
            .straight(2.8, wide, rollers),
            .right(1.25, 35, wide, bermLeft),
            .flex(wide),
            .left(1.4, 125, wide, bermRight),
            .straight(6.0, wide, teethRight),
            .left(1.45, 90, wide, bermRight),
        ]
    )

    private static let itzakadoozie = TrackBlueprint(
        id: "itzakadoozie",
        name: "Itzakadoozie",
        blurb: "Banked gravity berms and glowing racing lines on every bend.",
        pieces: [
            .straight(8.8, wide, kickers),
            .left(1.5, 70, wide, bermRight),
            .flex(wide),
            .left(1.55, 110, wide, bermRight),
            .straight(2.8, wide, teethRight),
            .right(1.25, 40, wide, bermLeft),
            .flex(wide, teethLeft),
            .left(1.4, 130, wide, bermRight),
            .straight(5.8, wide, rollers),
            .left(1.35, 90, wide, bermRight),
        ]
    )

    private static let command = TrackBlueprint(
        id: "command",
        name: "Command",
        blurb: "Two long straights and two big bends. Flat out, all lines.",
        pieces: [
            .straight(9.5, wide, kickers),
            .left(1.5, 70, wide, bermRight),
            .flex(wide, teethRight),
            .left(1.6, 110, wide, bermRight),
            .straight(3.0, wide, rollers),
            .right(1.25, 40, wide, bermLeft),
            .flex(wide),
            .left(1.45, 130, wide, bermRight),
            .straight(6.5, wide, teethLeft),
            .left(1.4, 90, wide, bermRight),
        ]
    )

    private static let kraken = TrackBlueprint(
        id: "kraken",
        name: "Kraken",
        blurb: "Two long straights and two big bends. Flat out, all lines.",
        pieces: [
            .straight(8.4, wide, kickers),
            .left(1.6, 85, wide, bermRight),
            .flex(wide, teethLeft),
            .left(1.5, 95, wide, bermRight),
            .straight(2.6, wide, rollers),
            .right(1.25, 40, wide, bermLeft),
            .flex(wide),
            .left(1.55, 130, wide, bermRight),
            .straight(5.8, wide, teethRight),
            .left(1.45, 90, wide, bermRight),
        ]
    )

    // MARK: - Jump-free redesigned courses

    private static let outerbowl = TrackBlueprint(
        id: "outerbowl",
        name: "Outer Bowl",
        blurb: "Two giant bowl sweepers that lean you outward, split by a sudden right-left flick.",
        pieces: [
            .straight(7.0, wide, kickers),
            .left(1.7, 105, wide, bermRight),
            .right(1.2, 35, wide, bermLeft),
            .left(1.2, 35, wide, bermRight),
            .flex(wide, teethRight),
            .left(1.7, 105, wide, bermRight),
            .flex(wide),
            .left(1.5, 150, wide, bermRight),
        ],
        pads: [
            TrackBlueprint.SlopePad(at: TrackBlueprint.Spot(piece: 0, along: 0.45), angle: 0, depth: 1.2),
        ]
    )

    private static let pinwheel = TrackBlueprint(
        id: "pinwheel",
        name: "Pinwheel",
        blurb: "Every corner kicks the wrong way first. Flick right, sweep left, all the way round.",
        pieces: [
            .straight(8.6, wide, kickers),
            .right(1.1, 30, wide, bermLeft),
            .left(1.5, 100, wide, bermRight),
            .flex(wide, teethRight),
            .left(1.55, 110, wide, bermRight),
            .straight(2.8, wide, rollers),
            .right(1.2, 40, wide, bermLeft),
            .flex(wide),
            .right(1.1, 30, wide, bermLeft),
            .left(1.45, 160, wide, bermRight),
            .straight(5.8, wide, teethLeft),
            .left(1.35, 90, wide, bermRight),
        ],
        pads: [
            TrackBlueprint.SlopePad(at: TrackBlueprint.Spot(piece: 0, along: 0.55), angle: 0, depth: 1.2),
        ]
    )

    private static let ribbon = TrackBlueprint(
        id: "ribbon",
        name: "Ribbon",
        blurb: "A four-flick ribbon of S-bends into big sweepers, with a rock to split the back straight.",
        pieces: [
            .straight(8.8, wide, kickers),
            .left(1.15, 35, wide, bermRight),
            .right(1.15, 35, wide, bermLeft),
            .left(1.5, 70, wide, bermRight),
            .flex(wide, teethLeft),
            .left(1.55, 110, wide, bermRight),
            .straight(2.8, wide, rollers),
            .right(1.25, 40, wide, bermLeft),
            .flex(wide),
            .left(1.4, 130, wide, bermRight),
            .straight(6.2, wide, teethRight),
            .left(1.35, 90, wide, bermRight),
        ],
        islands: [
            TrackBlueprint.Island(at: TrackBlueprint.Spot(piece: 10, along: 0.5), across: 0.0, length: 0.6, width: 0.13),
        ]
    )

    private static let snapback = TrackBlueprint(
        id: "snapback",
        name: "Snapback",
        blurb: "A flat-out drag that ends in a full 180 snap, a blind kink past a rock, then a long carousel home.",
        pieces: [
            .straight(12.5, wide, kickers),
            .left(1.25, 90, wide, bermRight),
            .flex(wide, teethLeft),
            .left(1.45, 90, wide, bermRight),
            .straight(3.2, wide, rollers),
            .flex(wide),
            .left(1.7, 180, wide, bermRight),
        ],
        islands: [
            TrackBlueprint.Island(at: TrackBlueprint.Spot(piece: 4, along: 0.5), across: 0.0, length: 0.55, width: 0.13),
        ]
    )

    private static let whoopyard = TrackBlueprint(
        id: "whoopyard",
        name: "Whoop Yard",
        blurb: "Slingshot pad into a blind triple chicane, then pick a side of the rock before the hairpin drop.",
        pieces: [
            .straight(7.4, wide, kickers),
            .left(1.1, 25, wide, bermRight),
            .right(1.1, 50, wide, bermLeft),
            .left(1.1, 50, wide, bermRight),
            .right(1.1, 25, wide, bermLeft),
            .left(1.5, 70, wide, bermRight),
            .flex(wide, teethRight),
            .left(1.55, 110, wide, bermRight),
            .straight(2.8, wide, rollers),
            .right(1.25, 40, wide, bermLeft),
            .flex(wide),
            .left(1.4, 130, wide, bermRight),
            .straight(6.2, wide, teethLeft),
            .left(1.35, 90, wide, bermRight),
        ],
        islands: [
            TrackBlueprint.Island(at: TrackBlueprint.Spot(piece: 12, along: 0.5), across: 0.0, length: 0.6, width: 0.13),
        ],
        pads: [
            TrackBlueprint.SlopePad(at: TrackBlueprint.Spot(piece: 0, along: 0.4), angle: 0, depth: 1.6),
        ]
    )

    private static let gatepick = TrackBlueprint(
        id: "gatepick",
        name: "Gate Pick",
        blurb: "Thread three staggered gates, ride the long carousel, then snap back the other way.",
        pieces: [
            .straight(8.6, wide, kickers),
            .left(1.4, 70, wide, bermRight),
            .flex(wide, teethLeft),
            .left(1.9, 140, wide, bermRight),
            .flex(wide),
            .right(1.15, 50, wide, bermLeft),
            .left(1.3, 80, wide, bermRight),
            .straight(5.5, wide, rollers),
            .left(1.35, 120, wide, bermRight),
        ],
        islands: [
            TrackBlueprint.Island(at: TrackBlueprint.Spot(piece: 0, along: 0.28), across: -0.32, length: 0.45, width: 0.12),
            TrackBlueprint.Island(at: TrackBlueprint.Spot(piece: 0, along: 0.52), across: 0.32, length: 0.45, width: 0.12),
            TrackBlueprint.Island(at: TrackBlueprint.Spot(piece: 0, along: 0.76), across: -0.32, length: 0.45, width: 0.12),
        ]
    )
}
