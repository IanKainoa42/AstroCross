import Foundation
import simd

/// Which rail. Left is the side the centreline's normal points to.
public enum RailSide: Int, CaseIterable, Codable, Sendable {
    case left = 0
    case right = 1

    public var sign: Double { self == .left ? 1 : -1 }
}

/// A track as it is authored: a turtle walk of straights and arcs, each with
/// its own width. Two of the straights are left open and solved for, so a
/// blueprint closes exactly however its corners add up.
public struct TrackBlueprint: Codable, Equatable, Sendable {
    public enum Shape: Codable, Equatable, Sendable {
        case straight(Double)
        /// A straight whose length is solved so the loop closes. Every
        /// blueprint has exactly two, pointing different ways.
        case flex
        /// Positive degrees turn left.
        case arc(radius: Double, degrees: Double)
        /// A U-turn: the way in and the way out run side by side,
        /// split by one thin wall (`TrackGeometry.hairpinGap` either side of
        /// it), and the far end is a round bowl whose outside wall is one wide berm. The
        /// centreline turns 180° round the tip of that wall at
        /// `halfWidth + hairpinGap`, so the lane stays as wide as it came in.
        case hairpin(left: Bool)
        /// A hairpin whose outside is a bank instead of a hill: over the way
        /// in, up to just past the tip, the bank swings the nose out up the
        /// slope while it shoves the hull down toward the exit (Ian,
        /// 2026-10-29: "spins you right, but pushes you left toward the exit").
        case bankTurn(left: Bool)
        /// A fork's Y, where one road becomes two, and where the two become
        /// one again (`TrackBlueprint+Y.swift`). `left` is the side road 2 is
        /// on. Each road bends aside and straightens, so a Y turns the lap by
        /// nothing and lets its roads out side by side, clear of each other.
        case split(left: Bool)
        case merge(left: Bool)

        public var isY: Bool { ySide != nil }

        /// Whether road 2 is on the left at a Y, or nil for any other shape.
        public var ySide: Bool? {
            switch self {
            case let .split(left), let .merge(left): left
            default: nil
            }
        }

        /// Which way a U-turn turns, or nil for any other shape.
        public var uTurnLeft: Bool? {
            switch self {
            case let .hairpin(left), let .bankTurn(left): left
            default: nil
            }
        }
    }

    /// Kickers pressed into the rails. Depth is how far the rail comes in.
    public enum Warble: Codable, Equatable, Sendable {
        /// Left, then right, then left: the rhythm section. Riding one rail
        /// into a kicker throws the ship across to the next.
        case alternating(wavelength: Double, depth: Double)
        /// Both rails pinch in together.
        case whoops(wavelength: Double, depth: Double)
        /// Right triangles on one rail: a square face towards oncoming ships,
        /// then a ramp back out. Cut the corner onto them and the face is a
        /// nose-first hit that throws the ship back off that wall.
        case teeth(side: RailSide, spacing: Double, depth: Double)
        /// A Gravity Berm carries a ship along one continuous inside bank.
        case berm(side: RailSide, depth: Double)
    }

    /// The shape of a bunker's teeth (a `.teeth` warble). Nil on a piece is
    /// the classic zigzag, so every track saved before styles reads the same.
    public enum ToothStyle: String, Codable, CaseIterable, Sendable, Identifiable {
        /// Right triangles: a square face toward oncoming ships, a ramp out.
        case zigzag
        /// Tall, thin, even spikes with flat road between them.
        case spikes
        /// Hooked claws: a sharp face that curls back into a long, curved tail.
        case claws
        /// A saw blade: twice as many teeth, shallower and quicker.
        case saw
        /// Faceted crystals, big and small in turn.
        case crystals

        public var id: String { rawValue }

        public var title: String {
            switch self {
            case .zigzag: "Zigzag"
            case .spikes: "Spikes"
            case .claws: "Claws"
            case .saw: "Saw"
            case .crystals: "Crystals"
            }
        }
    }

    public struct Piece: Codable, Equatable, Sendable, Identifiable {
        public var id: UUID = UUID()
        public var shape: Shape
        /// Width where the piece starts.
        public var halfWidth: Double
        /// Width where the piece ends; the lane tapers smoothly between. Nil keeps it even.
        public var endHalfWidth: Double?
        public var warble: Warble?
        /// The shape of this piece's bunker teeth when `warble` is `.teeth`.
        /// Nil: the classic zigzag.
        public var toothStyle: ToothStyle?
        /// Up on a bridge. A run of raised pieces ramps up at its start and
        /// down at its end, and may cross over road on the ground.
        public var raised: Bool

        private enum CodingKeys: String, CodingKey {
            case shape, halfWidth, endHalfWidth, warble, raised
            case toothStyle = "tooth"
        }

        public init(shape: Shape, halfWidth: Double, endHalfWidth: Double? = nil, warble: Warble? = nil, raised: Bool = false, toothStyle: ToothStyle? = nil) {
            self.id = UUID()
            self.toothStyle = toothStyle
            self.shape = shape
            self.halfWidth = halfWidth
            self.endHalfWidth = endHalfWidth
            self.warble = warble
            self.raised = raised
        }

        public static func == (lhs: Piece, rhs: Piece) -> Bool {
            lhs.shape == rhs.shape &&
            lhs.halfWidth == rhs.halfWidth &&
            lhs.endHalfWidth == rhs.endHalfWidth &&
            lhs.warble == rhs.warble &&
            lhs.toothStyle == rhs.toothStyle &&
            lhs.raised == rhs.raised
        }

        /// The same piece, up on a bridge.
        public var bridge: Piece {
            var piece = self
            piece.raised = true
            return piece
        }

        public static func straight(_ length: Double, _ halfWidth: Double, to endHalfWidth: Double? = nil, _ warble: Warble? = nil) -> Piece {
            Piece(shape: .straight(length), halfWidth: halfWidth, endHalfWidth: endHalfWidth, warble: warble)
        }

        public static func flex(_ halfWidth: Double, to endHalfWidth: Double? = nil, _ warble: Warble? = nil) -> Piece {
            Piece(shape: .flex, halfWidth: halfWidth, endHalfWidth: endHalfWidth, warble: warble)
        }

        public static func left(_ radius: Double, _ degrees: Double, _ halfWidth: Double, to endHalfWidth: Double? = nil, _ warble: Warble? = nil) -> Piece {
            Piece(shape: .arc(radius: radius, degrees: degrees), halfWidth: halfWidth, endHalfWidth: endHalfWidth, warble: warble)
        }

        public static func right(_ radius: Double, _ degrees: Double, _ halfWidth: Double, to endHalfWidth: Double? = nil, _ warble: Warble? = nil) -> Piece {
            Piece(shape: .arc(radius: radius, degrees: -degrees), halfWidth: halfWidth, endHalfWidth: endHalfWidth, warble: warble)
        }

