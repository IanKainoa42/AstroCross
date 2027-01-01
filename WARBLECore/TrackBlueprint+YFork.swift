import Foundation

/// The fork build 239 made, for the tracks saved with one: the main track is
/// its left arm, swung aside by a pair of turns put into it, and back by the
/// same pair turned round. Nothing marks the pairs; they are found by their
/// shape. New forks are `TrackBlueprint+Y.swift`'s.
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
}
