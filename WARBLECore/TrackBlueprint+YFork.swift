import Foundation

/// A fork is a Y piece (Ian 2027-01-01: "It's literally a Y piece ... And
/// then there has to be a wedge piece that brings it back together"): one
/// road in, two arms out with a wall wedge between them, and the same piece
/// turned round where they meet again.
///
/// The main track is the left arm. The Y is two pieces put into it, a left
/// turn and the right turn that straightens it, so the lap swings a road's
/// width to the left; the fork's own pieces start with the mirror of that and
/// are the right arm. The wedge is the same pair the other way round. Nothing
/// new is saved: the pair is found again by its shape.
extension TrackBlueprint {
    public static let yDegrees = 45.0
    public static let yRadius = 1.2

    /// The two pieces that swing the main road aside, and the two that start the other arm.
    public static func yArm(left: Bool, halfWidth: Double) -> [Piece] {
        left
            ? [.left(yRadius, yDegrees, halfWidth), .right(yRadius, yDegrees, halfWidth)]
            : [.right(yRadius, yDegrees, halfWidth), .left(yRadius, yDegrees, halfWidth)]
    }

    private func isYPair(at index: Int, leftFirst: Bool) -> Bool {
        guard index >= 0, index + 1 < pieces.count,
              case let .arc(r1, d1) = pieces[index].shape,
              case let .arc(r2, d2) = pieces[index + 1].shape else { return false }
        let sign = leftFirst ? 1.0 : -1.0
        return abs(r1 - Self.yRadius) < 1e-6 && abs(r2 - Self.yRadius) < 1e-6
            && abs(d1 - sign * Self.yDegrees) < 1e-6 && abs(d2 + sign * Self.yDegrees) < 1e-6
    }

    /// Where the Y's pair and the wedge's pair start in `pieces`, if this track has them.
    public var yFork: (split: Int?, merge: Int?) {
        guard let fork = forks.first, fork.laid == true else { return (nil, nil) }
        let split = fork.split.along == 0 && isYPair(at: fork.split.piece, leftFirst: true) ? fork.split.piece : nil
        let merge = fork.join.along == 1 && isYPair(at: fork.join.piece - 1, leftFirst: false) ? fork.join.piece - 1 : nil
        return (split, merge)
    }

    /// The track with its fork taken out: the second road, and the Y and wedge pieces on the main road.
    public func withoutFork() -> TrackBlueprint {
        var copy = self
        let laid = yFork
        copy.forks = []
        for start in [laid.merge, laid.split].compactMap({ $0 }).sorted(by: >) {
            copy.removePiece(at: start + 1)
            copy.removePiece(at: start)
        }
        return copy
    }

    /// For a gap between pieces of this track (0 is before the first piece),
    /// the same gap on the track without its fork.
    public func plainGap(_ gap: Int) -> Int {
        let laid = yFork
        var plain = gap
        for start in [laid.split, laid.merge].compactMap({ $0 }) {
            if gap > start + 1 { plain -= 2 } else if gap > start { plain -= gap - start }
        }
        return plain
    }

    /// A track with no fork, given a Y in the gap before piece `split` and,
    /// if `merge` is set, a wedge in the gap before piece `merge`. Returns
    /// the pieces and where the second road leaves and (with a wedge) lands.
    public func layingY(split: Int, merge: Int?) -> (blueprint: TrackBlueprint, split: Spot, join: Spot?)? {
        guard forks.isEmpty, !pieces.isEmpty, split >= 1, split <= pieces.count else { return nil }
        if let merge, merge <= split || merge > pieces.count { return nil }
        var copy = self
        let width = pieces[split - 1].endHalfWidth ?? pieces[split - 1].halfWidth
        var join: Spot?
        if let merge {
            let wide = pieces[merge - 1].endHalfWidth ?? pieces[merge - 1].halfWidth
            var pair = Self.yArm(left: false, halfWidth: wide)
            pair[0].fork = .close
            copy.insertPiece(pair[0], at: merge)
            copy.insertPiece(pair[1], at: merge + 1)
            join = Spot(piece: merge + 3, along: 1)
        }
        var pair = Self.yArm(left: true, halfWidth: width)
        pair[0].fork = .open
        copy.insertPiece(pair[0], at: split)
        copy.insertPiece(pair[1], at: split + 1)
        return (copy, Spot(piece: split, along: 0), join)
    }