        /// A U-turn round one thin wall. A hairpin never tapers.
        public static func hairpin(left: Bool, _ halfWidth: Double) -> Piece {
            Piece(shape: .hairpin(left: left), halfWidth: halfWidth)
        }

        /// A U-turn whose outside is a bank turn. Never tapers.
        public static func bankTurn(left: Bool, _ halfWidth: Double) -> Piece {
            Piece(shape: .bankTurn(left: left), halfWidth: halfWidth)
        }
    }

    /// A place on the lap, pinned to a piece rather than to a distance, so
    /// reshaping one piece never slides the marks on another.
    public struct Spot: Codable, Equatable, Sendable {
        public var piece: Int
        /// 0 where the piece starts, 1 where it ends.
        public var along: Double

        public init(piece: Int, along: Double) {
            self.piece = piece
            self.along = along
        }
    }

    /// One rail pushed out (positive) or pulled in (negative), square to the
    /// centreline. It never moves the centreline, so a shaped track closes
    /// exactly as its pieces do. Handles on the same rail within
    /// `TrackGeometry.handleReach` of each other blend into one shape;
    /// further apart, each eases back to the piece's own width. Any offset
    /// is taken: what the rail can't carry -- a lean past
    /// `TrackGeometry.handleLean`, a push into another stretch, a pull past
    /// the floor -- the geometry eases back, and says so in `heldLeft`/`heldRight`.
    public struct RailHandle: Codable, Equatable, Sendable {
        public var side: RailSide
        public var at: Spot
        public var offset: Double
        /// How far along the rail, each way, the handle's shape eases back
        /// to the piece's own width. Nil is `TrackGeometry.handleReach`; a
        /// big push always reaches at least far enough not to lean past
        /// `TrackGeometry.handleLean`. Longer reads as a long, smooth
        /// bulge; shorter as a tight pocket.
        public var reach: Double?

        public init(side: RailSide, at: Spot, offset: Double, reach: Double? = nil) {
            self.side = side
            self.at = at
            self.offset = offset
            self.reach = reach
        }

        /// The same handle pinned to another spot.
        public func moved(to spot: Spot) -> RailHandle {
            RailHandle(side: side, at: spot, offset: offset, reach: reach)
        }
    }

    /// How hard one pocket throws toward the next, in the builder's dial:
    /// degrees from down-road (positive toward the left rail), and strength
    /// 0...1. When set on a rhythm, pocket depth/width are derived from
    /// these instead of being the primary controls.
    public struct ThrowAim: Codable, Equatable, Sendable {
        /// Degrees from straight down the road: 90 toward the left rail, -90
        /// the right, same frame as slope pads.
        public var heading: Double
        /// How much of the throw the lip pays: 0 is manual, 1 is full auto-toss.
        public var strength: Double

        public init(heading: Double = 25, strength: Double = 0) {
            self.heading = heading
            self.strength = strength
        }
    }

    /// A rhythm section: pockets bulged out of alternating rails, each a
    /// berm, so a pilot carries one pocket's berm and hops across to the
    /// next. Two is a double, three a triple, four a quad. Each pocket is a
    /// pin on the lap, slid wherever the pilot wants it and free to cross
    /// pieces; the sides alternate in lap order, whichever pin was dragged
    /// past which. Laid as handles and painted berms when the track is
    /// solved, so the pockets stay live to their sliders.
    public struct Rhythm: Codable, Equatable, Sendable {
        /// Where each pocket sits. At least two.
        public var pockets: [Spot]
        /// The rail the first pocket in lap order bulges out of.
        public var startSide: RailSide
        /// Every pocket on `startSide`'s wall (a triple or double down one
        /// wall), instead of each pocket swapping walls.
        public var oneWall: Bool
        /// How far each pocket pushes its rail out.
        public var depth: Double
        /// Arc length each pocket runs, centre eased to centre eased.
        public var width: Double
        /// Legacy saved field. Jump approaches always override berm paint.
        public var bermed: Bool
        /// How much of the way the other rail pulls in opposite each pocket,
        /// so the lane zig-zags: 0 is none, 1 leaves only a slot
        /// (`TrackGeometry.chicaneFloor`) and no straight line runs through.
        public var chicane: Double
        /// How hard leaving a pocket's berm throws the ship at the next
        /// pocket: 0 leaves it all to the pilot, 1 aims it square at the landing.
        public var toss: Double
        /// One aim per consecutive pair in lap order. Nil: legacy depth/width/toss.
        public var throwAims: [ThrowAim]?
        /// How steep each pocket's takeoff wall is -- the side a ship leaves
        /// it by, down the lap -- as a share of the stock wall: above 1 is
        /// steeper and shorter, below 1 a long, gentle ramp. Nil: stock.
        public var takeoff: Double?
        /// How steep each pocket's landing wall is -- the side a ship comes
        /// in over -- the same way. Nil: stock.
        public var landing: Double?
        /// Takeoff and landing steepness with stock defaults, kept sane.
        public var takeoffSteepness: Double { min(Self.steepnessRange.upperBound, max(Self.steepnessRange.lowerBound, takeoff ?? 1)) }
        public var landingSteepness: Double { min(Self.steepnessRange.upperBound, max(Self.steepnessRange.lowerBound, landing ?? 1)) }
        public static let steepnessRange: ClosedRange<Double> = 0.4 ... 2.5

        /// Forward lean on the incoming half of each divot, indexed by pin.
        private var landingBlends: [Double]?

        public func landingBlend(for pin: Int) -> Double {
            guard let landingBlends, landingBlends.indices.contains(pin) else { return 0 }
            return min(1, max(0, landingBlends[pin]))
        }

        public mutating func setLandingBlend(_ value: Double, for pin: Int) {
            guard pockets.indices.contains(pin), value.isFinite else { return }
            var blends = pockets.indices.map { landingBlend(for: $0) }
            blends[pin] = min(1, max(0, value))
            landingBlends = blends.contains(where: { $0 > 0 }) ? blends : nil
        }

        public mutating func removePocket(at pin: Int) {
            pockets.remove(at: pin)
            if landingBlends?.indices.contains(pin) == true { landingBlends?.remove(at: pin) }
            if landingBlends?.contains(where: { $0 > 0 }) == false { landingBlends = nil }
        }

        public var count: Int { pockets.count }

        /// Whether the builder edits throw direction directly.
        public var aimsThrows: Bool { throwAims != nil }

