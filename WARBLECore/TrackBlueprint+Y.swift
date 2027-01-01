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
        for index in road.pieces.indices where road.pieces[index].shape.isFlex { road.pieces[index].shape = .straight(1) }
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
        var lap = edited.replacing(theirs, with: segment(mine))
        let end = theirs.lowerBound + mine.count - 1
        lap.pieces[theirs.lowerBound] = edited.pieces[theirs.lowerBound]
        lap.pieces[end] = edited.pieces[theirs.upperBound]
        lap.loop = nil
        lap.forks = forks
        lap.second = edited.segment(theirs)
        // Road 1's own stretches were only parted at the Ys to be put aside.
        lap.berms = lap.mended(lap.berms)
        lap.slopes = lap.mended(lap.slopes)
        lap.insideBerms = lap.insideBerms.map(lap.mended)
        // Nobody painted these: they stay the ones drawn down every berm.
        if insideBerms == nil, edited.insideBerms?.isEmpty ?? true { lap.insideBerms = nil }
        return lap
    }

    /// Stretches that only part at the end of a piece, alike in everything
    /// else, as one again.
    private func mended(_ stretches: [BermStretch]) -> [BermStretch] {
        var all = stretches
        var i = 0
        while i < all.count {
            let end = Spot(piece: (all[i].to.piece + 1) % pieces.count, along: 0)
            if all[i].to.along == 1, let j = all.indices.first(where: { $0 != i && all[$0].from == end && all[$0].spanning(all[i].from, all[i].to) == all[i] }) {
                all[i].to = all[j].to
                all.remove(at: j)
                if j < i { i -= 1 }
            } else {
                i += 1
            }
        }
        return all
    }

    /// A Y's floor is shared, so nothing may stand across it: no teeth, no
    /// slope, and no berm on the side the other road is on.
    func bareAtFork() -> TrackBlueprint {
        guard let range = forkRange else { return self }
        var copy = self
        let count = pieces.count
        for index in [range.lowerBound, range.upperBound] {
            copy.pieces[index].warble = nil
            let inner: RailSide = (pieces[index].shape.ySide ?? true) != isSecondRoad ? .left : .right
            func cut(_ stretch: BermStretch) -> [BermStretch] {
                let shares = Self.shares(of: stretch, count: count)
                let kept = shares.filter { $0.piece != index }
                guard kept.count < shares.count else { return [stretch] }
                // No stub of a berm is left standing at a Y.
                return Self.joined(kept, count: count).map { stretch.spanning($0.from, $0.to) }.filter { left in
                    guard left.from.piece == left.to.piece else { return true }
                    let run: Double = switch pieces[left.from.piece].shape {
                    case let .straight(length): length
                    case let .arc(radius, degrees): radius * abs(degrees) * .pi / 180
                    default: 2
                    }
                    return abs(left.to.along - left.from.along) * run > 0.6
                }
            }
            copy.berms = copy.berms.flatMap { $0.side == inner ? cut($0) : [$0] }
            copy.slopes = copy.slopes.flatMap(cut)
            copy.pads.removeAll { $0.at.piece == index }
        }
        return copy
    }
}
