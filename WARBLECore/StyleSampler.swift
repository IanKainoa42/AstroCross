import Foundation

public extension TrackCatalog {
    /// A short loop carrying one of every feature, for the Style Sampler to
    /// paint in the pilot's look. Never listed, raced or voted on: it is not
    /// in `builtInBlueprints`, so nothing outside the sampler can reach it.
    ///
    /// East with kickers, a bermed right-hander, south through a turning
    /// slope, a pad and a fixed slope, the hairpin round to the north
    /// between two inside lines either side of an island, west through a
    /// rhythm section, then teeth and a bridge home.
    static let samplerBlueprint: TrackBlueprint = {
        let hw = 0.5
        let berm = { (side: RailSide) in TrackBlueprint.Warble.berm(side: side, depth: 0.08) }
        return TrackBlueprint(
            id: "stylesampler",
            name: "Style Sampler",
            blurb: "One of everything.",
            pieces: [
                .straight(6, hw, .alternating(wavelength: 0.9, depth: 0.04)),
                .right(1.2, 90, hw, berm(.left)),
                .straight(5, hw),
                .hairpin(left: true, hw),
                .flex(hw),
                .left(1.2, 90, hw, berm(.right)),
                .flex(hw),
                .left(1.2, 90, hw, berm(.right)),
                .straight(1.6, hw, .teeth(side: .right, spacing: 0.35, depth: 0.06)),
                .straight(1.6, hw).bridge,
                .left(1.2, 90, hw, berm(.right)),
            ],
            rhythms: [TrackBlueprint.Rhythm(piece: 6, count: 3, toss: 0.6)],
            insideLines: [
                TrackBlueprint.InsideLine(points: [
                    .init(at: .init(piece: 4, along: 0.1), across: 0.5),
                    .init(at: .init(piece: 4, along: 0.9), across: 0.5),
                ]),
                TrackBlueprint.InsideLine(points: [
                    .init(at: .init(piece: 4, along: 0.1), across: -0.5),
                    .init(at: .init(piece: 4, along: 0.9), across: -0.5),
                ]),
            ],
            islands: [TrackBlueprint.Island(at: .init(piece: 4, along: 0.5), across: 0, length: 0.8, width: 0.16)],
            slopes: [
                TrackBlueprint.BermStretch(side: .left, from: .init(piece: 2, along: 0.05), to: .init(piece: 2, along: 0.4), angle: 60),
                TrackBlueprint.BermStretch(side: .right, from: .init(piece: 2, along: 0.7), to: .init(piece: 2, along: 0.95), angle: -45, fixed: true),
            ],
            pads: [TrackBlueprint.SlopePad(at: .init(piece: 2, along: 0.55), across: 0, length: 0.6, width: 0.8, angle: 0, depth: 2)]
        )
    }()

    static let samplerTrack = TrackGeometry(blueprint: samplerBlueprint)
}