        public init(
            pockets: [Spot],
            startSide: RailSide = .left,
            oneWall: Bool = false,
            depth: Double = 0.2,
            width: Double = 1.2,
            bermed: Bool = true,
            chicane: Double = 0,
            toss: Double = 0,
            throwAims: [ThrowAim]? = nil
        ) {
            self.pockets = pockets
            self.startSide = startSide
            self.oneWall = oneWall
            self.depth = depth
            self.width = width
            self.bermed = bermed
            self.chicane = chicane
            self.toss = toss
            self.throwAims = throwAims
        }

        /// `count` pockets spread evenly along one piece.
        public init(piece: Int, count: Int = 2, startSide: RailSide = .left, oneWall: Bool = false, depth: Double = 0.2, width: Double = 1.2, bermed: Bool = true, chicane: Double = 0, toss: Double = 0, throwAims: [ThrowAim]? = nil) {
            self.init(
                pockets: Self.centres(count: count).map { Spot(piece: piece, along: $0) },
                startSide: startSide, oneWall: oneWall, depth: depth, width: width, bermed: bermed, chicane: chicane, toss: toss, throwAims: throwAims
            )
        }

        /// One aim per consecutive pair in lap order, creating defaults from
        /// the legacy toss slider when the pilot switches to aiming.
        public mutating func ensureThrowAims(defaultHeading: Double = 28) {
            let links = max(0, count - 1)
            guard links > 0 else {
                throwAims = nil
                return
            }
            if throwAims == nil {
                throwAims = (0 ..< links).map { _ in .init(heading: defaultHeading, strength: toss > 0 ? toss : 0.35) }
            } else {
                while throwAims!.count < links {
                    throwAims!.append(.init(heading: throwAims!.last?.heading ?? defaultHeading, strength: throwAims!.last?.strength ?? toss))
                }
                if throwAims!.count > links {
                    throwAims!.removeLast(throwAims!.count - links)
                }
            }
            syncPocketGeometryFromAims()
        }

        /// Per-link pocket depth and width from one throw aim.
        public static func metrics(for aim: ThrowAim) -> (depth: Double, width: Double) {
            let pitch = min(maxThrowHeading, abs(aim.heading)) * .pi / 180
            let depth = ((0.08 + 0.45 * aim.strength * sin(pitch)) * 100).rounded() / 100
            let width = ((0.6 + 2.0 * aim.strength * (1 - 0.25 * sin(pitch))) * 20).rounded() / 20
            return (depth, width)
        }

        /// Legacy `depth`/`width` stay for tracks without `throws`; with aims,
        /// each pocket takes size from the throw that leaves it or enters it.
        public func pocketShape(atLapOrder order: Int) -> (depth: Double, width: Double) {
            let links = max(0, count - 1)
            guard let throwAims, !throwAims.isEmpty else { return (depth, width) }
            if order < links, throwAims.indices.contains(order) {
                return Self.metrics(for: throwAims[order])
            }
            if order > 0, throwAims.indices.contains(order - 1) {
                return Self.metrics(for: throwAims[order - 1])
            }
            return (depth, width)
        }

        public static let maxThrowHeading = 60.0

        public static func quantized(_ aim: ThrowAim) -> ThrowAim {
            ThrowAim(
                heading: (min(maxThrowHeading, max(-maxThrowHeading, aim.heading)) / 5).rounded() * 5,
                strength: (min(1, max(0.12, aim.strength)) * 20).rounded() / 20
            )
        }

        /// Keeps legacy `toss` in sync; per-pocket depth/width are laid at solve time.
        public mutating func syncPocketGeometryFromAims() {
            guard let throwAims, !throwAims.isEmpty else { return }
            toss = throwAims.map(\.strength).max() ?? toss
        }

        /// Where along one piece `count` evenly spread pockets sit, 0...1.
        public static func centres(count: Int) -> [Double] {
            let count = max(2, count)
            return (0 ..< count).map { (Double($0) + 0.5) / Double(count) }
        }

        public func side(ofPocket index: Int) -> RailSide {
            oneWall || index.isMultiple(of: 2) ? startSide : (startSide == .left ? .right : .left)
        }

        /// Whether any pocket sits on this piece.
        public func touches(piece: Int) -> Bool {
            pockets.contains { $0.piece == piece }
        }

        private enum CodingKeys: String, CodingKey {
            case pockets, piece, count, startSide, oneWall, depth, width, bermed, chicane, toss
            case landingBlends
            case throwAims = "throws"
            case takeoff, landing
        }

        /// A rhythm saved before pockets were pins carries its piece and
        /// count, and reads back spread evenly along that piece.
        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            if let pockets = try container.decodeIfPresent([Spot].self, forKey: .pockets) {
                self.pockets = pockets
            } else {
                let piece = try container.decode(Int.self, forKey: .piece)
                let count = try container.decodeIfPresent(Int.self, forKey: .count) ?? 2
                pockets = Self.centres(count: count).map { Spot(piece: piece, along: $0) }
            }
            startSide = try container.decodeIfPresent(RailSide.self, forKey: .startSide) ?? .left
            oneWall = try container.decodeIfPresent(Bool.self, forKey: .oneWall) ?? false
            depth = try container.decodeIfPresent(Double.self, forKey: .depth) ?? 0.2
            width = try container.decodeIfPresent(Double.self, forKey: .width) ?? 1.2
            bermed = try container.decodeIfPresent(Bool.self, forKey: .bermed) ?? true
            chicane = try container.decodeIfPresent(Double.self, forKey: .chicane) ?? 0
            toss = try container.decodeIfPresent(Double.self, forKey: .toss) ?? 0
            landingBlends = try container.decodeIfPresent([Double].self, forKey: .landingBlends)
            throwAims = try container.decodeIfPresent([ThrowAim].self, forKey: .throwAims)
            takeoff = try container.decodeIfPresent(Double.self, forKey: .takeoff)
            landing = try container.decodeIfPresent(Double.self, forKey: .landing)
        }

