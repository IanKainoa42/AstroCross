import Foundation
import simd

// The track builder's editing logic, kept out of SwiftUI so it can be
// tested: which jump handle a touch takes hold of, the throw-aim maths,
// mirroring, duplicating, remixing, and the undo history.

// MARK: - Move vs aim

/// What a drag on a jump does in the builder. Moving a pin and aiming a
/// throw used to share one gesture, and the arrow's grab zone started on the
/// pin it leaves from, so a pin was nearly impossible to move once it had an
/// arrow. Each mode now owns its own handles.
public enum JumpHandleMode: String, CaseIterable, Codable, Sendable {
    /// Drag a pin along its rail. Arrows are drawn faint and cannot be grabbed.
    case move
    /// Drag the knob at an arrow's head to turn and stretch the throw. Pins
    /// are drawn faint and cannot be grabbed or removed.
    case aim
    /// Draw one stroke through the road and the pockets: the ride line.
    /// Pins and arrows are drawn faint and cannot be grabbed.
    case ride
}

/// A jump handle a touch can take hold of.
public enum JumpGrab: Equatable, Sendable {
    case pin(rhythm: Int, pocket: Int)
    case aim(rhythm: Int, link: Int)
}

public enum JumpGrabResolver {
    /// Pins are small dots on a rail: generous, but not so wide a drag meant
    /// for the map grabs one.
    public static let pinReach = 34.0
    /// The knob on an arrow's head.
    public static let knobReach = 36.0
    /// Along an arrow's shaft (measured off its launch end, which sits on the pin).
    public static let shaftReach = 18.0

    /// The handle under a touch in this mode, or nil to pan the map.
    /// `candidates` are every handle with its distance from the touch in
    /// points; an aim's distance should already be the nearer of its knob
    /// and shaft (see `aimDistance`).
    public static func resolve(mode: JumpHandleMode, candidates: [(grab: JumpGrab, distance: Double)]) -> JumpGrab? {
        var best: (grab: JumpGrab, distance: Double)?
        for candidate in candidates {
            switch (mode, candidate.grab) {
            case (.move, .pin):
                guard candidate.distance < pinReach else { continue }
            case (.aim, .aim):
                guard candidate.distance < knobReach else { continue }
            default:
                continue
            }
            if candidate.distance < (best?.distance ?? .infinity) { best = candidate }
        }
        return best?.grab
    }

    /// How far a touch is from an arrow, in points, for `resolve`. The
    /// launch end is left out: it sits on the pin, and grabbing it is what
    /// used to make "move" turn into "aim". Beyond `shaftReach` off the
    /// shaft only the knob counts.
    public static func aimDistance(touch: SIMD2<Double>, launch: SIMD2<Double>, tip: SIMD2<Double>) -> Double {
        let knob = simd_distance(touch, tip)
        let shaft = tip - launch
        let length = simd_length(shaft)
        guard length > 1 else { return knob }
        let t = simd_dot(touch - launch, shaft) / (length * length)
        // Only the outer 60% of the shaft: the inner part overlaps the pin.
        guard t >= 0.4, t <= 1 else { return knob }
        let off = simd_distance(touch, launch + shaft * t)
        guard off < shaftReach else { return knob }
        return min(knob, off)
    }
}

public extension TrackBlueprint.ThrowAim {
    /// The throw's heading for a finger at `fingerAngle` round the launch,
    /// when the road runs at `roadAngle` (both screen radians, y down, so a
    /// finger to the road's left is a smaller angle). Degrees in -180...180,
    /// positive toward the left rail.
    static func heading(roadAngle: Double, fingerAngle: Double) -> Double {
        var heading = (roadAngle - fingerAngle) * 180 / .pi
        heading = heading.truncatingRemainder(dividingBy: 360)
        if heading > 180 { heading -= 360 }
        if heading <= -180 { heading += 360 }
        return heading
    }

    /// How long the builder draws a throw's arrow, in track units.
    static func arrowLength(strength: Double) -> Double { 0.25 + 0.35 * strength }

    /// The strength whose arrow is `length` long: the inverse of
    /// `arrowLength`, so the knob stays under the finger that pulls it.
    static func strength(arrowLength length: Double) -> Double {
        min(1, max(0.12, (length - 0.25) / 0.35))
    }

    /// This aim turned and pushed by a nudge button, clamped and snapped
    /// like a dragged one.
    func nudged(degrees: Double = 0, strength delta: Double = 0) -> TrackBlueprint.ThrowAim {
        TrackBlueprint.Rhythm.quantized(.init(heading: heading + degrees, strength: strength + delta))
    }
}

