import Foundation
import simd

// The fork Y (Ian 2027-01-01: "Why can't you just make me a fork Y piece, and
// then I just build it normally like I asked?").
//
// A Y is two ordinary pieces in the list: `.split`, where one road becomes two,
// and `.merge`, where they are one again. The pieces between them are road 1's.
// Road 2's own pieces, and every mark on them, live in `second`: a small
// blueprint that begins with the same split and ends with the same merge.
//
// Road 2 is not a special kind of road. `secondRoad` swaps road 1's stretch for
// road 2's and hands back a whole lap, which solves, flies, draws and edits
// like any other track. That lap is what the builder edits when road 2 is
// picked, and what a ship on road 2 flies.

/// What road 2's lap needs from road 1's, since it must not solve its own: the
/// flex straights' lengths, and where the merge lets out.
struct SecondLoop: Equatable, Sendable {
    var flex: [Double]
    var end: SIMD2<Double>
    var heading: Double
}

extension TrackBlueprint {
    /// Where the Y splits and where it joins again, when it has both in order.
    public var forkRange: ClosedRange<Int>? {
        var split: Int?, merge: Int?
        for (index, piece) in pieces.enumerated() {
            switch piece.shape {
            case .split: if split != nil { return nil }; split = index
            case .merge: if merge != nil { return nil }; merge = index
            default: break
            }
        }
        guard let split, let merge, split < merge else { return nil }
        return split ... merge
    }

    /// Why the Y cannot be laid, or nil.
    var forkProblem: String? {
        let ys = pieces.filter(\.shape.isY).count
        guard ys > 0, forkRange == nil else { return nil }
        if ys > 2 { return "One fork a track for now" }
        return ys == 1 ? "A fork needs both its Ys: where it splits and where it joins" : "The Y that joins has to come after the Y that splits"
    }

    /// Puts a Y in at `index`: it splits, both roads run one straight, and it
    /// joins again. Returns the index of road 1's straight.
    @discardableResult
    public mutating func insertFork(at index: Int, left: Bool, halfWidth: Double, length: Double = 2) -> Int {
        if forkRange != nil { removeFork() }
        let at = min(index, pieces.count)
        insertPiece(Piece(shape: .merge(left: left), halfWidth: halfWidth), at: at)
        insertPiece(.straight(length, halfWidth), at: at)
        insertPiece(Piece(shape: .split(left: left), halfWidth: halfWidth), at: at)
        forks = []
        second = TrackBlueprint(id: "", name: "", blurb: "", pieces: [pieces[at], .straight(length, halfWidth), pieces[at + 2]])
        return at + 1
    }

    /// Puts a Y in by piece `index` without pulling the rest of the lap out of
    /// shape. A straight long enough becomes the Y, and a flex straight gives
    /// up its length to one beside it, so nothing else moves. Where the piece
    /// picked has no such room it goes in at the nearest one that has, and on
    /// a lap with none wherever it moves the least. Returns road 1's piece and
    /// whether it had to go elsewhere; nil when the lap takes a Y nowhere.
    public mutating func placeFork(at index: Int, left: Bool) -> (road: Int, moved: Bool)? {
        guard !pieces.isEmpty else { return nil }
        let picked = pieces[min(max(0, index), pieces.count - 1)].id
        var plain = withoutFork()
        if plain.forkRange != nil { plain.removeFork() }
        let count = plain.pieces.count
        guard count > 0 else { return nil }
        let chosen = plain.pieces.firstIndex { $0.id == picked } ?? min(max(0, index), count - 1), before = TrackGeometry.closedEnds(plain.pieces)
        func away(_ i: Int) -> Int { let d = (i - chosen + count) % count; return d <= 1 ? 0 : min(d, count - d) }

        var tries: [(track: TrackBlueprint, road: Int, away: Int, drift: Double, cost: Int)] = []
        for at in plain.pieces.indices {
            // Two roads need not each be as wide as a very wide one was.
            let own = min(0.6, plain.pieces[at].endHalfWidth ?? plain.pieces[at].halfWidth)
            var made = [own, min(own, 0.45), min(own, 0.35), min(own, 0.3)].compactMap { plain.carvingFork(at: at, left: left, halfWidth: $0) }
            for (length, width) in [(3.0, own), (2, own), (1.2, own), (1.2, min(own, 0.45)), (0.6, min(own, 0.4)), (0.2, min(own, 0.35))] {
                var longer = plain
                longer.insertFork(at: at + 1, left: left, halfWidth: width, length: length)
                made.append(longer)
            }
            for (cost, track) in made.enumerated() where TrackGeometry.validate(blueprint: track) == nil {
                guard let range = track.forkRange, let after = TrackGeometry.closedEnds(track.pieces) else { continue }
                // How far the furthest piece of the old lap has moved.
                let kept = track.pieces.count == count + 2 ? Array(range.dropFirst().dropLast()) : []
                let outside = after.indices.filter { !range.contains($0) || kept.contains($0) }
                var drift = 0.0
                if let before, outside.count == before.count {
                    for (new, old) in zip(outside, before.indices) where !kept.contains(new) { drift = max(drift, simd_distance(after[new], before[old])) }
                }
                tries.append((track, range.lowerBound + 1, away(at), drift, cost))
            }
        }
        let still = 0.75
        tries.sort {
            ($0.drift < still ? 0 : $0.drift, $0.away, $0.cost) < ($1.drift < still ? 0 : $1.drift, $1.away, $1.cost)
        }
        for found in tries {
            guard let fork = TrackGeometry(blueprint: found.track).forks.first, fork.road != nil, fork.problem == nil else { continue }
            self = found.track
            return (found.road, found.away > 0)
        }
        return nil
    }