    /// How much road, along its way in, a Y or a wedge takes up.
    public static var yRun: Double { 2 * yRadius * sin(yDegrees * .pi / 180) }

    /// How far apart the two arms run: each swings this much off the stem's line, to opposite sides.
    public static var yOffset: Double { 2 * yRadius * (1 - cos(yDegrees * .pi / 180)) }

    /// The right arm for a track whose Y pair starts at piece `split` and
    /// whose wedge pair starts at piece `merge`: the mirror of the Y, then
    /// the main road's own pieces between the two run alongside it a road
    /// away, then the mirror of the wedge, so it lands on the main road
    /// exactly. `length` is a piece's laid length (a flex has none of its
    /// own). Nil where a piece between cannot be run alongside.
    public func yRightArm(split: Int, merge: Int, length: (Int) -> Double) -> [Piece]? {
        guard split >= 0, merge >= split + 2, merge + 1 < pieces.count else { return nil }
        let apart = 2 * Self.yOffset
        var arm = Self.yArm(left: false, halfWidth: pieces[split].halfWidth)
        for index in (split + 2) ..< merge {
            let piece = pieces[index]
            switch piece.shape {
            case let .straight(run):
                arm.append(.straight(run, piece.halfWidth, to: piece.endHalfWidth))
            case .flex:
                let run = length(index)
                guard run > 0.01 else { continue }
                arm.append(.straight(run, piece.halfWidth, to: piece.endHalfWidth))
            case let .arc(radius, degrees):
                // The right arm is outside a left turn and inside a right one.
                let own = degrees > 0 ? radius + apart : radius - apart
                guard own >= 0.6 else { return nil }
                arm.append(Piece(shape: .arc(radius: own, degrees: degrees), halfWidth: piece.halfWidth, endHalfWidth: piece.endHalfWidth))
            case .hairpin, .bankTurn:
                return nil
            }
        }
        return arm + Self.yArm(left: true, halfWidth: pieces[merge].halfWidth)
    }

    /// The two pieces that open a fork in the main track, and the two that close it.
    public static func forkPieces(_ end: Piece.ForkEnd, halfWidth: Double) -> [Piece] {
        var pair = yArm(left: end == .open, halfWidth: halfWidth)
        pair[0].fork = end
        return pair
    }

    /// True for the second half of a fork piece: it is listed with its first half.
    public func isForkTail(_ index: Int) -> Bool {
        index >= 1 && pieces.indices.contains(index) && pieces[index - 1].fork != nil && pieces[index].fork == nil
    }

    /// Where the track's fork opens and closes: the first pieces of each, if it has both in that order.
    public var forkEnds: (open: Int, close: Int)? {
        guard let open = pieces.firstIndex(where: { $0.fork == .open }), open + 1 < pieces.count,
              let close = pieces[(open + 2)...].firstIndex(where: { $0.fork == .close }), close + 1 < pieces.count else { return nil }
        return (open, close)
    }

    /// Keeps the second arm in step with the pieces (Ian 2027-01-01: "I add
    /// an open fork and a closed fork, and that's it"): with both fork
    /// pieces in the track, the right arm is the run between them laid
    /// alongside; with either missing there is no second arm. A fork made
    /// before fork pieces were marked (b239) is marked here. Returns false
    /// where both are there but the right arm cannot be laid.
    @discardableResult
    public mutating func syncFork(length: (Int) -> Double) -> Bool {
        if !pieces.contains(where: { $0.fork != nil }) {
            let old = yFork
            guard let split = old.split, let merge = old.merge else { return true }
            pieces[split].fork = .open
            pieces[merge].fork = .close
        }
        guard let ends = forkEnds else {
            forks = []
            return true
        }
        guard let arm = yRightArm(split: ends.open, merge: ends.close, length: length) else {
            forks = []
            return false
        }
        let next = [TrackFork(split: Spot(piece: ends.open, along: 0), join: Spot(piece: ends.close + 1, along: 1), alternate: arm, laid: true)]
        if forks != next { forks = next }
        return true
    }
}