public extension TrackBlueprint.Rhythm {
    /// Pocket `index` slid `distance` along the lap, wrapping past the
    /// line. Nil when the track cannot place it.
    func nudgingPocket(_ index: Int, by distance: Double, on track: TrackGeometry) -> TrackBlueprint.Rhythm? {
        guard pockets.indices.contains(index), let arc = track.arcLength(of: pockets[index]) else { return nil }
        var moved = (arc + distance).truncatingRemainder(dividingBy: track.totalLength)
        if moved < 0 { moved += track.totalLength }
        var copy = self
        copy.pockets[index] = track.spot(atArcLength: moved)
        return copy
    }

    /// The same rhythm with its walls swapped: what a mirror does to it.
    var mirrored: TrackBlueprint.Rhythm {
        var copy = self
        copy.startSide = startSide.opposite
        copy.throwAims = throwAims?.map { .init(heading: -$0.heading, strength: $0.strength) }
        return copy
    }
}

public extension RailSide {
    var opposite: RailSide { self == .left ? .right : .left }
}

// MARK: - Whole-track tools

public extension TrackBlueprint.Shape {
    /// The same shape turning the other way.
    var mirrored: TrackBlueprint.Shape {
        switch self {
        case .straight, .flex: self
        case let .arc(radius, degrees): .arc(radius: radius, degrees: -degrees)
        case let .hairpin(left): .hairpin(left: !left)
        case let .bankTurn(left): .bankTurn(left: !left)
        case let .split(left): .split(left: !left)
        case let .merge(left): .merge(left: !left)
        }
    }

    var isFlex: Bool {
        if case .flex = self { return true }
        return false
    }
}

public extension TrackBlueprint.Warble {
    var mirrored: TrackBlueprint.Warble {
        switch self {
        case .alternating, .whoops: self
        case let .teeth(side, spacing, depth): .teeth(side: side.opposite, spacing: spacing, depth: depth)
        case let .berm(side, depth): .berm(side: side.opposite, depth: depth)
        }
    }
}

public extension TrackBlueprint {
    /// The whole track reflected across the start line's heading: every left
    /// turn a right, every mark on the other rail, every pull and throw
    /// turned the other way, the sky flipped with it. Mirroring twice gives
    /// the track back.
    func mirrored() -> TrackBlueprint {
        func flip(_ angle: Double?) -> Double? { angle.map { $0 == 180 || $0 == -180 ? $0 : -$0 } }
        func flip(_ stretch: BermStretch) -> BermStretch {
            var copy = stretch
            copy.side = stretch.side.opposite
            copy.angle = flip(stretch.angle)
            return copy
        }
        var copy = self
        copy.pieces = pieces.map { piece in
            var flipped = piece
            flipped.shape = piece.shape.mirrored
            flipped.warble = piece.warble?.mirrored
            return flipped
        }
        copy.handles = handles.map { RailHandle(side: $0.side.opposite, at: $0.at, offset: $0.offset, reach: $0.reach) }
        copy.berms = berms.map(flip)
        // Inside berms run down the middle; their side is unused.
        copy.slopes = slopes.map(flip)
        copy.guardRails = guardRails.map(flip)
        copy.rhythms = rhythms.map(\.mirrored)
        copy.insideLines = insideLines.map { line in
            InsideLine(points: line.points.map { .init(at: $0.at, across: -$0.across) }, curve: line.curve,
                       handles: line.handles?.map { .init(along: $0.along, across: -$0.across, back: $0.back, backAcross: $0.backAcross.map { -$0 }) },
                       width: line.width)
        }
        copy.islands = islands.map { island in
            var flipped = island
            flipped.across = -island.across
            return flipped
        }
        copy.pads = pads.map { pad in
            var flipped = pad
            flipped.across = -pad.across
            flipped.angle = flip(pad.angle) ?? pad.angle
            return flipped
        }
        if var sky = scenery {
            sky.landmarks = sky.landmarks.map { landmark in
                var flipped = landmark
                flipped.y = -landmark.y
                flipped.turn = -landmark.turn
                return flipped
            }
            copy.scenery = sky
        }
        copy.second = second?.mirrored()
        return copy
    }

    /// Whether the piece at `index` can be duplicated: a flex straight
    /// cannot, a blueprint has exactly two.
    func canDuplicatePiece(at index: Int) -> Bool {
        pieces.indices.contains(index) && !pieces[index].shape.isFlex && !pieces[index].shape.isY
    }

    /// Puts a copy of piece `index` straight after it, with a fresh id, and
    /// returns where it went. Marks stay on the original.
    @discardableResult
    mutating func duplicatePiece(at index: Int) -> Int? {
        guard canDuplicatePiece(at: index) else { return nil }
        var copy = pieces[index]
        copy.id = UUID()
        insertPiece(copy, at: index + 1)
        return index + 1
    }