    /// The straight at `index` as a Y of the same length, or nil when it is
    /// not a straight or too short for one. Its marks stay on road 1.
    private func carvingFork(at index: Int, left: Bool, halfWidth: Double) -> TrackBlueprint? {
        guard case let .straight(length) = pieces[index].shape else { return nil }
        // An island on a road made narrower must still leave a ship a way past.
        for island in islands where island.at.piece == index && island.spine != true {
            guard halfWidth + abs(island.across) * halfWidth - island.width / 2 > 0.35 else { return nil }
        }
        let middle = length - 2 * TrackGeometry.yBend(halfWidth: halfWidth).run
        guard middle >= 0.1 else { return nil }
        var track = self
        track.pieces[index].shape = .straight(middle)
        track.pieces[index].halfWidth = halfWidth
        track.pieces[index].endHalfWidth = nil
        // Too short for a row of teeth: one sawn-off tooth reads as a glitch.
        if middle < 1 { track.pieces[index].warble = nil }
        track.insertPiece(Piece(shape: .merge(left: left), halfWidth: halfWidth), at: index + 1)
        track.insertPiece(Piece(shape: .split(left: left), halfWidth: halfWidth), at: index)
        track.second = TrackBlueprint(id: "", name: "", blurb: "", pieces: [track.pieces[index], .straight(middle, halfWidth), track.pieces[index + 2]])
        return track
    }

    /// One road again: both Ys and road 2 go, road 1's pieces stay.
    public mutating func removeFork() {
        for index in pieces.indices.reversed() where pieces[index].shape.isY { removePiece(at: index) }
        second = nil
    }

    /// Road 2 from Y to Y, always with the lap's own two Ys on its ends.
    private func secondStretch(_ range: ClosedRange<Int>) -> TrackBlueprint {
        var road = second ?? TrackBlueprint(id: "", name: "", blurb: "", pieces: [])
        if road.pieces.first?.shape.isY != true || road.pieces.count < 2 { road.pieces = [pieces[range.lowerBound], pieces[range.upperBound]] }
        road.pieces[0] = pieces[range.lowerBound]
        road.pieces[road.pieces.count - 1] = pieces[range.upperBound]
        // Only the lap's own two flex straights close it.
        // and only the two Ys on its ends are Ys, whatever a shared track says.
        for index in road.pieces.indices.dropFirst().dropLast() where road.pieces[index].shape.isFlex || road.pieces[index].shape.isY { road.pieces[index].shape = .straight(1) }
        return road
    }

    /// The whole lap by road 2, as a track of its own. Nil without a Y, or
    /// when road 1's lap does not close.
    public var secondRoad: TrackBlueprint? {
        guard loop == nil, let range = forkRange, let closed = TrackGeometry.secondLoop(pieces, fork: range) else { return nil }
        var lap = replacing(range, with: secondStretch(range))
        lap.second = nil
        lap.forks = []
        lap.loop = closed
        return lap
    }

