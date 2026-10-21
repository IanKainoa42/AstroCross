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

    public struct Piece: Codable, Equatable, Sendable, Identifiable {
        public var id: UUID = UUID()
        public var shape: Shape
        /// Width where the piece starts.
        public var halfWidth: Double
        /// Width where the piece ends; the lane tapers smoothly between. Nil keeps it even.
        public var endHalfWidth: Double?
        public var warble: Warble?
        /// Up on a bridge. A run of raised pieces ramps up at its start and
        /// down at its end, and may cross over road on the ground.
        public var raised: Bool

        private enum CodingKeys: String, CodingKey {
            case shape, halfWidth, endHalfWidth, warble, raised
        }

        public init(shape: Shape, halfWidth: Double, endHalfWidth: Double? = nil, warble: Warble? = nil, raised: Bool = false) {
            self.id = UUID()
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
        /// How far each pocket pushes its rail out.
        public var depth: Double
        /// Arc length each pocket runs, centre eased to centre eased.
        public var width: Double
        /// Whether each pocket is painted as a berm.
        public var bermed: Bool
        /// How much of the way the other rail pulls in opposite each pocket,
        /// so the lane zig-zags: 0 is none, 1 leaves only a slot
        /// (`TrackGeometry.chicaneFloor`) and no straight line runs through.
        public var chicane: Double
        /// How hard leaving a pocket's berm throws the ship at the next
        /// pocket: 0 leaves it all to the pilot, 1 aims it square at the landing.
        public var toss: Double

        public var count: Int { pockets.count }

        public init(pockets: [Spot], startSide: RailSide = .left, depth: Double = 0.2, width: Double = 1.2, bermed: Bool = true, chicane: Double = 0, toss: Double = 0) {
            self.pockets = pockets
            self.startSide = startSide
            self.depth = depth
            self.width = width
            self.bermed = bermed
            self.chicane = chicane
            self.toss = toss
        }

        /// `count` pockets spread evenly along one piece.
        public init(piece: Int, count: Int = 2, startSide: RailSide = .left, depth: Double = 0.2, width: Double = 1.2, bermed: Bool = true, chicane: Double = 0, toss: Double = 0) {
            self.init(
                pockets: Self.centres(count: count).map { Spot(piece: piece, along: $0) },
                startSide: startSide, depth: depth, width: width, bermed: bermed, chicane: chicane, toss: toss
            )
        }

        /// Where along one piece `count` evenly spread pockets sit, 0...1.
        public static func centres(count: Int) -> [Double] {
            let count = max(2, count)
            return (0 ..< count).map { (Double($0) + 0.5) / Double(count) }
        }

        public func side(ofPocket index: Int) -> RailSide {
            index.isMultiple(of: 2) ? startSide : (startSide == .left ? .right : .left)
        }

        /// Whether any pocket sits on this piece.
        public func touches(piece: Int) -> Bool {
            pockets.contains { $0.piece == piece }
        }

        private enum CodingKeys: String, CodingKey {
            case pockets, piece, count, startSide, depth, width, bermed, chicane, toss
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
            depth = try container.decodeIfPresent(Double.self, forKey: .depth) ?? 0.2
            width = try container.decodeIfPresent(Double.self, forKey: .width) ?? 1.2
            bermed = try container.decodeIfPresent(Bool.self, forKey: .bermed) ?? true
            chicane = try container.decodeIfPresent(Double.self, forKey: .chicane) ?? 0
            toss = try container.decodeIfPresent(Double.self, forKey: .toss) ?? 0
        }

        public func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(pockets, forKey: .pockets)
            try container.encode(startSide, forKey: .startSide)
            try container.encode(depth, forKey: .depth)
            try container.encode(width, forKey: .width)
            try container.encode(bermed, forKey: .bermed)
            if chicane > 0 { try container.encode(chicane, forKey: .chicane) }
            if toss > 0 { try container.encode(toss, forKey: .toss) }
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

        public init(points: [Point]) {
            self.points = points
        }
    }

    /// A solid block on the road, set anywhere on it: ships go round it or
    /// bounce off it. Rounded at both ends, it runs along the road.
    public struct Island: Codable, Equatable, Sendable {
        public var at: Spot
        /// Across the road: -1 on the right rail, 0 the middle, 1 the left rail.
        public var across: Double
        /// Arc length it runs along the road, end to end.
        public var length: Double
        /// How wide it stands, side to side.
        public var width: Double

        public init(at: Spot, across: Double = 0, length: Double = 0.6, width: Double = 0.14) {
            self.at = at
            self.across = across
            self.length = length
            self.width = width
        }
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

        public init(at: Spot, across: Double = 0, length: Double = 0.6, width: Double = 0.8, angle: Double = 0, depth: Double = 2.0, fixed: Bool? = nil) {
            self.fixed = fixed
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

        public init(side: RailSide, from: Spot, to: Spot, depth: Double = TrackBlueprint.bermDepth, angle: Double? = nil, fixed: Bool? = nil) {
            self.side = side
            self.from = from
            self.to = to
            self.depth = depth
            self.angle = angle
            self.fixed = fixed
        }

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
        scenery: Scenery? = nil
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
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, blurb, pieces, handles, berms, insideBerms, rhythms, insideLines, islands, slopes, pads, origin, scenery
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
        copy.insideBerms = track.insideBermRuns().map { run in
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
        pads = pads.compactMap { pad in
            var copy = pad
            guard let moved = spot(pad.at) else { return nil }
            copy.at = moved
            return copy
        }
        // A rhythm or a line left with fewer than two points is gone.
        rhythms = rhythms.compactMap { rhythm in
            var copy = rhythm
            copy.pockets = rhythm.pockets.compactMap(spot)
            return copy.pockets.count >= 2 ? copy : nil
        }
        insideLines = insideLines.compactMap { line in
            var copy = line
            copy.points = line.points.compactMap { point in spot(point.at).map { InsideLine.Point(at: $0, across: point.across) } }
            return copy.points.count >= 2 ? copy : nil
        }
        islands = islands.compactMap { island in
            var copy = island
            guard let moved = spot(island.at) else { return nil }
            copy.at = moved
            return copy
        }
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
            islands = []
            slopes = []
            pads = []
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
                return [BermStretch(side: stretch.side, from: from, to: to, depth: stretch.depth, angle: stretch.angle)]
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
            stretch: { [BermStretch(side: $0.side, from: shift($0.from), to: shift($0.to), depth: $0.depth, angle: $0.angle)] }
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
                    return [BermStretch(side: stretch.side, from: remap(stretch.from), to: remap(stretch.to), depth: stretch.depth, angle: stretch.angle)]
                }
                let shares = Self.shares(of: stretch, count: count).map {
                    Share(piece: newIndex[$0.piece], from: $0.from, to: $0.to)
                }
                return Self.joined(shares, count: count).map {
                    BermStretch(side: stretch.side, from: $0.from, to: $0.to, depth: stretch.depth, angle: stretch.angle)
                }
            }
        )
    }

    private typealias Share = (piece: Int, from: Double, to: Double)

    /// The part of a stretch on each piece it crosses, in lap order.
    private static func shares(of stretch: BermStretch, count: Int) -> [Share] {
        let start = stretch.from, end = stretch.to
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
    private static func joined(_ shares: [Share], count: Int) -> [(from: Spot, to: Spot)] {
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

/// How far each rail has been pushed out, per sample. Rails only ever move
/// outward, and only so far, so a race can bend a track but never close it.
public struct RailDeformation: Equatable, Sendable {
    public private(set) var left: [Double]
    public private(set) var right: [Double]
    /// Bumped on every change, so the renderer redraws rails only when one moved.
    public private(set) var revision: UInt64 = 0

    public init(sampleCount: Int) {
        left = Array(repeating: 0, count: sampleCount)
        right = Array(repeating: 0, count: sampleCount)
    }

    /// Rails exactly as another board has them, for a guest drawing the
    /// host's dents.
    public init(left: [Double], right: [Double], revision: UInt64) {
        self.left = left
        self.right = right
        self.revision = revision
    }

    public func amount(_ side: RailSide, at index: Int) -> Double {
        let values = side == .left ? left : right
        return values.indices.contains(index) ? values[index] : 0
    }

    public var deepest: Double { max(left.max() ?? 0, right.max() ?? 0) }

    /// Dents the rail outward around `centre`, `depth` at the middle and
    /// easing to nothing `radius` of arc length either side.
    public mutating func bend(
        _ side: RailSide,
        around centre: Int,
        by depth: Double,
        radius: Double,
        cap: Double,
        track: TrackGeometry
    ) {
        guard depth > 0, radius > 0, left.count == track.samples.count else { return }
        switch side {
        case .left: Self.spread(&left, centre: centre, depth: depth, radius: radius, cap: cap, track: track)
        case .right: Self.spread(&right, centre: centre, depth: depth, radius: radius, cap: cap, track: track)
        }
        revision &+= 1
    }

    private static func spread(
        _ rail: inout [Double],
        centre: Int,
        depth: Double,
        radius: Double,
        cap: Double,
        track: TrackGeometry
    ) {
        let count = rail.count
        let samples = track.samples
        let centreArc = samples[centre].arcLength
        let total = track.totalLength
        let span = Int((radius / (track.segmentLength.first ?? 0.05)).rounded(.up)) + 2
        for step in -span ... span {
            let index = (centre + step % count + count) % count
            let direct = abs(samples[index].arcLength - centreArc)
            let distance = min(direct, total - direct)
            guard distance < radius else { continue }
            let t = distance / radius
            let falloff = 1 - t * t * (3 - 2 * t)
            let target = min(cap, rail[index] + depth * falloff)
            rail[index] = max(rail[index], target)
        }
    }
}

/// Dynamic gravity ruts cut into the tarmac by ships racing over multiple laps.
/// Discretized into lateral bins across each sample's width.
public struct TrackRutMap: Equatable, Sendable {
    public static let binCount = 21
    public static let centerBin = 10

    public let sampleCount: Int
    /// Wear level per sample and bin, stored as a flat array of size `sampleCount * binCount`.
    public private(set) var wear: [Float]
    public private(set) var revision: UInt64 = 0

    public init(sampleCount: Int) {
        self.sampleCount = max(1, sampleCount)
        self.wear = Array(repeating: 0, count: max(1, sampleCount * Self.binCount))
    }

    public init(sampleCount: Int, wear: [Float], revision: UInt64) {
        self.sampleCount = max(1, sampleCount)
        self.wear = wear
        self.revision = revision
    }

    public func wear(at sampleIndex: Int, bin: Int) -> Double {
        guard sampleIndex >= 0, sampleIndex < sampleCount, bin >= 0, bin < Self.binCount else { return 0 }
        return Double(wear[sampleIndex * Self.binCount + bin])
    }

    /// Lateral normalized offset u in [-1, 1] to bin index in [0, 20]
    public static func binIndex(forNormalizedOffset u: Double) -> Int {
        let clamped = max(-1.0, min(1.0, u))
        let bin = Int(((clamped + 1.0) / 2.0 * Double(binCount - 1)).rounded())
        return max(0, min(binCount - 1, bin))
    }

    /// Normalized offset u in [-1, 1] for bin index
    public static func normalizedOffset(forBin bin: Int) -> Double {
        Double(bin) / Double(binCount - 1) * 2.0 - 1.0
    }

    /// Press wear into a sample at normalized lateral offset u in [-1, 1].
    ///
    /// The groove is `radius` bins to a side, wide enough for a whole hull.
    /// The tarmac is soft: whatever wear stands just outside the fresh line,
    /// out to three radii, is pushed back by `melt` of what went in, so a
    /// line flown beside an old rut drags that rut over instead of cutting a
    /// second lane next to it. Only lines a good part of the road apart
    /// stand as separate ruts.
    public mutating func deposit(
        around sampleIndex: Int,
        normalizedOffset u: Double,
        amount: Double,
        radius: Double = 2.5,
        melt: Double = 0.35
    ) {
        guard sampleIndex >= 0, sampleIndex < sampleCount, amount > 0 else { return }
        let clamped = max(-1.0, min(1.0, u))
        let center = (clamped + 1.0) / 2.0 * Double(Self.binCount - 1)
        let baseIndex = sampleIndex * Self.binCount
        let reach = max(1.0, radius)
        let meltReach = reach * 3

        var changed = false
        for b in 0 ..< Self.binCount {
            let distance = abs(Double(b) - center)
            guard distance <= meltReach else { continue }
            let idx = baseIndex + b
            let current = wear[idx]
            let updated: Float
            if distance <= reach {
                let t = distance / (reach + 0.5)
                updated = min(1.5, current + Float(amount * (1 - t * t)))
            } else {
                guard current > 0 else { continue }
                let fade = 1 - (distance - reach) / (meltReach - reach)
                updated = max(0, current - Float(amount * melt * fade))
            }
            if updated != current {
                wear[idx] = updated
                changed = true
            }
        }
        if changed {
            revision &+= 1
        }
    }

    /// One rut across a sample: where its middle sits and how deep it is.
    public struct Lane: Equatable, Sendable {
        public var centerOffset: Double
        public var wear: Double

        public init(centerOffset: Double, wear: Double) {
            self.centerOffset = centerOffset
            self.wear = wear
        }
    }

    /// The ruts across one sample, left rail to right: each unbroken run of
    /// worn bins is one lane, centred on the weight of its wear.
    public func lanes(at sampleIndex: Int, threshold: Double = 0.05) -> [Lane] {
        guard sampleIndex >= 0, sampleIndex < sampleCount else { return [] }
        let baseIndex = sampleIndex * Self.binCount
        var lanes: [Lane] = []
        var weight = 0.0, moment = 0.0, peak = 0.0
        func close() {
            if peak > threshold { lanes.append(Lane(centerOffset: moment / weight, wear: peak)) }
            weight = 0; moment = 0; peak = 0
        }
        for b in 0 ..< Self.binCount {
            let w = Double(wear[baseIndex + b])
            if w > 0.02 {
                weight += w
                moment += w * Self.normalizedOffset(forBin: b)
                peak = max(peak, w)
            } else if weight > 0 {
                close()
            }
        }
        if weight > 0 { close() }
        return lanes
    }

    /// The rut a ship at `u` is in or on the lip of: its depth and the
    /// normalized offset of its middle. `reach` is how far, in bins, the
    /// groove's pull extends from its middle.
    public func rutChannel(at sampleIndex: Int, normalizedOffset u: Double, reach: Double = 3.5) -> (wear: Double, centerOffset: Double)? {
        let binWidth = 2.0 / Double(Self.binCount - 1)
        let near = lanes(at: sampleIndex)
            .filter { abs($0.centerOffset - u) <= reach * binWidth }
            .min { abs($0.centerOffset - u) < abs($1.centerOffset - u) }
        return near.map { (wear: $0.wear, centerOffset: $0.centerOffset) }
    }
}

/// The track as a line down the middle with width to each rail, solved into
/// points at evenly spaced arc lengths. All the physics runs against this.
///
/// Rails start out parallel at `leftWidth` and `rightWidth`. Mid-race collisions
/// push them outward via `RailDeformation`, which is added to base width via
/// `halfWidth(_:index:deformation:)`.
public struct TrackGeometry: Equatable, Sendable {
    public struct Sample: Equatable, Sendable {
        public var point: SIMD2<Double>
        /// Unit tangent, pointing the way the ships run.
        public var tangent: SIMD2<Double>
        /// Unit normal, ninety degrees left of the tangent.
        public var normal: SIMD2<Double>
        /// Distance from the start line to this sample.
        public var arcLength: Double
    }

    public let id: String
    public let name: String
    public let blurb: String
    public let samples: [Sample]
    /// Distance from each sample to the next.
    public let segmentLength: [Double]
    public let totalLength: Double
    /// Base distance from the centreline to each rail, before any bending.
    public let leftWidth: [Double]
    public let rightWidth: [Double]
    /// Signed bend of the centreline in radians per unit, positive left.
    public let curvature: [Double]
    /// Samples inside a hairpin's bowl, where a rail facing back
    /// against the run is the end wall, not a tooth.
    public let inHairpin: [Bool]
    /// Where each blueprint piece starts and ends, in arc length.
    public let pieceSpans: [ClosedRange<Double>]
    /// How far up a bridge each sample is: 0 on the ground, 1 on the deck.
    public let height: [Double]
    /// Bank strength on each rail, independent of the inset depth.
    public let bermLeft: [Double]
    public let bermRight: [Double]
    /// Raised center berm ridge strength along the inside line of corners.
    public let centerBerm: [Double]
    /// How hard a gravity slope pulls a ship across the road here, a share
    /// of `slopePull`: positive toward the left rail, negative the right.
    public let slope: [Double]
    /// And down the road: positive onward, negative back.
    public let slopeAlong: [Double]
    /// The blueprint's slope pads as laid on the road.
    public let pads: [PadField]

    /// One slope pad laid on the samples: how much of it each sample is under.
    public struct PadField: Equatable, Sendable {
        public var weights: [Double]
        public var centre: Int
        public var across: Double
        public var half: Double
        public var radians: Double
        public var depth: Double
        /// Set when the pad pulls one fixed way, in world axes.
        public var world: SIMD2<Double>?
    }

    /// Where pad `pad` reaches across the road at sample `index`: its right
    /// and left edges, or nil where the patch is not.
    public func padEdges(_ pad: Int, at index: Int) -> (right: SIMD2<Double>, left: SIMD2<Double>)? {
        guard pads.indices.contains(pad), samples.indices.contains(index), pads[pad].weights[index] > 0.5 else { return nil }
        let field = pads[pad]
        func at(_ across: Double) -> SIMD2<Double> {
            samples[index].point + samples[index].normal * offset(across: max(-1, min(1, across)), at: index)
        }
        return (at(field.across - field.half), at(field.across + field.half))
    }

    /// The direction pad `pad` pulls at sample `index`, unit length, in world axes.
    public func padDirection(_ pad: Int, at index: Int) -> SIMD2<Double> {
        guard pads.indices.contains(pad), samples.indices.contains(index) else { return .zero }
        if let world = pads[pad].world { return world }
        let r = pads[pad].radians
        return samples[index].tangent * cos(r) + samples[index].normal * sin(r)
    }

    /// A pad's patch on the map: the corners of its outline, in order.
    public func padOutline(_ pad: Int) -> [SIMD2<Double>] {
        guard pads.indices.contains(pad) else { return [] }
        let field = pads[pad]
        let count = samples.count
        guard let gap = (0 ..< count).first(where: { field.weights[$0] <= 0.5 }) else { return [] }
        let run = (1 ... count).map { (gap + $0) % count }.filter { field.weights[$0] > 0.5 }
        func edge(_ across: Double) -> [SIMD2<Double>] {
            run.map { samples[$0].point + samples[$0].normal * offset(across: max(-1, min(1, across)), at: $0) }
        }
        return edge(field.across - field.half) + edge(field.across + field.half).reversed()
    }

    /// The pull of every slope pad under a ship at `offset` from the
    /// centreline of sample `index`, a share of `slopePull`, in world axes.
    public func padPull(at index: Int, offset: Double) -> SIMD2<Double> {
        var pull = SIMD2<Double>(0, 0)
        guard !pads.isEmpty, samples.indices.contains(index) else { return pull }
        let across = self.across(offset: offset, at: index)
        let sample = samples[index]
        for pad in pads {
            let along = pad.weights[index]
            guard along > 0 else { continue }
            let side = 1 - Self.smoothstep(max(0, pad.half - 0.2), pad.half, abs(across - pad.across))
            guard side > 0 else { continue }
            let felt = along * side * min(TrackBlueprint.slopeMaxDepth, pad.depth)
            pull += (pad.world ?? sample.normal * sin(pad.radians) + sample.tangent * cos(pad.radians)) * felt
        }
        return pull
    }
    /// How far each rail's handles were held short of what they asked,
    /// measured from the rail the track has with no handles: positive where a push was cut back (it leaned too
    /// steep, would have met another stretch, or would fold a corner),
    /// negative where a pull was let out (it leaned too steep, or reached
    /// `pinchFloor`). The builder shows a handle's asked and got from this.
    public let heldLeft: [Double]
    public let heldRight: [Double]
    /// The handles the rhythm sections laid for their pockets, for the
    /// builder to draw; their shape moves with the sliders, their pins by hand.
    public let rhythmHandles: [TrackBlueprint.RailHandle]
    /// Each pocket as laid: which rhythm, which of its pins, and the rail
    /// it bulged -- in lap order within each rhythm.
    public let rhythmPockets: [RhythmPocket]
    /// Where the cyan inside berm runs across the road at each sample,
    /// signed like `Placement.offset`: 0 down the middle.
    public let centerOffset: [Double]
    /// Every inside berm on its own, so two can run side by side: the
    /// painted one down the middle first, then each drawn line.
    /// `centerBerm`/`centerOffset` are the strongest of them at a sample.
    public let insideLanes: [InsideLane]

    /// One inside berm laid on the samples: how strong it is at each, and
    /// where it runs across the road.
    public struct InsideLane: Equatable, Sendable {
        public var strength: [Double]
        public var offset: [Double]
    }
    /// Where leaving a pocket's berm throws a ship, sample by sample.
    public let toss: [Toss?]
    /// The solid blocks on the road.
    public let blocks: [Block]

    public struct RhythmPocket: Equatable, Sendable {
        public var rhythm: Int
        public var pocket: Int
        public var side: RailSide
        public var sampleIndex: Int
    }

    /// A pocket's throw: riding `side`, leaving it launches the ship off
    /// the lip at `pitch` (radians off the road, away from `side`), turned
    /// `strength` of the way there. `landing` is the next pocket's pin.
    public struct Toss: Equatable, Sendable {
        public var side: RailSide
        public var landing: Int
        public var landingSide: RailSide
        public var strength: Double
        public var pitch: Double
    }

    /// A solid block: every point within `radius` of its spine, a line
    /// down the road at the block's place across it.
    public struct Block: Equatable, Sendable {
        public var spine: [SIMD2<Double>]
        public var radius: Double
        /// The sample under its middle, and how far along the lap it
        /// reaches each way from there.
        public var sampleIndex: Int
        public var reach: Double
        /// Where its middle sits across the road, like `Placement.offset`.
        public var offset: Double
        public var raised: Bool
        /// Which of the blueprint's islands it is.
        public var island: Int

        /// The nearest point on the spine to `position`.
        public func closest(to position: SIMD2<Double>) -> SIMD2<Double> {
            guard var best = spine.first else { return position }
            var bestDistance = simd_length_squared(position - best)
            for index in spine.indices.dropLast() {
                let start = spine[index]
                let edge = spine[index + 1] - start
                let lengthSquared = simd_length_squared(edge)
                let t = lengthSquared > 1e-12 ? min(1, max(0, simd_dot(position - start, edge) / lengthSquared)) : 0
                let point = start + edge * t
                let distance = simd_length_squared(position - point)
                if distance < bestDistance {
                    best = point
                    bestDistance = distance
                }
            }
            return best
        }
    }
    /// The pieces this track was solved from. Kept so renderers read the
    /// warbles off the track they are drawing instead of looking the
    /// blueprint back up by id, which silently misses custom tracks.
    public let blueprint: TrackBlueprint
    /// The scenery this track draws when its blueprint was never dressed,
    /// worked out once here rather than on every frame that draws it.
    public private(set) var autoScenery = Scenery()
    /// What the track looks like past its rails: as painted, or as picked.
    public var scenery: Scenery { blueprint.scenery ?? autoScenery }

    public func berm(_ side: RailSide, at index: Int) -> Double {
        let values = side == .left ? bermLeft : bermRight
        return values.indices.contains(index) ? values[index] : 0
    }

    /// Inside a painted berm, merges and all -- where a berm is drawn. Its
    /// hold eases on past the painted ends, and drawing that too ran the
    /// line over whatever came next, the finish line included.
    public func isBermed(_ side: RailSide, at index: Int) -> Bool {
        berm(side, at: index) >= 0.99
    }

    public func slope(at index: Int) -> Double {
        slope.indices.contains(index) ? slope[index] : 0
    }

    public func slopeAlong(at index: Int) -> Double {
        slopeAlong.indices.contains(index) ? slopeAlong[index] : 0
    }

    /// A slope's pull here as a direction on the map, as long as its share
    /// of `slopePull`. Zero off every slope.
    public func slopeVector(at index: Int) -> SIMD2<Double> {
        guard samples.indices.contains(index) else { return .zero }
        return samples[index].normal * slope(at: index) + samples[index].tangent * slopeAlong(at: index)
    }

    public func centerBerm(at index: Int) -> Double {
        centerBerm.indices.contains(index) ? centerBerm[index] : 0
    }

    public func centerOffset(at index: Int) -> Double {
        centerOffset.indices.contains(index) ? centerOffset[index] : 0
    }

    /// Where the cyan inside berm is drawn at a sample.
    public func insideBermPoint(at index: Int) -> SIMD2<Double> {
        samples[index].point + samples[index].normal * centerOffset(at: index)
    }

    /// Where one lane's inside berm is drawn at a sample.
    public func insideBermPoint(lane: Int, at index: Int) -> SIMD2<Double> {
        samples[index].point + samples[index].normal * insideLanes[lane].offset[index]
    }

    /// Which way the inside berm runs at a sample: down the road, leaning
    /// with the line where it crosses it.
    public func insideBermDirection(at index: Int) -> SIMD2<Double> {
        let next = (index + 1) % samples.count
        return insideDirection(index, lean: centerOffset(at: next) - centerOffset(at: index))
    }

    /// Which way one lane's inside berm runs at a sample.
    public func insideBermDirection(lane: Int, at index: Int) -> SIMD2<Double> {
        let next = (index + 1) % samples.count
        let offset = insideLanes[lane].offset
        return insideDirection(index, lean: offset[next] - offset[index])
    }

    private func insideDirection(_ index: Int, lean: Double) -> SIMD2<Double> {
        let direction = samples[index].tangent + samples[index].normal * (lean / max(segmentLength[index], 1e-9))
        let length = simd_length(direction)
        return length > 1e-9 ? direction / length : samples[index].tangent
    }

    /// The inside berm nearest a place across the road at a sample, of
    /// those holding there: which lane, how strong, and where it runs.
    public func insideLane(near offset: Double, at index: Int) -> (lane: Int, strength: Double, offset: Double)? {
        var best: (lane: Int, strength: Double, offset: Double)?
        for (number, lane) in insideLanes.enumerated() where lane.strength.indices.contains(index) && lane.strength[index] > 0.05 {
            let at = lane.offset[index]
            if best.map({ abs(at - offset) < abs($0.offset - offset) }) ?? true {
                best = (number, lane.strength[index], at)
            }
        }
        return best
    }

    public func toss(at index: Int) -> Toss? {
        toss.indices.contains(index) ? toss[index] : nil
    }

    /// Where a spot sits across the road, as -1 (right rail) to 1 (left rail).
    public func across(offset: Double, at index: Int) -> Double {
        let width = offset >= 0 ? leftWidth[index] : rightWidth[index]
        return width > 1e-9 ? max(-1, min(1, offset / width)) : 0
    }

    /// The offset from the centreline of a place set `across` the road.
    public func offset(across: Double, at index: Int) -> Double {
        across * (across >= 0 ? leftWidth[index] : rightWidth[index])
    }

    /// Where an inside berm is drawn, as arc-length runs round the lap,
    /// wrapping past the line. Whether painted or drawn down a rail berm.
    public func insideBermRuns() -> [(start: Double, end: Double)] {
        let count = samples.count
        guard count > 0 else { return [] }
        func on(_ index: Int) -> Bool { centerBerm[index] >= 0.5 }
        if !centerBerm.contains(where: { $0 < 0.5 }) { return [(0, totalLength)] }
        guard let first = (0 ..< count).first(where: { on($0) && !on(($0 - 1 + count) % count) }) else { return [] }
        var runs: [(start: Double, end: Double)] = []
        var index = first
        var seen = 0
        while seen < count {
            if on(index) {
                let start = samples[index].arcLength
                while on((index + 1) % count), seen < count {
                    index = (index + 1) % count
                    seen += 1
                }
                runs.append((start, samples[index].arcLength))
            }
            index = (index + 1) % count
            seen += 1
        }
        return runs
    }

    /// Arc length a bridge takes to climb up or come back down.
    public static let rampLength = 0.5

    /// On the deck rather than the ground: past halfway up the ramp.
    public func isRaised(_ index: Int) -> Bool { height[index] >= 0.5 }

    public var hasBridges: Bool { height.contains { $0 > 0 } && height.contains { $0 < 1 } }

    /// Two spots on the lap can touch: the same level, or so close along the
    /// lap that they are one stretch of road halfway up a ramp.
    public func sameLevel(_ a: Int, _ b: Int) -> Bool {
        if abs(height[a] - height[b]) < 0.5 { return true }
        let along = abs(samples[a].arcLength - samples[b].arcLength)
        return min(along, totalLength - along) < Self.rampLength * 1.2
    }

    public static let controlSpacing = 0.2
    public static let samplesPerSegment = 12
    /// Arc length over which one piece's width eases into the next.
    public static let widthEase = 0.6
    /// The furthest a rail can be bent out of line.
    /// Small, because passes of a packed track run wall to wall.
    public static let bendCap = 0.038

    /// How far a warble presses each rail in, `u` along a piece `span` long.
    /// Both ends ease in over half a wavelength, so a kicker never starts on a step.
    public static func kick(_ warble: TrackBlueprint.Warble, at u: Double, along span: Double) -> (left: Double, right: Double) {
        switch warble {
        case .berm:
            // A berm holds, it never presses: its line is the rail's.
            return (0, 0)
        case let .alternating(wavelength, depth):
            let envelope = smoothstep(0, wavelength / 2, u) * smoothstep(0, wavelength / 2, span - u)
            let wave = sin(2 * .pi * u / wavelength)
            return (depth * pow(max(0, wave), 2) * envelope, depth * pow(max(0, -wave), 2) * envelope)
        case let .whoops(wavelength, depth):
            let envelope = smoothstep(0, wavelength / 2, u) * smoothstep(0, wavelength / 2, span - u)
            let pinch = depth * pow(sin(.pi * u / wavelength), 2) * envelope
            return (pinch, pinch)
        case let .teeth(side, spacing, depth):
            guard spacing > 0 else { return (0, 0) }
            let phase = (u / spacing).truncatingRemainder(dividingBy: 1)
            // The face takes `toothFace` along, steep enough to hit nose first
            // but never a single-sample cliff a fast ship could tunnel past.
            let face = min(0.5, toothFace / spacing)
            let shape = phase < face ? phase / face : (1 - phase) / (1 - face)
            // The last tooth fades so the piece never ends on a step.
            let inset = depth * shape * smoothstep(0, spacing, span - u)
            return side == .left ? (inset, 0) : (0, inset)
        }
    }

    /// The cyan center berm is shorter than the outer rail berm, concentrated on the apex middle 60%
    /// of the turn so pilots have room to dive in, transfer across ruts, or skip the corner.
    private static func centerBermEnvelope(at u: Double, along span: Double) -> Double {
        guard span > 0 else { return 0 }
        let start = span * 0.20
        let end = span * 0.80
        guard u >= start && u <= end else { return 0 }
        let trimmedSpan = end - start
        let localU = u - start
        return smoothstep(0, trimmedSpan * 0.25, localU) * smoothstep(0, trimmedSpan * 0.25, trimmedSpan - localU)
    }

    // MARK: Handles and painted berms

    /// How far along the lap a small handle's pull reaches before the rail
    /// is back to the piece's own width; a big pull reaches further. Two
    /// handles closer than this on the same rail blend straight into each other.
    public static let handleReach = 1.2
    /// The steepest a handle leans its rail out of line, width per unit
    /// along. Steeper is a step a ship gets snapped past rather than a
    /// wall it hits, so a steeper pull is eased back to this.
    public static let handleLean = 1.0
    /// Least room a pushed-out rail leaves the rail of another stretch of
    /// the lap, over and above the bend each may take.
    public static let railClearance = 0.08
    /// Road closer than this along the lap is one stretch: a corner's walls
    /// are kept apart by `pinchInsideWalls`, not by `clearRails`.
    static let sameStretch = 1.2

    /// How far one handle's pull reaches: `handleReach`, or the reach the
    /// handle asks for, or further for a pull big enough that its rail
    /// would otherwise lean past `handleLean`.
    static func handleReach(for offset: Double, asked: Double? = nil) -> Double {
        max(asked ?? handleReach, abs(offset) * 1.6 / handleLean)
    }
    /// Two painted berms on the same rail with less than this between them
    /// run as one, so the hold never lets go and grabs again between them.
    public static let bermJoin = 0.6
    /// Arc length the berm's hold eases in over before a painted stretch
    /// starts and out over after it ends. A berm never moves the rail --
    /// its line is the rail's, shaped by the handles -- so this is the only
    /// thing about it with an end to feel.
    public static let bermLead = 0.15
    /// The steepest a lip throws, off the road (60°).
    public static let maxTossPitch = Double.pi / 3

    /// A painted berm in laid units, merged with its neighbours.
    struct BermRun {
        var side: RailSide
        var start: Double
        var end: Double
        var depth: Double
        /// All the way round.
        var ring = false
    }

    static func bermRuns(
        _ stretches: [TrackBlueprint.BermStretch],
        arc: (TrackBlueprint.Spot) -> Double?,
        length: Double,
        adding extra: [BermRun] = []
    ) -> [BermRun] {
        guard length > 0 else { return [] }
        var runs: [BermRun] = []
        for side in RailSide.allCases {
            var spans: [BermRun] = stretches.filter { $0.side == side && $0.depth > 0 }.compactMap { stretch in
                guard var start = arc(stretch.from), var end = arc(stretch.to), abs(end - start) > 1e-6 else { return nil }
                if start >= length { start -= length }
                if end >= length { end -= length }
                if end <= start { end += length }
                return BermRun(side: side, start: start, end: end, depth: stretch.depth)
            }
            // Runs already in laid units, from wherever on the lap they start.
            spans += extra.filter { $0.side == side }.map { run in
                var start = run.start.truncatingRemainder(dividingBy: length)
                if start < 0 { start += length }
                return BermRun(side: side, start: start, end: start + (run.end - run.start), depth: run.depth)
            }
            spans.sort { $0.start < $1.start }
            var merged: [BermRun] = []
            for span in spans {
                if var last = merged.last, span.start <= last.end + bermJoin {
                    last.end = max(last.end, span.end)
                    last.depth = max(last.depth, span.depth)
                    merged[merged.count - 1] = last
                } else {
                    merged.append(span)
                }
            }
            // Across the line, the last run may reach round into the first.
            if merged.count > 1, let first = merged.first, let last = merged.last, last.end + bermJoin >= first.start + length {
                merged[merged.count - 1].end = max(last.end, first.end + length)
                merged[merged.count - 1].depth = max(last.depth, first.depth)
                merged.removeFirst()
            }
            for index in merged.indices where merged[index].end - merged[index].start >= length - bermJoin {
                merged[index].ring = true
            }
            runs += merged
        }
        return runs
    }

    /// One berm run at `s`: how hard it holds a ship (`strength`, easing in
    /// just past both ends), and the cyan center berm on the inside line.
    static func bermRun(_ run: BermRun, at s: Double, length: Double) -> (strength: Double, center: Double) {
        if run.ring {
            let u = (s - run.start).truncatingRemainder(dividingBy: length)
            return (1, centerBermEnvelope(at: u < 0 ? u + length : u, along: length))
        }
        let span = run.end - run.start
        let lead = min(bermLead, span / 10)
        var felt = (strength: 0.0, center: 0.0)
        for u in [s - length, s, s + length] where u >= run.start - lead && u <= run.end + lead {
            let strength = smoothstep(run.start - lead, run.start, u) * (1 - smoothstep(run.end, run.end + lead, u))
            let center = u >= run.start && u <= run.end ? centerBermEnvelope(at: u - run.start, along: span) : 0
            felt.strength = max(felt.strength, strength)
            felt.center = max(felt.center, center)
        }
        return felt
    }

    /// How far a rail's handles move it at `s`: the handle behind and the
    /// handle ahead, each easing out over its own reach or the gap between
    /// them, whichever is shorter -- so close handles blend into one line
    /// and far ones each leave a bump. `marks` is sorted, in laid units.
    typealias Mark = (at: Double, offset: Double, reach: Double)

    static func railShape(_ marks: [Mark], at s: Double, length: Double) -> Double {
        guard let first = marks.first, let last = marks.last else { return 0 }
        let ahead = marks.first { $0.at >= s } ?? (first.at + length, first.offset, first.reach)
        let behind = marks.last { $0.at < s } ?? (last.at - length, last.offset, last.reach)
        let gap = ahead.at - behind.at
        guard gap > 1e-9 else { return ahead.offset }
        return behind.offset * (1 - smoothstep(0, min(gap, behind.reach), s - behind.at))
            + ahead.offset * (1 - smoothstep(0, min(gap, ahead.reach), ahead.at - s))
    }

    /// A rail's pull eased so the rail leans no steeper than `handleLean`,
    /// only ever giving pull back: a push comes in, a pull lets out. Two
    /// handles set close together with far-apart pulls meet part way.
    static func leaningAtMost(_ pull: [Double], segments: [Double]) -> [Double] {
        guard pull.contains(where: { $0 != 0 }) else { return pull }
        var out = pull.map { max(0, $0) }
        ease(&out, segments: segments, slope: handleLean)
        // A pull eases out from where the push ends, not from zero, so the
        // rail leans no steeper where one turns into the other.
        var inward = zip(pull, out).map { $1 > 0 ? -$1 : max(0, -$0) }
        ease(&inward, segments: segments, slope: handleLean)
        return zip(out, inward).map { $0 - max(0, $1) }
    }

    /// Where on the lap a spot sits, in arc length. Nil for a piece the
    /// track does not have.
    public func arcLength(of spot: TrackBlueprint.Spot) -> Double? {
        guard pieceSpans.indices.contains(spot.piece) else { return nil }
        let span = pieceSpans[spot.piece]
        return span.lowerBound + (span.upperBound - span.lowerBound) * min(1, max(0, spot.along))
    }

    /// The spot at an arc length round the lap.
    public func spot(atArcLength arcLength: Double) -> TrackBlueprint.Spot {
        let wrapped = arcLength.truncatingRemainder(dividingBy: totalLength)
        let target = wrapped < 0 ? wrapped + totalLength : wrapped
        let piece = pieceSpans.firstIndex { target >= $0.lowerBound && target < $0.upperBound } ?? max(0, pieceSpans.count - 1)
        guard pieceSpans.indices.contains(piece) else { return TrackBlueprint.Spot(piece: 0, along: 0) }
        let span = pieceSpans[piece]
        let length = span.upperBound - span.lowerBound
        return TrackBlueprint.Spot(piece: piece, along: length > 0 ? min(1, max(0, (target - span.lowerBound) / length)) : 0)
    }

    /// A rhythm's pockets in the order flown, as indices into `pockets`,
    /// with each one's arc length, unwrapped so they only climb.
    public func lapOrder(of rhythm: TrackBlueprint.Rhythm) -> [(pocket: Int, at: Double)] {
        var placed: [(pocket: Int, at: Double)] = rhythm.pockets.enumerated().compactMap { index, spot in
            arcLength(of: spot).map { (index, $0) }
        }
        guard placed.count >= 2 else { return placed }
        placed.sort { $0.at < $1.at }
        var widest = (gap: placed[0].at + totalLength - placed[placed.count - 1].at, next: 0)
        for index in 1 ..< placed.count where placed[index].at - placed[index - 1].at > widest.gap {
            widest = (placed[index].at - placed[index - 1].at, index)
        }
        return Array(placed[widest.next...]) + placed[..<widest.next].map { ($0.pocket, $0.at + totalLength) }
    }

    /// The same rhythm with `count` pockets: new ones go after the last,
    /// spaced as the rest are; dropped ones come off the end.
    public func resizing(_ rhythm: TrackBlueprint.Rhythm, to count: Int) -> TrackBlueprint.Rhythm {
        let count = min(4, max(2, count))
        var copy = rhythm
        var order = lapOrder(of: rhythm)
        guard order.count >= 2 else { return copy }
        while order.count > count {
            copy.pockets.remove(at: order.removeLast().pocket)
            order = lapOrder(of: copy)
        }
        let spacing = (order[order.count - 1].at - order[0].at) / Double(order.count - 1)
        var last = order[order.count - 1].at
        while copy.pockets.count < count {
            last += max(0.2, spacing)
            copy.pockets.append(spot(atArcLength: last))
        }
        return copy
    }

    /// Arc length a tooth's square face spans.
    public static let toothFace = 0.05
    /// Samples either side of the last known one that placement searches.
    public static let placementWindow = 32

    /// Validates whether a blueprint satisfies all mathematical constraints to form a closed loop.
    /// Returns nil if valid, or a descriptive message if invalid.
    public static func validate(blueprint: TrackBlueprint) -> String? {
        let pieces = blueprint.pieces
        guard pieces.count >= 3 else {
            return "Track needs at least 3 pieces"
        }
        let probe = Self.lay(pieces, flex: [0, 0])
        guard probe.flexDirections.count == 2 else {
            return "Needs exactly 2 flex straights to close (currently \(probe.flexDirections.count))"
        }
        let turns = (probe.heading / (2 * .pi)).rounded()
        let deg = (probe.heading * 180 / .pi).rounded()
        guard abs(probe.heading - turns * 2 * .pi) < 1e-4 else {
            return "Pieces must turn whole laps (currently \(Int(deg))°, needs \(Int(turns * 360))°)"
        }
        let first = probe.flexDirections[0]
        let second = probe.flexDirections[1]
        let determinant = first.x * second.y - first.y * second.x
        guard abs(determinant) > 0.2 else {
            return "Flex straights are too close to parallel"
        }
        let gap = -probe.end
        let a = (gap.x * second.y - gap.y * second.x) / determinant
        let b = (first.x * gap.y - first.y * gap.x) / determinant
        guard a > 0.05 && b > 0.05 else {
            return String(format: "Loop cannot close with positive lengths (flex A: %.2f, B: %.2f)", a, b)
        }
        return nil
    }

    /// Returns whether the blueprint can be solved into valid closed track geometry.
    public static func canSolve(blueprint: TrackBlueprint) -> Bool {
        validate(blueprint: blueprint) == nil
    }

    /// A piece of a track that will not close, laid where it falls.
    public struct SketchPiece: Sendable {
        public var points: [SIMD2<Double>]
        public var halfWidth: Double
        public var isFlex: Bool
    }

    /// A blueprint that will not close, laid end to end anyway so the
    /// builder can still show what is wrong with it. The flex straights take
    /// whatever lengths bring the end nearest the start, clamped to a sliver
    /// when the loop cannot close; the gap from `end` back to the origin is
    /// what is left to fix.
    public static func sketch(blueprint: TrackBlueprint) -> (pieces: [SketchPiece], end: SIMD2<Double>) {
        let pieces = blueprint.pieces
        let probe = lay(pieces, flex: Array(repeating: 0, count: pieces.count))
        var flex = Array(repeating: 1.0, count: probe.flexDirections.count)
        if probe.flexDirections.count == 2 {
            let first = probe.flexDirections[0]
            let second = probe.flexDirections[1]
            let determinant = first.x * second.y - first.y * second.x
            if abs(determinant) > 1e-3 {
                let gap = -probe.end
                let a = (gap.x * second.y - gap.y * second.x) / determinant
                let b = (first.x * gap.y - first.y * gap.x) / determinant
                flex = [min(8, max(0.15, a)), min(8, max(0.15, b))]
            }
        }
        let laid = lay(pieces, flex: flex)
        let sketched = pieces.indices.map { index -> SketchPiece in
            let from = laid.pieceStarts[index]
            let to = index + 1 < pieces.count ? laid.pieceStarts[index + 1] : laid.points.count
            let tail = index + 1 < pieces.count ? laid.points[to] : laid.end
            var isFlex = false
            if case .flex = pieces[index].shape { isFlex = true }
            return SketchPiece(points: Array(laid.points[from ..< to]) + [tail], halfWidth: pieces[index].halfWidth, isFlex: isFlex)
        }
        return (sketched, laid.end)
    }

    public init(blueprint: TrackBlueprint) {
        let pieces = blueprint.pieces
        let probe = Self.lay(pieces, flex: [0, 0])
        precondition(probe.flexDirections.count == 2, "\(blueprint.id): needs exactly two flex straights")
        // Whole turns only, so the start line carries no kink. One lap left is
        // a plain circuit; a figure eight turns none, a loop-back turns two.
        let turns = (probe.heading / (2 * .pi)).rounded()
        precondition(abs(probe.heading - turns * 2 * .pi) < 1e-6, "\(blueprint.id): pieces must turn whole laps")
        let first = probe.flexDirections[0]
        let second = probe.flexDirections[1]
        let determinant = first.x * second.y - first.y * second.x
        precondition(abs(determinant) > 0.2, "\(blueprint.id): flex straights must not be parallel")
        let gap = -probe.end
        let a = (gap.x * second.y - gap.y * second.x) / determinant
        let b = (first.x * gap.y - first.y * gap.x) / determinant
        precondition(a > 0.05 && b > 0.05, "\(blueprint.id): loop cannot close (flex \(a), \(b))")
        let laid = Self.lay(pieces, flex: [a, b])

        // Catmull-Rom through the control points, wrapped, so the start line
        // carries no kink.
        let controls = laid.points
        let controlCount = controls.count
        var points: [SIMD2<Double>] = []
        points.reserveCapacity(controlCount * Self.samplesPerSegment)
        for index in 0 ..< controlCount {
            let p0 = controls[(index - 1 + controlCount) % controlCount]
            let p1 = controls[index]
            let p2 = controls[(index + 1) % controlCount]
            let p3 = controls[(index + 2) % controlCount]
            for step in 0 ..< Self.samplesPerSegment {
                let t = Double(step) / Double(Self.samplesPerSegment)
                let t2 = t * t
                let t3 = t2 * t
                let c0: SIMD2<Double> = p1 * 2
                let c1: SIMD2<Double> = (p2 - p0) * t
                let c2: SIMD2<Double> = (p0 * 2 - p1 * 5 + p2 * 4 - p3) * t2
                let c3: SIMD2<Double> = (p1 * 3 - p2 * 3 + p3 - p0) * t3
                points.append((c0 + c1 + c2 + c3) * 0.5)
            }
        }

        let count = points.count
        var samples: [Sample] = []
        var segments: [Double] = []
        samples.reserveCapacity(count)
        segments.reserveCapacity(count)
        var running = 0.0
        for index in 0 ..< count {
            let previous = points[(index - 1 + count) % count]
            let next = points[(index + 1) % count]
            var tangent = next - previous
            let length = simd_length(tangent)
            tangent = length > 1e-9 ? tangent / length : SIMD2(1, 0)
            samples.append(Sample(
                point: points[index],
                tangent: tangent,
                normal: SIMD2(-tangent.y, tangent.x),
                arcLength: running
            ))
            let segment = simd_distance(points[index], next)
            segments.append(segment)
            running += segment
        }

        var keys: [(at: Double, width: Double)] = []
        for (index, piece) in pieces.enumerated() {
            let bounds = laid.bounds[index]
            let ease = min(Self.widthEase / 2, (bounds.end - bounds.start) / 2)
            keys.append((bounds.start + ease, piece.halfWidth))
            let tapers: Bool
            if case .hairpin = piece.shape { tapers = false } else { tapers = true }
            keys.append((bounds.end - ease, tapers ? piece.endHalfWidth ?? piece.halfWidth : piece.halfWidth))
        }
        // Handles and painted berms, in laid units round the lap.
        func laidArc(_ spot: TrackBlueprint.Spot) -> Double? {
            guard laid.bounds.indices.contains(spot.piece) else { return nil }
            let bounds = laid.bounds[spot.piece]
            return bounds.start + (bounds.end - bounds.start) * min(1, max(0, spot.along))
        }
        // Rhythm sections lay their own handles and berms on top of the
        // pilot's: a pocket on its rail, and with a chicane the other rail
        // pulled in opposite it.
        let rhythm = Self.layRhythms(blueprint.rhythms, arc: laidArc, length: laid.length) { Self.baseWidth(at: $0, keys: keys, length: laid.length) }
        let allHandles = blueprint.handles + rhythm.handles
        let marks = RailSide.allCases.map { side in
            (allHandles
                .filter { $0.side == side }
                .compactMap { handle in
                    laidArc(handle.at).map { (at: $0, offset: handle.offset, reach: Self.handleReach(for: handle.offset, asked: handle.reach)) }
                }
                + rhythm.chicanes.filter { $0.side == side }.map { (at: $0.at, offset: $0.offset, reach: $0.reach) })
                .sorted { $0.at < $1.at }
        }
        let stretches = Self.bermRuns(blueprint.migratingPieceBerms().berms, arc: laidArc, length: laid.length, adding: rhythm.berms)
        // Painted inside berms hold like a rail berm does, easing in over
        // `bermLead`; a track without any painted takes the drawn ones.
        // Slopes ease in like berms, each on its own: where two overlap,
        // the stronger pulls.
        func sample(atLaidArc s: Double) -> Int {
            var target = s / laid.length * running
            target = target.truncatingRemainder(dividingBy: running)
            if target < 0 { target += running }
            return samples.firstIndex { $0.arcLength >= target } ?? 0
        }
        let slopeRuns = blueprint.slopes.map { stretch -> (runs: [BermRun], radians: Double, world: SIMD2<Double>?) in
            let radians = stretch.pullAngle * .pi / 180
            var world: SIMD2<Double>?
            if stretch.fixed == true, let from = laidArc(stretch.from), var to = laidArc(stretch.to) {
                if to <= from { to += laid.length }
                let middle = samples[sample(atLaidArc: from + (to - from) / 2)]
                world = middle.normal * sin(radians) + middle.tangent * cos(radians)
            }
            return (runs: Self.bermRuns([stretch], arc: laidArc, length: laid.length), radians: radians, world: world)
        }
        let insideRuns = blueprint.insideBerms.map { Self.bermRuns($0.map { TrackBlueprint.BermStretch(side: .left, from: $0.from, to: $0.to, depth: 1) }, arc: laidArc, length: laid.length) }
        // What each rail's handles ask for, and what they get to lean.
        let asked = marks.map { marks in
            samples.map { Self.railShape(marks, at: $0.arcLength / running * laid.length, length: laid.length) }
        }
        let pulled = asked.map { Self.leaningAtMost($0, segments: segments) }
        // Where a chicane pulls a rail, it may come in past `pinchFloor`.
        let floors = RailSide.allCases.map { side in
            let chicanes = rhythm.chicanes.filter { $0.side == side }.map { (at: $0.at, offset: $0.offset, reach: $0.reach) }.sorted { $0.at < $1.at }
            return samples.map { sample in
                Self.railShape(chicanes, at: sample.arcLength / running * laid.length, length: laid.length) < -1e-6 ? Self.chicaneFloor : Self.pinchFloor
            }
        }

        var left: [Double] = []
        var right: [Double] = []
        // The rails without any handle at all: a fix never takes back more
        // than a handle gave.
        var naturalLeft: [Double] = []
        var naturalRight: [Double] = []
        var bermLeft = Array(repeating: 0.0, count: count)
        var bermRight = bermLeft
        var centerBerm = bermLeft
        var slopeAcross = bermLeft
        var slopeAlong = bermLeft
        var slopeFelt = bermLeft
        // Across the road, -1...1, for drawn lines; widths are known later.
        var centerAcross = bermLeft
        let lines = blueprint.insideLines.compactMap { Self.layLine($0, arc: laidArc, length: laid.length) }
        var paintedLane = bermLeft
        var lineStrength = lines.map { _ in bermLeft }
        var lineAcross = lineStrength
        left.reserveCapacity(count)
        right.reserveCapacity(count)
        for (index, sample) in samples.enumerated() {
            let s = sample.arcLength / running * laid.length
            let base = Self.baseWidth(at: s, keys: keys, length: laid.length)
            var inLeft = 0.0
            var inRight = 0.0
            if let slot = laid.bounds.firstIndex(where: { s >= $0.start && s < $0.end }),
               let warble = pieces[slot].warble {
                let bounds = laid.bounds[slot]
                if case .berm = warble {
                    // Read as a painted stretch, below.
                } else {
                    (inLeft, inRight) = Self.kick(warble, at: s - bounds.start, along: bounds.end - bounds.start)
                }
            }
            let shapedLeft = pulled[RailSide.left.rawValue][index]
            let shapedRight = pulled[RailSide.right.rawValue][index]
            left.append(max(floors[RailSide.left.rawValue][index], base + shapedLeft - inLeft))
            right.append(max(floors[RailSide.right.rawValue][index], base + shapedRight - inRight))
            naturalLeft.append(max(Self.pinchFloor, base - inLeft))
            naturalRight.append(max(Self.pinchFloor, base - inRight))
            for run in stretches {
                let felt = Self.bermRun(run, at: s, length: laid.length)
                if run.side == .left {
                    bermLeft[index] = max(bermLeft[index], felt.strength)
                } else {
                    bermRight[index] = max(bermRight[index], felt.strength)
                }
                if insideRuns == nil {
                    centerBerm[index] = max(centerBerm[index], felt.center)
                    paintedLane[index] = centerBerm[index]
                }
            }
            for slope in slopeRuns {
                for run in slope.runs {
                    let felt = Self.bermRun(run, at: s, length: laid.length).strength * min(TrackBlueprint.slopeMaxDepth, run.depth)
                    guard felt > slopeFelt[index] else { continue }
                    slopeFelt[index] = felt
                    if let world = slope.world {
                        slopeAcross[index] = felt * simd_dot(world, samples[index].normal)
                        slopeAlong[index] = felt * simd_dot(world, samples[index].tangent)
                    } else {
                        slopeAcross[index] = felt * sin(slope.radians)
                        slopeAlong[index] = felt * cos(slope.radians)
                    }
                }
            }
            for run in insideRuns ?? [] {
                centerBerm[index] = max(centerBerm[index], Self.bermRun(run, at: s, length: laid.length).strength)
                paintedLane[index] = centerBerm[index]
            }
            for (number, line) in lines.enumerated() {
                guard let felt = Self.lineHold(line, at: s, length: laid.length) else { continue }
                lineStrength[number][index] = felt.strength
                lineAcross[number][index] = felt.across
                guard felt.strength >= centerBerm[index] else { continue }
                centerBerm[index] = felt.strength
                centerAcross[index] = felt.across
            }
        }

        var curvature = Array(repeating: 0.0, count: count)
        for index in 0 ..< count {
            var ahead = index
            var walked = 0.0
            while walked < 0.06 {
                walked += segments[ahead]
                ahead = (ahead + 1) % count
            }
            let a = samples[index].tangent
            let b = samples[ahead].tangent
            curvature[index] = atan2(a.x * b.y - a.y * b.x, simd_dot(a, b)) / max(walked, 1e-9)
        }
        let unpinchedLeft = left
        let unpinchedRight = right
        Self.pinchInsideWalls(left: &left, right: &right, samples: samples, segments: segments)
        var inHairpin = Array(repeating: false, count: count)
        var hairpinTurns = Array(repeating: 0, count: count)
        Self.squareHairpins(laid.hairpins, left: &left, right: &right, unpinchedLeft: unpinchedLeft, unpinchedRight: unpinchedRight, samples: samples, running: running, length: laid.length, inHairpin: &inHairpin, turns: &hairpinTurns)

        // Each run of raised pieces ramps up over its first stretch and back
        // down over its last, wrapping past the line.
        var height = Array(repeating: 0.0, count: count)
        let raised = pieces.map(\.raised)
        if !raised.contains(false) {
            height = Array(repeating: 1.0, count: count)
        } else if raised.contains(true) {
            let n = pieces.count
            for first in 0 ..< n where raised[first] && !raised[(first - 1 + n) % n] {
                var last = first
                while raised[(last + 1) % n] { last += 1 }
                let start = laid.bounds[first].start
                let end = laid.bounds[last % n].end + (last >= n ? laid.length : 0)
                let ramp = min(Self.rampLength, (end - start) / 2)
                for index in 0 ..< count {
                    let s = samples[index].arcLength / running * laid.length
                    for u in [s, s + laid.length] where u >= start && u <= end {
                        let up = Self.smoothstep(start, start + ramp, u) * (1 - Self.smoothstep(end - ramp, end, u))
                        height[index] = max(height[index], up)
                    }
                }
            }
        }

        var heldLeft = Array(repeating: 0.0, count: count)
        var heldRight = heldLeft
        if !allHandles.isEmpty || !rhythm.chicanes.isEmpty {
            let unpinchedLeft = naturalLeft
            let unpinchedRight = naturalRight
            Self.pinchInsideWalls(left: &naturalLeft, right: &naturalRight, samples: samples, segments: segments)
            Self.squareHairpins(laid.hairpins, left: &naturalLeft, right: &naturalRight, unpinchedLeft: unpinchedLeft, unpinchedRight: unpinchedRight, samples: samples, running: running, length: laid.length, inHairpin: &inHairpin, turns: &hairpinTurns)
            Self.clearRails(
                left: &left, right: &right,
                naturalLeft: naturalLeft, naturalRight: naturalRight,
                samples: samples, segments: segments, height: height, length: running
            )
            // What each rail's handles asked for, less how far it moved.
            for index in 0 ..< count {
                heldLeft[index] = asked[RailSide.left.rawValue][index] - (left[index] - naturalLeft[index])
                heldRight[index] = asked[RailSide.right.rawValue][index] - (right[index] - naturalRight[index])
            }
        }


        id = blueprint.id
        name = blueprint.name
        blurb = blueprint.blurb
        self.blueprint = blueprint
        self.samples = samples
        segmentLength = segments
        totalLength = running
        leftWidth = left
        rightWidth = right
        self.curvature = curvature
        self.inHairpin = inHairpin
        self.height = height
        // A hairpin's outside wall is one wide berm: it carries the ship round
        // without driving it (`TrackEngine.strike` drops the berm's drive there).
        for index in 0 ..< count where hairpinTurns[index] != 0 {
            if hairpinTurns[index] > 0 { bermRight[index] = 1 } else { bermLeft[index] = 1 }
        }
        self.bermLeft = bermLeft
        self.bermRight = bermRight
        self.centerBerm = centerBerm
        slope = slopeAcross
        self.slopeAlong = slopeAlong
        self.heldLeft = heldLeft
        self.heldRight = heldRight
        rhythmHandles = rhythm.handles
        let scale = running / laid.length
        pieceSpans = laid.bounds.map { ($0.start * scale) ... ($0.end * scale) }
        func sample(atLaid s: Double) -> Int {
            var target = (s * scale).truncatingRemainder(dividingBy: running)
            if target < 0 { target += running }
            return samples.firstIndex { $0.arcLength >= target } ?? 0
        }
        rhythmPockets = rhythm.pockets.map {
            RhythmPocket(rhythm: $0.rhythm, pocket: $0.pocket, side: $0.side, sampleIndex: sample(atLaid: $0.at))
        }
        func offsets(_ across: [Double]) -> [Double] {
            (0 ..< count).map { across[$0] * (across[$0] >= 0 ? left[$0] : right[$0]) }
        }
        centerOffset = offsets(centerAcross)
        insideLanes = [InsideLane(strength: paintedLane, offset: Array(repeating: 0, count: count))]
            + zip(lineStrength, lineAcross).map { InsideLane(strength: $0, offset: offsets($1)) }

        // Each pocket but the last throws toward the next, from where its
        // berm starts to just past where it ends -- off the lip, at the
        // steepest pitch its rail climbs back out of the pocket, so a deeper
        // or sharper pocket throws steeper, like the lip of a jump.
        var toss = [Toss?](repeating: nil, count: count)
        for (from, to) in zip(rhythm.pockets, rhythm.pockets.dropFirst()) where from.rhythm == to.rhythm {
            let strength = blueprint.rhythms[from.rhythm].toss
            guard strength > 0 else { continue }
            let half = max(0.05, blueprint.rhythms[from.rhythm].width / 2)
            let rail = from.side == .left ? left : right
            var pitch = 0.0
            var index = sample(atLaid: from.at)
            let lip = sample(atLaid: from.at + half + Self.bermLead)
            while index != lip {
                let next = (index + 1) % count
                var run = samples[next].arcLength - samples[index].arcLength
                if run <= 0 { run += running }
                pitch = max(pitch, atan2(rail[index] - rail[next], run))
                index = next
            }
            let landing = sample(atLaid: to.at)
            for index in 0 ..< count {
                let s = samples[index].arcLength / scale
                for u in [s - laid.length, s, s + laid.length] where u >= from.at - half && u <= from.at + half + Self.bermLead {
                    toss[index] = Toss(side: from.side, landing: landing, landingSide: to.side, strength: min(1, strength), pitch: min(Self.maxTossPitch, pitch))
                }
            }
        }
        self.toss = toss

        var blocks: [Block] = []
        for (number, island) in blueprint.islands.enumerated() {
            guard let at = laidArc(island.at) else { continue }
            let radius = max(0.02, island.width / 2)
            let spine = max(0, island.length / 2 - radius)
            let middle = sample(atLaid: at)
            var points: [SIMD2<Double>] = []
            let steps = max(1, Int((2 * spine * scale / 0.04).rounded(.up)))
            for step in 0 ... (spine > 0 ? steps : 0) {
                let u = spine > 0 ? at - spine + 2 * spine * Double(step) / Double(steps) : at
                let index = sample(atLaid: u)
                let across = max(-1, min(1, island.across))
                let width = across >= 0 ? left[index] : right[index]
                points.append(samples[index].point + samples[index].normal * across * width)
            }
            blocks.append(Block(
                spine: points,
                radius: radius,
                sampleIndex: middle,
                reach: spine * scale + radius,
                offset: max(-1, min(1, island.across)) * (island.across >= 0 ? left[middle] : right[middle]),
                raised: height[middle] >= 0.5,
                island: number
            ))
        }
        self.blocks = blocks
        var fields: [PadField] = []
        for pad in blueprint.pads {
            guard let at = laidArc(pad.at) else { continue }
            let half = max(0.02, pad.length / 2)
            let edge = min(half * 0.5, 0.12)
            let weights = samples.map { sample -> Double in
                var gap = abs(sample.arcLength / running * laid.length - at)
                gap = min(gap, laid.length - gap)
                return Self.smoothstep(0, edge, half - gap)
            }
            let centre = weights.indices.max { weights[$0] < weights[$1] } ?? 0
            let radians = pad.angle * .pi / 180
            fields.append(PadField(
                weights: weights,
                centre: centre,
                across: max(-1, min(1, pad.across)),
                half: max(0.05, min(1, pad.width / 2)),
                radians: radians,
                depth: pad.depth,
                world: pad.fixed == true ? samples[centre].normal * sin(radians) + samples[centre].tangent * cos(radians) : nil
            ))
        }
        pads = fields
        autoScenery = Scenery.generated(for: self)
    }

    /// A rhythm as laid: pocket handles and berms, and any chicane pulls,
    /// in laid units. Each rhythm's pockets go in lap order, starting after
    /// the widest gap between them, so one that straddles the line still
    /// reads front to back and its sides alternate the way it is flown.
    struct LaidRhythm {
        struct Pocket {
            var rhythm: Int
            var pocket: Int
            var side: RailSide
            var at: Double
        }
        var handles: [TrackBlueprint.RailHandle] = []
        var chicanes: [(side: RailSide, at: Double, offset: Double, reach: Double)] = []
        var berms: [BermRun] = []
        var pockets: [Pocket] = []
    }

    static func layRhythms(_ rhythms: [TrackBlueprint.Rhythm], arc: (TrackBlueprint.Spot) -> Double?, length: Double, width: (Double) -> Double) -> LaidRhythm {
        var laid = LaidRhythm()
        guard length > 0 else { return laid }
        for (number, rhythm) in rhythms.enumerated() {
            var placed: [(pocket: Int, at: Double)] = rhythm.pockets.enumerated().compactMap { index, spot in
                arc(spot).map { (index, $0) }
            }
            guard placed.count >= 2 else { continue }
            placed.sort { $0.at < $1.at }
            // Start after the widest gap, round the line if need be.
            var widest = (gap: placed[0].at + length - placed[placed.count - 1].at, next: 0)
            for index in 1 ..< placed.count where placed[index].at - placed[index - 1].at > widest.gap {
                widest = (placed[index].at - placed[index - 1].at, index)
            }
            let ordered = placed[widest.next...] + placed[..<widest.next].map { ($0.pocket, $0.at + length) }
            let half = max(0.05, rhythm.width / 2)
            for (order, pocket) in ordered.enumerated() {
                let side = rhythm.side(ofPocket: order)
                let other: RailSide = side == .left ? .right : .left
                let spot = rhythm.pockets[pocket.pocket]
                laid.handles.append(TrackBlueprint.RailHandle(side: side, at: spot, offset: rhythm.depth, reach: half))
                laid.pockets.append(.init(rhythm: number, pocket: pocket.pocket, side: side, at: pocket.at))
                if rhythm.bermed {
                    laid.berms.append(BermRun(side: side, start: pocket.at - half, end: pocket.at + half, depth: bermDepth))
                }
                if rhythm.chicane > 0 {
                    // A share of the way from the rail's own line to `chicaneFloor`.
                    let at = pocket.at.truncatingRemainder(dividingBy: length)
                    let pull = min(1, rhythm.chicane) * max(0, width(at) - chicaneFloor)
                    laid.chicanes.append((other, at, -pull, handleReach(for: pull, asked: half)))
                }
            }
        }
        return laid
    }

    static let bermDepth = TrackBlueprint.bermDepth

    /// A drawn line in laid units: points in the order flown, each a
    /// place along the lap and across the road. Points that double back
    /// against the stroke are dropped, so the line runs one way.
    struct LaidLine {
        var points: [(at: Double, across: Double)]
    }

    static func layLine(_ line: TrackBlueprint.InsideLine, arc: (TrackBlueprint.Spot) -> Double?, length: Double) -> LaidLine? {
        var points: [(at: Double, across: Double)] = line.points.compactMap { point in
            arc(point.at).map { ($0, max(-1, min(1, point.across))) }
        }
        guard points.count >= 2, length > 0 else { return nil }
        // Unwrap round the lap, each step the short way.
        for index in 1 ..< points.count {
            var step = (points[index].at - points[index - 1].at).truncatingRemainder(dividingBy: length)
            if step > length / 2 { step -= length }
            if step < -length / 2 { step += length }
            points[index].at = points[index - 1].at + step
        }
        // Drawn against the run, it reads the other way round.
        if points[points.count - 1].at < points[0].at { points.reverse() }
        var kept = [points[0]]
        for point in points.dropFirst() where point.at > kept[kept.count - 1].at + 1e-6 {
            kept.append(point)
        }
        guard kept.count >= 2, kept[kept.count - 1].at - kept[0].at > 0.05 else { return nil }
        return LaidLine(points: smoothed(kept))
    }

    /// Spacing a drawn line is resampled at before it is smoothed.
    static let lineStep = 0.04
    /// How far either way each smoothing pass averages a drawn line.
    static let lineSmoothing = 0.3

    /// A drawn line however shakily drawn, as a smooth one: resampled evenly
    /// along the lap, then averaged three times over `lineSmoothing` either
    /// way, the window shrinking to nothing at the ends so they stay where
    /// they were drawn.
    static func smoothed(_ points: [(at: Double, across: Double)]) -> [(at: Double, across: Double)] {
        guard let first = points.first, let last = points.last else { return points }
        let steps = max(2, Int(((last.at - first.at) / lineStep).rounded(.up)))
        var next = 1
        var across = (0 ... steps).map { step -> Double in
            let at = first.at + (last.at - first.at) * Double(step) / Double(steps)
            while next < points.count - 1, points[next].at < at { next += 1 }
            let a = points[next - 1], b = points[next]
            let t = max(0, min(1, (at - a.at) / max(b.at - a.at, 1e-9)))
            return a.across + (b.across - a.across) * t
        }
        let reach = max(1, Int((lineSmoothing / ((last.at - first.at) / Double(steps))).rounded()))
        for _ in 0 ..< 3 {
            var sums = [0.0]
            for value in across { sums.append(sums[sums.count - 1] + value) }
            across = across.indices.map { index in
                let r = min(reach, index, across.count - 1 - index)
                return (sums[index + r + 1] - sums[index - r]) / Double(2 * r + 1)
            }
        }
        return across.enumerated().map { step, value in
            (first.at + (last.at - first.at) * Double(step) / Double(steps), value)
        }
    }

    /// A drawn line at `s`: how hard it holds (easing in and out over
    /// `bermLead` past its ends, like a berm) and where it runs across.
    static func lineHold(_ line: LaidLine, at s: Double, length: Double) -> (strength: Double, across: Double)? {
        guard let first = line.points.first, let last = line.points.last else { return nil }
        let lead = min(bermLead, (last.at - first.at) / 10)
        for u in [s - length, s, s + length] where u >= first.at - lead && u <= last.at + lead {
            let strength = smoothstep(first.at - lead, first.at, u) * (1 - smoothstep(last.at, last.at + lead, u))
            guard strength > 0 else { continue }
            if u <= first.at { return (strength, first.across) }
            if u >= last.at { return (strength, last.across) }
            let next = line.points.firstIndex { $0.at >= u } ?? line.points.count - 1
            let a = line.points[next - 1], b = line.points[next]
            let t = (u - a.at) / max(b.at - a.at, 1e-9)
            return (strength, a.across + (b.across - a.across) * t)
        }
        return nil
    }

    /// Share of a corner's radius the inside wall may use, bend included.
    /// Past 1 the wall runs backwards and folds; 0.8 keeps it well clear.
    public static let pinchShare = 0.8
    /// How steeply a pinch closes in and opens out: width per unit along.
    public static let pinchSlope = 0.6
    /// A pinch never squeezes a lane thinner than this, rail to centre.
    public static let pinchFloor = 0.06
    /// How close a full chicane pulls its rail to the centreline: under a
    /// ship's radius, so no ship threads the middle between two pockets.
    public static let chicaneFloor = 0.02

    /// A corner tighter than the lane is wide would fold its inside wall back
    /// on itself. Instead the inside wall hugs in at the apex, the way a real
    /// hairpin narrows, and the outside wall keeps its line. The cap eases in
    /// and out along the track so the pinched wall carries no kink.
    static func pinchInsideWalls(
        left: inout [Double],
        right: inout [Double],
        samples: [Sample],
        segments: [Double]
    ) {
        let count = samples.count
        guard count > 2 else { return }
        // Local bend per segment, signed, positive left.
        var bend = Array(repeating: 0.0, count: count)
        for index in 0 ..< count {
            let a = samples[index].tangent
            let b = samples[(index + 1) % count].tangent
            bend[index] = atan2(a.x * b.y - a.y * b.x, simd_dot(a, b)) / max(segments[index], 1e-9)
        }
        // Worst bend within a short window, so a spline wobble can't slip past.
        let window = 3
        var capLeft = Array(repeating: Double.infinity, count: count)
        var capRight = Array(repeating: Double.infinity, count: count)
        for index in 0 ..< count {
            var leftBend = 0.0
            var rightBend = 0.0
            for offset in -window ... window {
                let k = bend[(index + offset + count) % count]
                leftBend = max(leftBend, k)
                rightBend = max(rightBend, -k)
            }
            if leftBend > 1e-9 { capLeft[index] = max(pinchFloor, pinchShare / leftBend - bendCap) }
            if rightBend > 1e-9 { capRight[index] = max(pinchFloor, pinchShare / rightBend - bendCap) }
        }
        ease(&capLeft, segments: segments)
        ease(&capRight, segments: segments)
        for index in 0 ..< count {
            left[index] = min(left[index], capLeft[index])
            right[index] = min(right[index], capRight[index])
        }
    }

    /// A rail a handle pushed out far enough to meet another stretch of the
    /// lap stops short of it, leaving `railClearance` and room for both to
    /// bend. Only the push is taken back, shared between the two walls by how
    /// far each was pushed -- never the track's own width -- and the stop
    /// eases in along the rail like a pinch, so it carries no kink.
    static func clearRails(
        left: inout [Double],
        right: inout [Double],
        naturalLeft: [Double],
        naturalRight: [Double],
        samples: [Sample],
        segments: [Double],
        height: [Double],
        length: Double
    ) {
        let count = samples.count
        let pushLeft = (0 ..< count).map { max(0, left[$0] - naturalLeft[$0]) }
        let pushRight = (0 ..< count).map { max(0, right[$0] - naturalRight[$0]) }
        let pushed = (0 ..< count).filter { pushLeft[$0] > 0 || pushRight[$0] > 0 }
        guard !pushed.isEmpty else { return }
        let room = railClearance + 2 * bendCap
        let widest = max(left.max() ?? 0, right.max() ?? 0)
        var capLeft = Array(repeating: Double.infinity, count: count)
        var capRight = capLeft
        func cap(_ index: Int, left isLeft: Bool, to width: Double) {
            if isLeft { capLeft[index] = min(capLeft[index], width) } else { capRight[index] = min(capRight[index], width) }
        }
        for i in pushed {
            let reach = max(left[i], right[i]) + widest + room
            for j in 0 ..< count where j != i {
                let gap = samples[j].point - samples[i].point
                let squared = simd_length_squared(gap)
                guard squared < reach * reach, squared > 1e-18 else { continue }
                let along = abs(samples[j].arcLength - samples[i].arcLength)
                guard min(along, length - along) > sameStretch else { continue }
                // A bridge deck over the road below is meant to cross it.
                guard abs(height[i] - height[j]) < 0.99 else { continue }
                let distance = squared.squareRoot()
                let toward = gap / distance
                // Each stretch reaches out only with the wall facing the
                // other, and only as far as that wall sticks out towards it.
                let a = simd_dot(toward, samples[i].normal)
                let b = -simd_dot(toward, samples[j].normal)
                let wallI = a >= 0 ? left[i] : right[i]
                let wallJ = b >= 0 ? left[j] : right[j]
                let pushI = a >= 0 ? pushLeft[i] : pushRight[i]
                let pushJ = b >= 0 ? pushLeft[j] : pushRight[j]
                let need = abs(a) * wallI + abs(b) * wallJ + room - distance
                let give = abs(a) * pushI + abs(b) * pushJ
                guard need > 0, give > 1e-12 else { continue }
                let share = min(1, need / give)
                if pushI > 0 { cap(i, left: a >= 0, to: wallI - share * pushI) }
                if pushJ > 0 { cap(j, left: b >= 0, to: wallJ - share * pushJ) }
            }
        }
        ease(&capLeft, segments: segments)
        ease(&capRight, segments: segments)
        for index in 0 ..< count {
            left[index] = min(left[index], max(capLeft[index], naturalLeft[index]))
            right[index] = min(right[index], max(capRight[index], naturalRight[index]))
        }
    }

    /// Limits how fast a cap may change along the loop, only ever lowering it.
    private static func ease(_ cap: inout [Double], segments: [Double], slope: Double = pinchSlope) {
        let count = cap.count
        for _ in 0 ..< 2 {
            for step in 1 ... count {
                let index = step % count
                let previous = (index - 1 + count) % count
                cap[index] = min(cap[index], cap[previous] + slope * segments[previous])
            }
            for step in stride(from: count - 1, through: 0, by: -1) {
                let next = (step + 1) % count
                cap[step] = min(cap[step], cap[next] + slope * segments[step])
            }
        }
    }

    /// The first sample at or past `arcLength`.
    public func sampleIndex(atArcLength arcLength: Double) -> Int {
        let wrapped = arcLength.truncatingRemainder(dividingBy: totalLength)
        let target = wrapped < 0 ? wrapped + totalLength : wrapped
        return samples.firstIndex { $0.arcLength >= target } ?? 0
    }

    // MARK: Width and rails

    public func halfWidth(_ side: RailSide, index: Int, deformation: RailDeformation? = nil) -> Double {
        let base = side == .left ? leftWidth[index] : rightWidth[index]
        return base + (deformation?.amount(side, at: index) ?? 0)
    }

    public func halfWidth(_ side: RailSide, at placement: Placement, deformation: RailDeformation? = nil) -> Double {
        let next = (placement.sampleIndex + 1) % samples.count
        return halfWidth(side, index: placement.sampleIndex, deformation: deformation) * (1 - placement.t)
            + halfWidth(side, index: next, deformation: deformation) * placement.t
    }

    /// The narrower of the two unbent rails at a sample.
    public func minimumHalfWidth(at index: Int) -> Double {
        min(leftWidth[index], rightWidth[index])
    }

    public var narrowestHalfWidth: Double { zip(leftWidth, rightWidth).map { min($0, $1) }.min() ?? 0 }
    public var widestHalfWidth: Double { zip(leftWidth, rightWidth).map { min($0, $1) }.max() ?? 0 }

    public func railPoint(_ side: RailSide, index: Int, deformation: RailDeformation? = nil) -> SIMD2<Double> {
        let sample = samples[index]
        return sample.point + sample.normal * (side.sign * halfWidth(side, index: index, deformation: deformation))
    }

    /// The rail on one side as a closed polyline.
    public func rail(_ side: RailSide, deformation: RailDeformation? = nil) -> [SIMD2<Double>] {
        samples.indices.map { railPoint(side, index: $0, deformation: deformation) }
    }

    /// Unit normal of the rail's own segment, pointing off the track. On a
    /// kicker or a dent this leans away from the centreline's normal, which
    /// is what throws a ship across the lane.
    public func railOutward(
        _ side: RailSide,
        at placement: Placement,
        deformation: RailDeformation? = nil
    ) -> SIMD2<Double> {
        let a = railPoint(side, index: placement.sampleIndex, deformation: deformation)
        let b = railPoint(side, index: (placement.sampleIndex + 1) % samples.count, deformation: deformation)
        let edge = b - a
        let length = simd_length(edge)
        guard length > 1e-9 else { return placement.normal * side.sign }
        let direction = edge / length
        return SIMD2(-direction.y, direction.x) * side.sign
    }

    // MARK: Placement

    /// Where a ship is relative to the track. `offset` is signed: positive is
    /// left of the direction of travel.
    public struct Placement: Equatable, Sendable {
        public var closest: SIMD2<Double>
        public var tangent: SIMD2<Double>
        public var normal: SIMD2<Double>
        public var offset: Double
        /// How far round the lap, 0 at the start line and 1 back at it.
        public var progress: Double
        /// The segment the ship is over: this sample to the next.
        public var sampleIndex: Int
        public var t: Double
    }

    /// Nearest point on the centreline. Given the sample the ship was over
    /// last tick, only the road either side of it is searched: where two
    /// stretches of track run close, a ship near the rail must not snap onto
    /// the neighbouring one and bank or lose a lap.
    ///
    /// A `window` narrower than `placementWindow` is for marches that move a
    /// sample or two a step (the beam's `clearRun`, cast by every bot every
    /// tick): it tests a handful of segments instead of 65, and widens to the
    /// standard window, then the whole track, the moment the hint is behind.
    public func placement(of position: SIMD2<Double>, near hint: Int? = nil, window: Int = TrackGeometry.placementWindow) -> Placement {
        let count = samples.count
        let window = max(1, min(window, Self.placementWindow))
        if let hint, count > window * 2 + 1 {
            let windowed = nearest(to: position, from: hint - window, through: hint + window)
            var drift = ((windowed.sampleIndex - hint) % count + count) % count
            if drift > count / 2 { drift -= count }
            if abs(drift) < window { return windowed }
            if window < Self.placementWindow { return placement(of: position, near: hint) }
            // Lost track of it: look everywhere, but never jump off a bridge
            // onto the road underneath, or up onto one from below.
            return nearest(to: position, from: 0, through: count - 1, level: hasBridges ? isRaised(hint) : nil)
        }
        return nearest(to: position, from: 0, through: count - 1)
    }

    func nearest(to position: SIMD2<Double>, from lower: Int, through upper: Int, level: Bool? = nil) -> Placement {
        let count = samples.count
        var bestIndex = 0
        var bestT = 0.0
        var bestClosest = samples[0].point
        var bestDistanceSquared = Double.greatestFiniteMagnitude
        for k in lower ... upper {
            let index = (k % count + count) % count
            if let level, isRaised(index) != level { continue }
            let start = samples[index].point
            let edge = samples[(index + 1) % count].point - start
            let lengthSquared = simd_length_squared(edge)
            var t = 0.0
            if lengthSquared > 1e-12 {
                t = min(1, max(0, simd_dot(position - start, edge) / lengthSquared))
            }
            let closest = start + edge * t
            let distanceSquared = simd_length_squared(position - closest)
            if distanceSquared < bestDistanceSquared {
                bestDistanceSquared = distanceSquared
                bestIndex = index
                bestT = t
                bestClosest = closest
            }
        }
        let start = samples[bestIndex]
        let end = samples[(bestIndex + 1) % count]
        var tangent = simd_mix(start.tangent, end.tangent, SIMD2(repeating: bestT))
        let tangentLength = simd_length(tangent)
        tangent = tangentLength > 1e-9 ? tangent / tangentLength : start.tangent
        let normal = SIMD2(-tangent.y, tangent.x)
        let arc = start.arcLength + segmentLength[bestIndex] * bestT
        return Placement(
            closest: bestClosest,
            tangent: tangent,
            normal: normal,
            offset: simd_dot(position - bestClosest, normal),
            progress: totalLength > 0 ? arc / totalLength : 0,
            sampleIndex: bestIndex,
            t: bestT
        )
    }

    /// The sample `distance` further round the lap, or back if negative.
    public func index(from start: Int, advancing distance: Double) -> Int {
        let count = samples.count
        var index = (start % count + count) % count
        var walked = 0.0
        if distance >= 0 {
            while walked + segmentLength[index] <= distance {
                walked += segmentLength[index]
                index = (index + 1) % count
            }
        } else {
            while walked < -distance {
                index = (index - 1 + count) % count
                walked += segmentLength[index]
            }
        }
        return index
    }

    // MARK: Grid

    public var startLine: (SIMD2<Double>, SIMD2<Double>) {
        (railPoint(.left, index: 0), railPoint(.right, index: 0))
    }

    /// Track units between one grid row and the next. Was 0.24, with only a
    /// 0.06 stagger, before the start lights.
    public static let gridRowSpacing = 0.34

    public struct GridSlot: Equatable, Sendable {
        public var position: SIMD2<Double>
        public var heading: Double
        public var sampleIndex: Int
    }

    /// Two abreast behind the line, front row first, the right-hand column
    /// staggered back half a row, like a kart or F1 grid: every ship has
    /// clear road off its nose, and a full field is strung out far enough
    /// that the back of the grid is not one long queue of tails to shoot at.
    public func gridSlot(_ slot: Int, shipRadius: Double) -> GridSlot {
        let row = slot / 2
        let column = slot % 2
        let back = 0.16 + Self.gridRowSpacing * Double(row) + (column == 1 ? Self.gridRowSpacing / 2 : 0)
        let index = index(from: 0, advancing: -back)
        let sample = samples[index]
        let room = max(0, minimumHalfWidth(at: index) - shipRadius - 0.012)
        let lateral = (column == 0 ? 1.0 : -1.0) * min(room, 0.09)
        return GridSlot(
            position: sample.point + sample.normal * lateral,
            heading: atan2(sample.tangent.y, sample.tangent.x),
            sampleIndex: index
        )
    }

    // MARK: Building

    private struct Laid {
        var points: [SIMD2<Double>] = []
        var bounds: [(start: Double, end: Double)] = []
        var end = SIMD2<Double>(0, 0)
        var heading = 0.0
        var flexDirections: [SIMD2<Double>] = []
        var length = 0.0
        /// Where each piece's points begin in `points`.
        var pieceStarts: [Int] = []
        var hairpins: [Hairpin] = []
    }

    /// A hairpin as laid: the tip of its dividing wall, the way in, which
    /// way it turns, and how far the box's walls stand from the tip.
    struct Hairpin {
        var start: Double
        var end: Double
        var tip: SIMD2<Double>
        /// Along the way in.
        var along: SIMD2<Double>
        /// From the tip out to the way in's centreline.
        var out: SIMD2<Double>
        /// Positive left.
        var turn: Double
        /// Tip to each outside wall: the centreline radius plus the lane.
        var reach: Double
    }

    /// Half the dividing wall's thickness: each lane's inside rail stands
    /// this far off the middle of the wall. Room for both sides to dent
    /// (`bendCap` each) without the wall going through itself.
    public static let hairpinGap = 0.06
    /// How far past each end of a hairpin its inside rail is kept unpinched,
    /// so the dividing wall runs straight into the tip.
    static let hairpinMargin = 0.6

    /// Rounds a hairpin off: the inside rail keeps its full width round the
    /// tip, so it wraps the wall's end, and the outside rail stays a full lane
    /// off the centreline, a smooth bowl the ship is swept round. `turns`
    /// records which way each hairpin sample bends (the outside is the other rail).
    static func squareHairpins(
        _ hairpins: [Hairpin],
        left: inout [Double],
        right: inout [Double],
        unpinchedLeft: [Double],
        unpinchedRight: [Double],
        samples: [Sample],
        running: Double,
        length: Double,
        inHairpin: inout [Bool],
        turns: inout [Int]
    ) {
        for pin in hairpins {
            for (index, sample) in samples.enumerated() {
                let s = sample.arcLength / running * length
                var gap = s - (pin.start + pin.end) / 2
                gap -= length * (gap / length).rounded()
                let half = (pin.end - pin.start) / 2
                guard abs(gap) <= half + hairpinMargin else { continue }
                if pin.turn > 0 { left[index] = unpinchedLeft[index] } else { right[index] = unpinchedRight[index] }
                guard abs(gap) <= half else { continue }
                inHairpin[index] = true
                turns[index] = pin.turn > 0 ? 1 : -1
                if pin.turn > 0 { right[index] = unpinchedRight[index] } else { left[index] = unpinchedLeft[index] }
            }
        }
    }

    private static func lay(_ pieces: [TrackBlueprint.Piece], flex: [Double]) -> Laid {
        var laid = Laid()
        var position = SIMD2<Double>(0, 0)
        var heading = 0.0
        var distance = 0.0
        for piece in pieces {
            let start = distance
            laid.pieceStarts.append(laid.points.count)
            switch piece.shape {
            case .straight, .flex:
                let direction = SIMD2(cos(heading), sin(heading))
                var length = 0.0
                if case let .straight(fixed) = piece.shape {
                    length = fixed
                } else {
                    let slot = laid.flexDirections.count
                    laid.flexDirections.append(direction)
                    length = slot < flex.count ? flex[slot] : 0
                }
                let cuts = max(1, Int((length / controlSpacing).rounded(.up)))
                for cut in 0 ..< cuts {
                    laid.points.append(position + direction * (length * Double(cut) / Double(cuts)))
                }
                position += direction * length
                distance += length
            case let .arc(radius, degrees):
                let sweep = degrees * .pi / 180
                let length = abs(sweep) * radius
                let turn: Double = sweep >= 0 ? 1 : -1
                let centre = position + SIMD2(-sin(heading), cos(heading)) * (radius * turn)
                let cuts = max(1, Int((length / controlSpacing).rounded(.up)))
                for cut in 0 ..< cuts {
                    let angle = heading + sweep * Double(cut) / Double(cuts)
                    laid.points.append(centre + SIMD2(sin(angle), -cos(angle)) * (radius * turn))
                }
                heading += sweep
                position = centre + SIMD2(sin(heading), -cos(heading)) * (radius * turn)
                distance += length
            case let .hairpin(left):
                let radius = piece.halfWidth + hairpinGap
                let turn: Double = left ? 1 : -1
                let sweep = Double.pi * turn
                let length = Double.pi * radius
                let along = SIMD2(cos(heading), sin(heading))
                let centre = position + SIMD2(-sin(heading), cos(heading)) * (radius * turn)
                let cuts = max(1, Int((length / controlSpacing).rounded(.up)))
                for cut in 0 ..< cuts {
                    let angle = heading + sweep * Double(cut) / Double(cuts)
                    laid.points.append(centre + SIMD2(sin(angle), -cos(angle)) * (radius * turn))
                }
                laid.hairpins.append(Hairpin(
                    start: start, end: start + length, tip: centre, along: along,
                    out: (position - centre) / radius, turn: turn, reach: radius + piece.halfWidth
                ))
                heading += sweep
                position = centre + SIMD2(sin(heading), -cos(heading)) * (radius * turn)
                distance += length
            }
            laid.bounds.append((start, distance))
        }
        laid.end = position
        laid.heading = heading
        laid.length = distance
        return laid
    }

    private static func baseWidth(at s: Double, keys: [(at: Double, width: Double)], length: Double) -> Double {
        let wrapped = s < keys[0].at ? s + length : s
        for index in keys.indices {
            let from = keys[index]
            let to: (at: Double, width: Double) = index + 1 < keys.count
                ? keys[index + 1]
                : (keys[0].at + length, keys[0].width)
            if wrapped >= from.at, wrapped <= to.at {
                return from.width + (to.width - from.width) * smoothstep(from.at, to.at, wrapped)
            }
        }
        return keys[0].width
    }

    static func smoothstep(_ edge0: Double, _ edge1: Double, _ x: Double) -> Double {
        guard edge1 > edge0 else { return x >= edge1 ? 1 : 0 }
        let t = min(1, max(0, (x - edge0) / (edge1 - edge0)))
        return t * t * (3 - 2 * t)
    }
}