        public func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(pockets, forKey: .pockets)
            try container.encode(startSide, forKey: .startSide)
            if oneWall { try container.encode(true, forKey: .oneWall) }
            if throwAims == nil {
                try container.encode(depth, forKey: .depth)
                try container.encode(width, forKey: .width)
            }
            try container.encode(bermed, forKey: .bermed)
            if chicane > 0 { try container.encode(chicane, forKey: .chicane) }
            if throwAims == nil, toss > 0 { try container.encode(toss, forKey: .toss) }
            try container.encodeIfPresent(landingBlends, forKey: .landingBlends)
            if let throwAims, !throwAims.isEmpty { try container.encode(throwAims, forKey: .throwAims) }
            try container.encodeIfPresent(takeoff, forKey: .takeoff)
            try container.encodeIfPresent(landing, forKey: .landing)
        }
    }

    /// A cyan inside berm drawn freehand: a line of points, each pinned to
    /// the lap and set across the road, -1 on the right rail, 0 down the
    /// middle, 1 on the left rail. Holds a ship along the line it draws.
    public struct InsideLine: Codable, Equatable, Sendable {
        public struct Point: Codable, Equatable, Sendable {
            public var at: Spot
            public var across: Double

            public init(at: Spot, across: Double) {
                self.at = at
                self.across = across
            }
        }

        public var points: [Point]
        /// The points are anchors dragged in the builder and the line runs
        /// a smooth curve through them, as a ride line does (Ian,
        /// 2026-12-15: "as smooth as if i tapped it and editable like jump
        /// line drawing"). Nil: an old freehand stroke, resampled and
        /// smoothed; the builder turns it into anchors when it is opened.
        public var curve: Bool?
        /// One Bezier handle per anchor, as a ride line's. Nil (or out of
        /// step): the automatic Catmull-Rom handles.
        public var handles: [RideLine.Handle]?
        /// How wide its rut grabs, a share of the stock width (1). Nil is
        /// stock. Set with the Width slider in the builder (Ian,
        /// 2026-12-20: "I would like to be able to control how wide").
        public var width: Double?

        /// The range the builder's Width slider covers.
        public static let widthRange = 0.3 ... 2.5

        public init(points: [Point], curve: Bool? = nil, handles: [RideLine.Handle]? = nil, width: Double? = nil) {
            self.points = points
            self.curve = curve
            self.handles = handles
            self.width = width
        }
    }

    /// The line a pilot means to ride through a run of jumps, drawn as one
    /// stroke (Ian, 2026-12-05). The road outside a corridor round it is cut
    /// away (`cut`, kept on the blueprint so it comes back when switched
    /// off or the line is cleared), and ships on it are steered gently
    /// along it, never sped up or slowed (`TrackEngine.rideAlong`). Drawn
    /// over a rhythm, its pins are seated where the line bottoms out in each
    /// pocket, so a ship lands on the first half of a pocket and leaves off
    /// the second instead of sailing to the far end (`seatingRhythms`).
    public struct RideLine: Codable, Equatable, Sendable {
        public var points: [InsideLine.Point]
        /// How hard it steers, 0...1. Soft: a pilot can steer off it.
        public var pull: Double
        /// Whether the road outside the line's corridor is cut away.
        public var cut: Bool
        /// The points are anchors a pilot drags in the builder, and the line
        /// runs a smooth curve through them (cubic Hermite, Catmull-Rom
        /// tangents). Nil: an old freehand stroke, resampled and smoothed.
        public var curve: Bool?
        /// One Bezier handle per anchor, in step with `points`, dragged in
        /// the builder to shape the curve. Nil (or out of step): every
        /// anchor takes the automatic Catmull-Rom handle.
        public var handles: [Handle]?

        /// An anchor's two control arms, along the lap (arc length) and across
        /// the road (half widths). Linked (`backAcross` nil) the arms point
        /// opposite ways, so the curve stays smooth through the anchor; broken,
        /// each side moves on its own and the anchor can be a corner.
        public struct Handle: Codable, Equatable, Sendable {
            /// The arm toward the next anchor: forward along the lap, ≥ 0.
            public var along: Double
            public var across: Double
            /// Length of the arm back toward the previous anchor, along the lap.
            public var back: Double
            /// Where the back arm ends across the road, from the anchor. Nil:
            /// linked, straight opposite the forward arm.
            public var backAcross: Double?

            public init(along: Double, across: Double, back: Double, backAcross: Double? = nil) {
                self.along = along
                self.across = across
                self.back = back
                self.backAcross = backAcross
            }

            /// The back arm's end across the road, from the anchor.
            public var backRise: Double {
                backAcross ?? -across / max(along, 1e-9) * back
            }
        }

        /// Off: the line leaves the road alone and only builds jumps where it
        /// is drawn past a rail (Ian, 2026-12-05: "It shouldn't affect the
        /// regular track. The only time it should affect anything is when I go
        /// outside of the track"). Pull and the corridor cut are opt-in.
        public static let defaultPull = 0.0

        public init(points: [InsideLine.Point], pull: Double = RideLine.defaultPull, cut: Bool = false, curve: Bool? = nil, handles: [Handle]? = nil) {
            self.points = points
            self.pull = pull
            self.cut = cut
            self.curve = curve
            self.handles = handles
        }
    }

    /// A solid block on the road, set anywhere on it: ships go round it or
    /// bounce off it. Rounded at both ends, it runs along the road. A spine
    /// is the same placement, with sloped sides and a rounded grind rail along
    /// the dead-centre top (no Hold deck).
    public struct Island: Codable, Equatable, Sendable {
        public var at: Spot
        /// Across the road: -1 on the right rail, 0 the middle, 1 the left rail.
        public var across: Double
        /// Arc length it runs along the road, end to end.
        public var length: Double
        /// How wide it stands, side to side.
        public var width: Double
        /// Centre spine instead of a solid block: sloped faces and a grind rail.
        public var spine: Bool?
        /// Spine face slope, a share of the race tuning's berm slope (1 = stock).
        public var faceSlope: Double?
        /// The spine's flat top, the part a ship grinds, as a share of its width.
        public var grindZone: Double?

        public var isSpine: Bool { spine == true }

        public init(
            at: Spot,
            across: Double = 0,
            length: Double = 0.6,
            width: Double = 0.14,
            spine: Bool? = nil,
            faceSlope: Double? = nil,
            grindZone: Double? = nil
        ) {
            self.at = at
            self.across = across
            self.length = length
            self.width = width
            self.spine = spine
            self.faceSlope = faceSlope
            self.grindZone = grindZone
        }
    }

    /// Two paths between one split and one join. The main `pieces` loop keeps
    /// one route; `alternate` is the other.
    public struct TrackFork: Codable, Equatable, Sendable {
        public var split: Spot
        public var join: Spot
        public var alternate: [Piece]
        /// Lateral offset of the bypass beside the main road at the split.
        public var separation: Double
        /// The side road as it was drawn: points in track space between the
        /// split and the join. Set, it is the whole shape and `alternate` and
        /// `separation` are not read (Ian 2026-12-30: draw it like a ride line).
        public var path: [SIMD2<Double>]?
        /// Built from pieces like the main track (Ian 2026-12-31: "I want to
        /// build it like I've been building the other pieces of track"):
        /// `alternate` is laid exactly as built from the split, and a closing
        /// curve carries its end onto the join. `separation` is not read.
        public var laid: Bool?

        public init(split: Spot, join: Spot, alternate: [Piece], separation: Double = 0.32, path: [SIMD2<Double>]? = nil, laid: Bool? = nil) {
            self.split = split
            self.join = join
            self.alternate = alternate
            self.separation = separation
            self.path = path
            self.laid = laid
        }

        enum CodingKeys: String, CodingKey { case split, join, alternate, separation, path, laid }

        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            split = try container.decode(Spot.self, forKey: .split)
            join = try container.decode(Spot.self, forKey: .join)
            alternate = try container.decodeIfPresent([Piece].self, forKey: .alternate) ?? []
            separation = try container.decodeIfPresent(Double.self, forKey: .separation) ?? 0.32
            path = try container.decodeIfPresent([SIMD2<Double>].self, forKey: .path)
            laid = try container.decodeIfPresent(Bool.self, forKey: .laid)
        }

        /// The most points a drawn side road keeps.
        public static let pathLimit = 24
    }

    /// A patch of gravity: a rounded pad set on the road that pulls a ship
    /// one way while it crosses it, like a boost or a quarter pipe.
    public struct SlopePad: Codable, Equatable, Sendable {
        public var at: Spot
        /// Across the road: -1 on the right rail, 0 the middle, 1 the left rail.
        public var across: Double
        /// Arc length it runs along the road, end to end.
        public var length: Double
        /// How much of the road it covers side to side, as a share of the
        /// full width (2 is rail to rail).
        public var width: Double
        /// The way it pulls, in degrees from straight down the road: 90
        /// toward the left rail, -90 the right, 0 onward, 180 back.
        public var angle: Double
        /// How hard, a share of `slopePull` up to `slopeMaxDepth`.
        public var depth: Double
        /// Pull one fixed way over the whole pad, the way `angle` points at
        /// its middle, instead of turning with the road.
        public var fixed: Bool?
        /// Set, the pad is a time warp bunker instead of a slope: a sticky
        /// pocket that drags every ship inside it down toward a crawl, this
        /// hard (0...1). It pulls no way at all. Nil: a slope pad.
        public var warp: Double?

        /// A time warp bunker's stock strength.
        public static let warpDefault = 0.6

        public var isWarp: Bool { warp != nil }

        public init(at: Spot, across: Double = 0, length: Double = 0.6, width: Double = 0.8, angle: Double = 0, depth: Double = 2.0, fixed: Bool? = nil, warp: Double? = nil) {
            self.fixed = fixed
            self.warp = warp
            self.at = at
            self.across = across
            self.length = length
            self.width = width
            self.angle = angle
            self.depth = depth
        }
    }

    /// A Gravity Berm painted along one rail, from one spot to another in
    /// the direction of travel, wrapping past the line if `to` comes first.
    public struct BermStretch: Codable, Equatable, Sendable {
        public var side: RailSide
        public var from: Spot
        public var to: Spot
        /// Only whether it is above zero matters now: a berm used to press
        /// its rail in by this much, and no longer moves the rail at all.
        /// Kept so saved tracks still read.
        public var depth: Double
        /// A slope's pull, in degrees from straight down the road: 90 toward
        /// the left rail, -90 the right, 0 onward, 180 back. Nil on a slope
        /// saved before it could be turned: it pulls square toward `side`.
        public var angle: Double?
        /// A slope only: pull one fixed way across the whole stretch, the
        /// way `angle` points at its middle, instead of turning with the road.
        public var fixed: Bool?
        /// How hard the berm grabs, holds, and drives (1 = stock feel).
        public var hold: Double?
        /// How springy the berm is when you stuff into it (0 = rigid rail).
        public var squish: Double?
        /// How steep the berm's bowl is, as a share of the race tuning's
        /// `bermBowlSlope` (1 = stock, 0 = flat, no climb). Nil on a berm
        /// saved before bowls: stock.
        public var slope: Double?
        /// How far the bowl's face reaches in from the rail, as a share of
        /// the road's half width. Nil: the race tuning's `bermBowlWidth`.
        public var bowl: Double?
        /// How gradually the berm forms at each end: the share of its length
        /// (each end) over which an outside berm's face grows from a sliver
        /// at the rail to full thickness, on a smootherstep; on an inside
        /// berm, the share its swell takes to rise and to settle. Nil:
        /// stock -- an outside berm's face runs full thickness to its ends,
        /// an inside berm swells over 47% each way.
        public var flare: Double?
        /// The flat top deck's width, as the Hold slider's share (0...1.5;
        /// Up to `TrackEngine.bermDeckMaxHold` (150% = the old widest half-ship
        /// deck, `TrackEngine.bermDeckMaxRadii` in from the rail's limit).
        /// Nil on a berm saved before decks: no deck, the curved ramp runs to the lip.
        public var deck: Double?
        /// Whether this berm's rail pulls a ship riding it in (binary).
        /// Nil on a berm saved before the toggle: its old Hold still scales
        /// the pull, as it always did.
        public var pull: Bool?

        public init(
            side: RailSide,
            from: Spot,
            to: Spot,
            depth: Double = TrackBlueprint.bermDepth,
            angle: Double? = nil,
            fixed: Bool? = nil,
            hold: Double? = nil,
            squish: Double? = nil,
            slope: Double? = nil,
            bowl: Double? = nil,
            flare: Double? = nil,
            deck: Double? = nil,
            pull: Bool? = nil
        ) {
            self.deck = deck
            self.pull = pull
            self.flare = flare
            self.side = side
            self.from = from
            self.to = to
            self.depth = depth
            self.angle = angle
            self.fixed = fixed
            self.hold = hold
            self.squish = squish
            self.slope = slope
            self.bowl = bowl
        }

        /// The same berm, from and to other spots, every setting kept.
        public func spanning(_ from: Spot, _ to: Spot) -> BermStretch {
            var copy = self
            copy.from = from
            copy.to = to
            return copy
        }

        /// Hold and squish for physics, with stock defaults.
        public var feltHold: Double { hold ?? 1 }
        public var feltSquish: Double { squish ?? 0 }
        /// Bowl steepness for physics, 1 = the race tuning's stock slope.
        public var feltSlope: Double { min(Self.slopeMost, slope ?? 1) }
        /// The most a berm's Slope can be (Ian 2026-12-28: "make the maximum 200").
        public static let slopeMost = 2.0
        /// The Hold slider's deck share, 0 (no deck) through `bermDeckMaxHold`.
        public var feltDeck: Double {
            min(TrackEngine.bermDeckMaxHold, max(0, (deck ?? 0).isFinite ? (deck ?? 0) : 0))
        }
        /// Rail pull for physics: 1 or 0 once the toggle is set; before
        /// that, the old per-berm Hold scale.
        public var feltPull: Double { pull.map { $0 ? 1 : 0 } ?? feltHold }
        /// Whether the rail pulls, for the builder's toggle.
        public var pullOn: Bool { feltPull > 0 }

        /// The way a slope pulls, in degrees (see `angle`).
        public var pullAngle: Double { angle ?? (side == .left ? 90 : -90) }
    }

    /// The strongest a slope can be painted, as a share of `slopePull`.
    public static let slopeMaxDepth = 3.0

    public static let bermDepth = 0.08

    public var id: String
    public var name: String
    public var blurb: String
    public var pieces: [Piece]
    public var handles: [RailHandle]
    public var berms: [BermStretch]
    /// Inside berms -- the cyan line down the middle of the road -- painted
    /// from spot to spot like a rail berm (`side` is unused). Nil on a track
    /// saved before they could be painted: the geometry then draws one down
    /// the middle stretch of every painted rail berm, as it always did.
    public var insideBerms: [BermStretch]?
    /// Rhythm sections: doubles, triples, quads.
    public var rhythms: [Rhythm]
    /// Cyan inside berms drawn freehand, anywhere across the road.
    public var insideLines: [InsideLine]
    /// Solid blocks set on the road.
    public var islands: [Island]
    /// Gravity slopes: stretches of road tipped toward one rail, painted
    /// like a berm. `angle` is the way every ship on it is pulled (`side`
    /// alone on an old one), `depth` how hard, a share of
    /// `TrackConfiguration.slopePull` up to `slopeMaxDepth`.
    public var slopes: [BermStretch]
    /// Patches of gravity set anywhere on the road.
    public var pads: [SlopePad]
    /// The built-in this track was forked from, so an export can go back in
    /// under the built-in's own id.
    public var origin: String?
    /// The sky and landmarks painted in the builder. Nil: never dressed, so
    /// the track draws `Scenery.generated` -- an empty one is a bare sky on
    /// purpose. Cosmetic only; the engine never reads it.
    public var scenery: Scenery?
    /// The ride lines drawn, each opening the rails where it runs past
    /// them. Meollow is the first built-in with them, so they race online.
    /// Saved before several were allowed, a track carried one under
    /// `rideLine`; it reads back as a list of one.
    public var rideLines: [RideLine]
    /// Optional fork: an alternate route between split and join.
    public var forks: [TrackFork]
    /// 3D Supercross vertical rhythm sections (doubles, triples, quads,
    /// tabletops, whoops, and custom mound lanes).
    public var supercrossRhythms: [SupercrossRhythm]
    /// Guard rails: stretches of edge that hold a ship in with the bumpers
    /// off, painted like a berm. Only `side`, `from` and `to` are read.
    public var guardRails: [BermStretch]
    /// The most guard rails one road may carry.
    public static let guardRailLimit = 128
    /// Road 2 of a fork's Y: its own pieces from the split to the merge, both
    /// included, and the marks on them, numbered from the split.
    public var second: TrackBlueprint? {
        get { secondBox.first }
        set { secondBox = newValue.map { [$0] } ?? [] }
    }
    private var secondBox: [TrackBlueprint] = []
    /// Set on the lap by road 2 only, never saved.
    var loop: SecondLoop?
    /// Cutouts are solved from all lines together, numbered in lap order.
    private var rideLandings: [Double]?

    public func rideLanding(at index: Int) -> Double {
        guard let rideLandings, rideLandings.indices.contains(index) else { return 0 }
        return min(1, max(0, rideLandings[index]))
    }

    public mutating func setRideLanding(_ value: Double, at index: Int, count: Int) {
        guard (0 ..< count).contains(index), value.isFinite else { return }
        var settings = (0 ..< count).map { rideLanding(at: $0) }
        settings[index] = min(1, max(0, value))
        rideLandings = settings.contains(where: { $0 > 0 }) ? settings : nil
    }

    public init(
        id: String,
        name: String,
        blurb: String,
        pieces: [Piece],
        handles: [RailHandle] = [],
        berms: [BermStretch] = [],
        insideBerms: [BermStretch]? = nil,
        rhythms: [Rhythm] = [],
        insideLines: [InsideLine] = [],
        islands: [Island] = [],
        slopes: [BermStretch] = [],
        pads: [SlopePad] = [],
        origin: String? = nil,
        scenery: Scenery? = nil,
        rideLines: [RideLine] = [],
        forks: [TrackFork] = [],
        supercrossRhythms: [SupercrossRhythm] = [],
        guardRails: [BermStretch] = []
    ) {
        self.id = id
        self.name = name
        self.blurb = blurb
        self.pieces = pieces
        self.handles = handles
        self.berms = berms
        self.insideBerms = insideBerms
        self.rhythms = rhythms
        self.insideLines = insideLines
        self.islands = islands
        self.slopes = slopes
        self.pads = pads
        self.origin = origin
        self.scenery = scenery
        self.rideLines = rideLines
        self.forks = forks
        self.supercrossRhythms = supercrossRhythms
        self.guardRails = guardRails
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, blurb, pieces, handles, berms, insideBerms, rhythms, insideLines, islands, slopes, pads, origin, scenery, rideLine, rideLines, rideLandings, forks, second, guardRails
        case supercrossRhythms = "supercross"
    }

    /// Tracks saved before handles and painted berms existed carry neither
    /// key; they read back as a track with none.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        blurb = try container.decode(String.self, forKey: .blurb)
        pieces = try container.decode([Piece].self, forKey: .pieces)
        handles = try container.decodeIfPresent([RailHandle].self, forKey: .handles) ?? []
        berms = try container.decodeIfPresent([BermStretch].self, forKey: .berms) ?? []
        insideBerms = try container.decodeIfPresent([BermStretch].self, forKey: .insideBerms)
        rhythms = try container.decodeIfPresent([Rhythm].self, forKey: .rhythms) ?? []
        insideLines = try container.decodeIfPresent([InsideLine].self, forKey: .insideLines) ?? []
        islands = try container.decodeIfPresent([Island].self, forKey: .islands) ?? []
        slopes = try container.decodeIfPresent([BermStretch].self, forKey: .slopes) ?? []
        pads = try container.decodeIfPresent([SlopePad].self, forKey: .pads) ?? []
        origin = try container.decodeIfPresent(String.self, forKey: .origin)
        scenery = try container.decodeIfPresent(Scenery.self, forKey: .scenery)
        rideLandings = try container.decodeIfPresent([Double].self, forKey: .rideLandings)
        rideLines = try container.decodeIfPresent([RideLine].self, forKey: .rideLines)
            ?? (try container.decodeIfPresent(RideLine.self, forKey: .rideLine)).map { [$0] } ?? []
        forks = try container.decodeIfPresent([TrackFork].self, forKey: .forks) ?? []
        supercrossRhythms = try container.decodeIfPresent([SupercrossRhythm].self, forKey: .supercrossRhythms) ?? []
        guardRails = try container.decodeIfPresent([BermStretch].self, forKey: .guardRails) ?? []
        second = try container.decodeIfPresent(TrackBlueprint.self, forKey: .second)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(blurb, forKey: .blurb)
        try container.encode(pieces, forKey: .pieces)
        try container.encode(handles, forKey: .handles)
        try container.encode(berms, forKey: .berms)
        try container.encodeIfPresent(insideBerms, forKey: .insideBerms)
        if !rhythms.isEmpty { try container.encode(rhythms, forKey: .rhythms) }
        if !insideLines.isEmpty { try container.encode(insideLines, forKey: .insideLines) }
        if !islands.isEmpty { try container.encode(islands, forKey: .islands) }
        if !slopes.isEmpty { try container.encode(slopes, forKey: .slopes) }
        if !pads.isEmpty { try container.encode(pads, forKey: .pads) }
        try container.encodeIfPresent(origin, forKey: .origin)
        try container.encodeIfPresent(scenery, forKey: .scenery)
        try container.encodeIfPresent(rideLandings, forKey: .rideLandings)
        if !rideLines.isEmpty { try container.encode(rideLines, forKey: .rideLines) }
        if !forks.isEmpty { try container.encode(forks, forKey: .forks) }
        try container.encodeIfPresent(second, forKey: .second)
        if !guardRails.isEmpty { try container.encode(guardRails, forKey: .guardRails) }
        if !supercrossRhythms.isEmpty { try container.encode(supercrossRhythms, forKey: .supercrossRhythms) }
    }

    /// The same track with every piece's berm lifted off the piece and
    /// painted on as a stretch over it. The solved track is identical: the
    /// geometry reads piece berms as stretches anyway.
    public func migratingPieceBerms() -> TrackBlueprint {
        var copy = self
        for index in copy.pieces.indices {
            guard case let .berm(side, depth) = copy.pieces[index].warble else { continue }
            copy.pieces[index].warble = nil
            guard depth > 0 else { continue }
            copy.berms.append(BermStretch(
                side: side,
                from: Spot(piece: index, along: 0),
                to: Spot(piece: index, along: 1),
                depth: depth
            ))
        }
        return copy
    }

    /// The first rhythm with a pocket on a piece, if any.
    public func rhythm(onPiece index: Int) -> Rhythm? {
        rhythms.first { $0.touches(piece: index) }
    }

    /// The same track with its inside berms painted on explicitly, where a
    /// track saved before they could be painted had them drawn down the
    /// middle of every rail berm. Reads them off the solved track, so the
    /// painted lines land where the drawn ones were. A track that already
    /// has them is returned as is.
    public func paintingInsideBerms(from track: TrackGeometry) -> TrackBlueprint {
        guard insideBerms == nil else { return self }
        var copy = self
        copy.insideBerms = track.insideBermRuns(above: 0.001).map { run in
            BermStretch(side: .left, from: track.spot(atArcLength: run.start), to: track.spot(atArcLength: run.end))
        }
        return copy
    }

    /// Every mark on the lap through one remap of its spots: handles keep
    /// their reach, stretches their side and depth.
    private mutating func remapMarks(
        spot: (Spot) -> Spot?,
        stretch: (BermStretch) -> [BermStretch]
    ) {
        handles = handles.compactMap { handle in spot(handle.at).map { handle.moved(to: $0) } }
        berms = berms.flatMap(stretch)
        insideBerms = insideBerms.map { $0.flatMap(stretch) }
        slopes = slopes.flatMap(stretch)
        guardRails = guardRails.flatMap(stretch)
        pads = pads.compactMap { pad in
            var copy = pad
            guard let moved = spot(pad.at) else { return nil }
            copy.at = moved
            return copy
        }
        // A rhythm or a line left with fewer than two points is gone.
        rhythms = rhythms.compactMap { rhythm in
            var copy = rhythm
            for pin in rhythm.pockets.indices.reversed() {
                if let moved = spot(rhythm.pockets[pin]) {
                    copy.pockets[pin] = moved
                } else {
                    copy.removePocket(at: pin)
                }
            }
            return copy.pockets.count >= 2 ? copy : nil
        }
        insideLines = insideLines.compactMap { line in
            var copy = line
            copy.points = line.points.compactMap { point in spot(point.at).map { InsideLine.Point(at: $0, across: point.across) } }
            if copy.points.count != line.points.count { copy.handles = nil }
            return copy.points.count >= 2 ? copy : nil
        }
        rideLines = rideLines.compactMap { line in
            var copy = line
            copy.points = line.points.compactMap { point in spot(point.at).map { InsideLine.Point(at: $0, across: point.across) } }
            if copy.points.count != line.points.count { copy.handles = nil }
            return copy.points.count >= 2 ? copy : nil
        }
        islands = islands.compactMap { island in
            var copy = island
            guard let moved = spot(island.at) else { return nil }
            copy.at = moved
            return copy
        }
        supercrossRhythms = supercrossRhythms.compactMap { section in
            var copy = section
            guard let moved = spot(section.at) else { return nil }
            copy.at = moved
            return copy
        }
    }

    /// A run of pieces and the marks on them, numbered from its first piece.
    func segment(_ range: ClosedRange<Int>) -> TrackBlueprint {
        var copy = self
        copy.id = ""
        copy.name = ""
        copy.blurb = ""
        copy.origin = nil
        copy.scenery = nil
        copy.rideLandings = nil
        copy.forks = []
        copy.second = nil
        copy.loop = nil
        let count = pieces.count
        copy.remapMarks(
            spot: { range.contains($0.piece) ? Spot(piece: $0.piece - range.lowerBound, along: $0.along) : nil },
            stretch: { stretch in
                let inside = Self.shares(of: stretch, count: count).filter { range.contains($0.piece) }
                    .map { (piece: $0.piece - range.lowerBound, from: $0.from, to: $0.to) }
                return Self.joined(inside, count: count + 1).map { stretch.spanning($0.from, $0.to) }
            }
        )
        copy.pieces = Array(pieces[range])
        return copy
    }

    /// The same track with a run of its pieces, and their marks, swapped for
    /// another's.
    func replacing(_ range: ClosedRange<Int>, with other: TrackBlueprint) -> TrackBlueprint {
        var copy = self
        let count = pieces.count, shift = other.pieces.count - range.count
        func moved(_ piece: Int) -> Int { piece > range.upperBound ? piece + shift : piece }
        copy.pieces.replaceSubrange(range, with: other.pieces)
        let after = copy.pieces.count
        copy.remapMarks(
            spot: { range.contains($0.piece) ? nil : Spot(piece: moved($0.piece), along: $0.along) },
            stretch: { stretch in
                let shares = Self.shares(of: stretch, count: count)
                let outside = shares.filter { !range.contains($0.piece) }.map { (piece: moved($0.piece), from: $0.from, to: $0.to) }
                if outside.count == shares.count { return [stretch.spanning(Spot(piece: moved(stretch.from.piece), along: stretch.from.along), Spot(piece: moved(stretch.to.piece), along: stretch.to.along))] }
                return Self.joined(outside, count: after).map { stretch.spanning($0.from, $0.to) }
            }
        )
        var marks = other
        marks.remapMarks(
            spot: { Spot(piece: $0.piece + range.lowerBound, along: $0.along) },
            stretch: { [$0.spanning(Spot(piece: $0.from.piece + range.lowerBound, along: $0.from.along), Spot(piece: $0.to.piece + range.lowerBound, along: $0.to.along))] }
        )
        copy.handles += marks.handles
        copy.berms += marks.berms
        if copy.insideBerms != nil || marks.insideBerms != nil { copy.insideBerms = (copy.insideBerms ?? []) + (marks.insideBerms ?? []) }
        copy.slopes += marks.slopes
        copy.guardRails += marks.guardRails
        copy.pads += marks.pads
        copy.rhythms += marks.rhythms
        copy.insideLines += marks.insideLines
        copy.rideLines += marks.rideLines
        copy.islands += marks.islands
        copy.supercrossRhythms += marks.supercrossRhythms
        return copy
    }

    /// Takes a piece out, and the marks with it: handles on it go, and a
    /// stretch that started or ended on it is cut back to its neighbours.
    public mutating func removePiece(at index: Int) {
        pieces.remove(at: index)
        let count = pieces.count
        guard count > 0 else {
            handles = []
            berms = []
            insideBerms = insideBerms.map { _ in [] }
            rhythms = []
            insideLines = []
            rideLines = []
            islands = []
            slopes = []
            guardRails = []
            pads = []
            supercrossRhythms = []
            return
        }
        func shift(_ spot: Spot) -> Spot {
            spot.piece > index ? Spot(piece: spot.piece - 1, along: spot.along) : spot
        }
        remapMarks(
            spot: { $0.piece == index ? nil : shift($0) },
            stretch: { stretch in
                let fromGone = stretch.from.piece == index
                let toGone = stretch.to.piece == index
                if fromGone, toGone { return [] }
                var from = shift(stretch.from)
                var to = shift(stretch.to)
                // The piece after the removed one now sits at `index`.
                if fromGone { from = Spot(piece: index % count, along: 0) }
                if toGone { to = Spot(piece: (index - 1 + count) % count, along: 1) }
                return [stretch.spanning(from, to)]
            }
        )
    }

    /// Puts a piece in at `index`, and moves every mark after it along so
    /// each stays on the piece it was on. A stretch running across `index`
    /// runs across the new piece too.
    public mutating func insertPiece(_ piece: Piece, at index: Int) {
        pieces.insert(piece, at: index)
        func shift(_ spot: Spot) -> Spot {
            spot.piece >= index ? Spot(piece: spot.piece + 1, along: spot.along) : spot
        }
        remapMarks(
            spot: { shift($0) },
            stretch: { [$0.spanning(shift($0.from), shift($0.to))] }
        )
    }

    /// Moves a piece, the way `remove(at:)` then `insert(_:at:)` would, and
    /// its marks with it. A painted stretch is cut at piece ends first, so
    /// each piece takes its own share of the berm: moving only the ends
    /// could leave `to` before `from`, and that reads as a berm all the way
    /// round the lap.
    public mutating func movePiece(from source: Int, to destination: Int) {
        let piece = pieces.remove(at: source)
        pieces.insert(piece, at: destination)
        var order = Array(pieces.indices)
        let moved = order.remove(at: source)
        order.insert(moved, at: destination)
        var newIndex = Array(repeating: 0, count: order.count)
        for (position, old) in order.enumerated() { newIndex[old] = position }
        func remap(_ spot: Spot) -> Spot {
            newIndex.indices.contains(spot.piece) ? Spot(piece: newIndex[spot.piece], along: spot.along) : spot
        }
        let count = pieces.count
        remapMarks(
            spot: { remap($0) },
            stretch: { stretch in
                guard stretch.from != stretch.to,
                      newIndex.indices.contains(stretch.from.piece),
                      newIndex.indices.contains(stretch.to.piece)
                else {
                    return [stretch.spanning(remap(stretch.from), remap(stretch.to))]
                }
                let shares = Self.shares(of: stretch, count: count).map {
                    Share(piece: newIndex[$0.piece], from: $0.from, to: $0.to)
                }
                return Self.joined(shares, count: count).map {
                    stretch.spanning($0.from, $0.to)
                }
            }
        )
    }

    typealias Share = (piece: Int, from: Double, to: Double)

    /// The part of a stretch on each piece it crosses, in lap order.
    static func shares(of stretch: BermStretch, count: Int) -> [Share] {
        let start = stretch.from, end = stretch.to
        // A mark off the track has no share of it, and would never be reached.
        guard (0 ..< count).contains(start.piece), (0 ..< count).contains(end.piece) else { return [] }
        if start.piece == end.piece, end.along > start.along {
            return [(start.piece, start.along, end.along)]
        }
        var shares: [Share] = [(start.piece, start.along, 1)]
        var piece = (start.piece + 1) % count
        while piece != end.piece {
            shares.append((piece, 0, 1))
            piece = (piece + 1) % count
        }
        shares.append((end.piece, 0, end.along))
        return shares.filter { $0.to - $0.from > 1e-9 }
    }

    /// Shares that still touch, back together as stretches, across the line too.
    static func joined(_ shares: [Share], count: Int) -> [(from: Spot, to: Spot)] {
        func touches(_ end: Spot, _ share: Share) -> Bool {
            end.piece == share.piece
                ? end.along >= share.from - 1e-9
                : end.piece + 1 == share.piece && end.along >= 1 - 1e-9 && share.from <= 1e-9
        }
        var runs: [(from: Spot, to: Spot)] = []
        for share in shares.sorted(by: { ($0.piece, $0.from) < ($1.piece, $1.from) }) {
            if let last = runs.last, touches(last.to, share) {
                let along = last.to.piece == share.piece ? max(last.to.along, share.to) : share.to
                runs[runs.count - 1].to = Spot(piece: share.piece, along: along)
            } else {
                runs.append((Spot(piece: share.piece, along: share.from), Spot(piece: share.piece, along: share.to)))
            }
        }
        if runs.count > 1, let first = runs.first, let last = runs.last,
           last.to.piece == count - 1, last.to.along >= 1 - 1e-9,
           first.from.piece == 0, first.from.along <= 1e-9 {
            runs[runs.count - 1].to = first.to
            runs.removeFirst()
        }
        return runs
    }
}
