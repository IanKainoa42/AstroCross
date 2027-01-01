import Foundation

extension TrackBlueprint.TrackFork {
    /// Arc length along the main loop from split to join, always forward.
    public static func mainSpanLength(split: TrackBlueprint.Spot, join: TrackBlueprint.Spot, arcLength: (TrackBlueprint.Spot) -> Double?, totalLength: Double) -> Double? {
        guard let start = arcLength(split), let end = arcLength(join), totalLength > 0 else { return nil }
        var span = end - start
        if span < 0 { span += totalLength }
        return span
    }

    /// One straight bypass as long as the main route between the same pins.
    public static func matchedStraightBypass(span: Double, halfWidth: Double) -> [TrackBlueprint.Piece] {
        guard span > 0.02 else { return [] }
        return [.straight(span, halfWidth)]
    }

    /// Total length the alternate pieces would lay (open turtle-walk).
    public static func alternateLaidLength(_ pieces: [TrackBlueprint.Piece]) -> Double {
        guard TrackGeometry.reasonablePieceRun(pieces) else { return 0 }
        var length = 0.0
        for piece in pieces {
            switch piece.shape {
            case let .straight(len): length += len
            case .flex: length += piece.halfWidth * 2
            case let .arc(radius, degrees): length += abs(degrees) * .pi / 180 * radius
            case .hairpin, .bankTurn, .split, .merge: break
            }
        }
        return length
    }
}