    /// A variation on the track's shape: straights, radii and widths each
    /// pushed a little (`intensity` 0...1 is how far), every turn still
    /// turning the same way by the same amount so the flex straights can
    /// still close it. Same seed, same remix. Piece ids and every mark are
    /// kept.
    func remixed(seed: UInt64, intensity: Double) -> TrackBlueprint {
        var random = SplitMix64(seed: seed)
        let amount = min(1, max(0, intensity))
        func jitter(_ value: Double, by share: Double, in range: ClosedRange<Double>, step: Double) -> Double {
            guard amount > 0 else { return value }
            let pushed = value * (1 + (random.unit * 2 - 1) * share * amount)
            return (min(range.upperBound, max(range.lowerBound, pushed)) / step).rounded() * step
        }
        var copy = self
        for index in copy.pieces.indices {
            var piece = copy.pieces[index]
            switch piece.shape {
            case let .straight(length):
                piece.shape = .straight(jitter(length, by: 0.6, in: 0.2 ... 5, step: 0.05))
            case let .arc(radius, degrees):
                piece.shape = .arc(radius: jitter(radius, by: 0.5, in: 0.4 ... 3, step: 0.05), degrees: degrees)
            case .flex, .hairpin, .bankTurn:
                break
            case .split, .merge:
                continue
            }
            piece.halfWidth = jitter(piece.halfWidth, by: 0.35, in: 0.25 ... 4, step: 0.02)
            if piece.endHalfWidth != nil || random.unit < 0.25 * amount {
                piece.endHalfWidth = piece.shape.uTurnLeft == nil
                    ? jitter(piece.endHalfWidth ?? piece.halfWidth, by: 0.35, in: 0.25 ... 4, step: 0.02)
                    : nil
            }
            copy.pieces[index] = piece
        }
        return copy
    }

    /// Every throw on every jump given a fresh aim. Same seed, same aims.
    func randomizingThrows(seed: UInt64) -> TrackBlueprint {
        var random = SplitMix64(seed: seed)
        var copy = self
        for index in copy.rhythms.indices {
            copy.rhythms[index].ensureThrowAims()
            guard let aims = copy.rhythms[index].throwAims else { continue }
            copy.rhythms[index].throwAims = aims.map { _ in
                Rhythm.quantized(.init(
                    heading: (random.unit * 2 - 1) * Rhythm.maxThrowHeading,
                    strength: 0.2 + random.unit * 0.7
                ))
            }
            copy.rhythms[index].syncPocketGeometryFromAims()
        }
        return copy
    }
}

/// A small seeded generator, so a remix can be repeated and tested.
public struct SplitMix64: RandomNumberGenerator, Sendable {
    private var state: UInt64

    public init(seed: UInt64) { state = seed }

    public mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    /// 0 ..< 1.
    public mutating func uniform() -> Double { Double(next() >> 11) / Double(1 << 53) }

    var unit: Double { mutating get { uniform() } }
}

// MARK: - Undo

/// Undo and redo over whole snapshots. A burst of changes close together
/// in time -- a slider or a drag, every frame -- is one step.
public struct EditHistory<State: Equatable> {
    public private(set) var undoStack: [State] = []
    public private(set) var redoStack: [State] = []
    /// Changes closer together than this are one step.
    public var coalesceWindow: TimeInterval
    public var limit: Int
    private var lastChange: TimeInterval?

    public init(coalesceWindow: TimeInterval = 0.6, limit: Int = 80) {
        self.coalesceWindow = coalesceWindow
        self.limit = limit
    }

    public var canUndo: Bool { !undoStack.isEmpty }
    public var canRedo: Bool { !redoStack.isEmpty }

    /// Records that the state changed from `old`, at `time` seconds.
    public mutating func record(from old: State, to new: State, at time: TimeInterval) {
        guard old != new else { return }
        defer { lastChange = time }
        redoStack.removeAll()
        if let lastChange, time - lastChange < coalesceWindow, !undoStack.isEmpty { return }
        undoStack.append(old)
        if undoStack.count > limit { undoStack.removeFirst(undoStack.count - limit) }
    }

    /// Ends the current burst, so the next change is a step of its own.
    public mutating func breakCoalescing() { lastChange = nil }

    /// The state to go back to, given the one showing now.
    public mutating func undo(from current: State) -> State? {
        guard let previous = undoStack.popLast() else { return nil }
        redoStack.append(current)
        lastChange = nil
        return previous
    }

    public mutating func redo(from current: State) -> State? {
        guard let next = redoStack.popLast() else { return nil }
        undoStack.append(current)
        lastChange = nil
        return next
    }

    public mutating func reset() {
        undoStack.removeAll()
        redoStack.removeAll()
        lastChange = nil
    }
}