    /// True for the lap by road 2.
    public var isSecondRoad: Bool { loop != nil }

    /// This track after an edit made to its `secondRoad`: what was changed
    /// between the Ys is road 2's, and anything outside them the lap's.
    public func settingSecondRoad(_ edited: TrackBlueprint) -> TrackBlueprint {
        guard let mine = forkRange, let theirs = edited.forkRange else { return self }
        // No mark outside the Y was touched: those stay to the letter.
        if let whole = secondRoad, let range = whole.forkRange, range.lowerBound == theirs.lowerBound,
           whole.pieces.count - range.count == edited.pieces.count - theirs.count, whole.marks(around: range) == edited.marks(around: theirs) {
            var lap = edited
            lap.takeMarks(from: self)
            lap.pieces = Array(edited.pieces[...theirs.lowerBound] + pieces[mine].dropFirst().dropLast() + edited.pieces[theirs.upperBound...])
            lap.loop = nil
            lap.forks = forks
            var road = edited.segment(theirs)
            if second?.insideBerms == nil, road.insideBerms?.isEmpty ?? true { road.insideBerms = nil }
            lap.second = road
            return lap
        }
        var lap = edited.replacing(theirs, with: segment(mine))
        let end = theirs.lowerBound + mine.count - 1
        lap.pieces[theirs.lowerBound] = edited.pieces[theirs.lowerBound]
        lap.pieces[end] = edited.pieces[theirs.upperBound]
        lap.loop = nil
        lap.forks = forks
        lap.second = edited.segment(theirs)
        // Road 1's own stretches were only parted at the Ys to be put aside.
        let count = lap.pieces.count, joints = [(theirs.lowerBound - 1 + count) % count, end]
        let same = count == pieces.count && theirs.lowerBound == mine.lowerBound
        lap.berms = lap.mended(lap.berms, at: joints, unless: same ? berms : [])
        lap.slopes = lap.mended(lap.slopes, at: joints, unless: same ? slopes : [])
        lap.guardRails = lap.mended(lap.guardRails, at: joints, unless: same ? guardRails : [])
        lap.insideBerms = lap.insideBerms.map { lap.mended($0, at: joints, unless: same ? insideBerms ?? [] : []) }
        // Nobody painted these: they stay the ones drawn down every berm.
        if insideBerms == nil, edited.insideBerms?.isEmpty ?? true { lap.insideBerms = nil }
        return lap
    }

    /// The road 2 lap just edited, kept as it is for the next edit, with only
    /// what `course` (this track after that edit) solves anew. The builder
    /// holds on to it so a mark being dragged keeps its place in the list.
    public func keptSecondRoad(_ edited: TrackBlueprint) -> TrackBlueprint {
        var lap = edited
        if let loop = secondRoad?.loop { lap.loop = loop }
        return lap
    }

    /// Every mark on the lap outside a Y.
    private func marks(around range: ClosedRange<Int>) -> TrackBlueprint {
        var marks = TrackBlueprint(id: "", name: "", blurb: "", pieces: [])
        marks.takeMarks(from: replacing(range, with: TrackBlueprint(id: "", name: "", blurb: "", pieces: [pieces[range.lowerBound]])))
        return marks
    }

    private mutating func takeMarks(from other: TrackBlueprint) {
        handles = other.handles
        berms = other.berms
        insideBerms = other.insideBerms
        slopes = other.slopes
        guardRails = other.guardRails
        pads = other.pads
        rhythms = other.rhythms
        insideLines = other.insideLines
        rideLines = other.rideLines
        islands = other.islands
        supercrossRhythms = other.supercrossRhythms
    }

    /// Stretches that were parted at a Y to put road 1 aside, as one again.
    /// Two that only touch there because they were painted so stay two.
    private func mended(_ stretches: [BermStretch], at joints: [Int], unless painted: [BermStretch]) -> [BermStretch] {
        var all = stretches
        for piece in joints {
            let end = Spot(piece: piece, along: 1), next = Spot(piece: (piece + 1) % pieces.count, along: 0)
            guard !painted.contains(where: { $0.to == end || $0.from == next }) else { continue }
            while let i = all.firstIndex(where: { $0.to == end }),
                  let j = all.firstIndex(where: { $0.from == next && $0 != all[i] && $0.spanning(all[i].from, all[i].to) == all[i] }) {
                all[i].to = all[j].to
                all.remove(at: j)
            }
        }
        return all
    }

    /// A Y's floor is shared from its throat to the point of the wedge, so
    /// nothing may stand across that: no teeth, no slope, and on the side the
    /// other road is on no berm or guard rail. From the point of the wedge on
    /// that side is a wall of its own, and a berm runs along it (Ian
    /// 2027-01-01: "let it run straight through the Y").
    /// How far past the point of a Y's wedge a berm on it begins.
    static let wedgeClear = 0.4

    func bareAtFork() -> TrackBlueprint {
        guard let range = forkRange else { return self }
        var copy = self
        let count = pieces.count
        let lengths = yLengths(range)
        for (index, length) in zip([range.lowerBound, range.upperBound], lengths) {
            copy.pieces[index].warble = nil
            let inner: RailSide = (pieces[index].shape.ySide ?? true) != isSecondRoad ? .left : .right
            // The share of the piece the two roads lie on each other for.
            let bend = TrackGeometry.yBend(halfWidth: pieces[index].halfWidth)
            let clear = acos(max(-1, min(1, 1 - TrackGeometry.forkGap / bend.radius))) * bend.radius
            // It starts a little past the point, so its lead-in is off the shared floor.
            let shared = min(1, max(0, (bend.length - clear + Self.wedgeClear) / max(length, 1e-6)))
            let wall: ClosedRange<Double> = index == range.lowerBound ? shared ... 1 : 0 ... 1 - shared
            func cut(_ stretch: BermStretch, whole: Bool) -> [BermStretch] {
                let shares = Self.shares(of: stretch, count: count)
                guard shares.contains(where: { $0.piece == index }) else { return [stretch] }
                let kept = shares.compactMap { share -> Share? in
                    guard share.piece == index else { return share }
                    guard !whole else { return nil }
                    let from = max(share.from, wall.lowerBound), to = min(share.to, wall.upperBound)
                    return to - from > 1e-6 ? (index, from, to) : nil
                }
                // No stub of a berm is left standing at a Y.
                return Self.joined(kept, count: count).map { stretch.spanning($0.from, $0.to) }.filter { left in
                    guard left.from.piece == left.to.piece else { return true }
                    let run: Double = switch pieces[left.from.piece].shape {
                    case let .straight(length): length
                    case let .arc(radius, degrees): radius * abs(degrees) * .pi / 180
                    case .split, .merge: left.from.piece == index ? length : 2
                    default: 2
                    }
                    return abs(left.to.along - left.from.along) * run > 0.6
                }
            }
            copy.berms = copy.berms.flatMap { $0.side == inner ? cut($0, whole: false) : [$0] }
            copy.guardRails = copy.guardRails.flatMap { $0.side == inner ? cut($0, whole: false) : [$0] }
            copy.slopes = copy.slopes.flatMap { cut($0, whole: true) }
            copy.pads.removeAll { $0.at.piece == index }
        }
        return copy
    }

    /// How long each Y is on this lap. Road 2's joining Y also holds the run
    /// from its last piece to the Y's mouth.
    private func yLengths(_ range: ClosedRange<Int>) -> [Double] {
        let bends = [range.lowerBound, range.upperBound].map { TrackGeometry.yBend(halfWidth: pieces[$0].halfWidth).length }
        guard let loop else { return bends }
        let laid = TrackGeometry.lay(pieces, flex: loop.flex, loop: loop)
        let from = laid.pieceStarts[range.upperBound]
        let to = range.upperBound + 1 < pieces.count ? laid.pieceStarts[range.upperBound + 1] : laid.points.count
        let points = Array(laid.points[from ..< to]) + [range.upperBound + 1 < pieces.count ? laid.points[to] : laid.end]
        let run = zip(points, points.dropFirst()).reduce(0) { $0 + simd_distance($1.0, $1.1) }
        return [bends[0], max(bends[1], run)]
    }
}
