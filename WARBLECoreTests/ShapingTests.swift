import Foundation
import Testing
import simd
@testable import WARBLECore

/// Rail handles and painted berms: what the builder writes and what the
/// geometry reads back.
@Suite("Rail shaping")
struct ShapingTests {
    static func blueprint(handles: [TrackBlueprint.RailHandle] = [], berms: [TrackBlueprint.BermStretch] = []) -> TrackBlueprint {
        var blueprint = RailFeelTests.lab().blueprint
        blueprint.handles = handles
        blueprint.berms = berms
        return blueprint
    }

    static let straight = RailFeelTests.straight

    static func index(_ track: TrackGeometry, piece: Int, along: Double) -> Int {
        track.sampleIndex(atArcLength: track.arcLength(of: .init(piece: piece, along: along))!)
    }

    @Test("A handle moves its own rail square to the road and nothing else")
    func handleMovesOnlyItsRail() {
        let plain = TrackGeometry(blueprint: Self.blueprint())
        let at = TrackBlueprint.Spot(piece: Self.straight, along: 0.5)
        for offset in [0.2, -0.15] {
            let shaped = TrackGeometry(blueprint: Self.blueprint(handles: [.init(side: .right, at: at, offset: offset)]))
            #expect(shaped.samples == plain.samples)
            #expect(shaped.leftWidth == plain.leftWidth)
            let middle = Self.index(shaped, piece: Self.straight, along: 0.5)
            #expect(abs(shaped.rightWidth[middle] - plain.rightWidth[middle] - offset) < 0.01)
            // Past the handle's reach the rail is the piece's own again.
            let centre = shaped.arcLength(of: at)!
            for i in shaped.samples.indices {
                var gap = abs(shaped.samples[i].arcLength - centre)
                gap = min(gap, shaped.totalLength - gap)
                if gap > TrackGeometry.handleReach * 1.1 + 0.05 {
                    #expect(abs(shaped.rightWidth[i] - plain.rightWidth[i]) < 1e-9)
                }
            }
        }
    }

    @Test("A handle is clamped to the most a rail may move")
    func handleIsClamped() {
        let at = TrackBlueprint.Spot(piece: Self.straight, along: 0.5)
        let plain = TrackGeometry(blueprint: Self.blueprint())
        let far = TrackGeometry(blueprint: Self.blueprint(handles: [.init(side: .left, at: at, offset: 5)]))
        let middle = Self.index(far, piece: Self.straight, along: 0.5)
        #expect(abs(far.leftWidth[middle] - plain.leftWidth[middle] - TrackGeometry.maximumHandleOffset) < 0.01)
        let pulled = TrackGeometry(blueprint: Self.blueprint(handles: [.init(side: .left, at: at, offset: -5)]))
        #expect(pulled.leftWidth[middle] >= TrackGeometry.pinchFloor)
    }

    @Test("Close handles on one rail blend into one line")
    func closeHandlesBlend() {
        let first = TrackBlueprint.RailHandle(side: .right, at: .init(piece: Self.straight, along: 0.4), offset: 0.2)
        let second = TrackBlueprint.RailHandle(side: .right, at: .init(piece: Self.straight, along: 0.5), offset: 0.2)
        let plain = TrackGeometry(blueprint: Self.blueprint())
        let shaped = TrackGeometry(blueprint: Self.blueprint(handles: [first, second]))
        for along in stride(from: 0.4, through: 0.5, by: 0.02) {
            let i = Self.index(shaped, piece: Self.straight, along: along)
            #expect(abs(shaped.rightWidth[i] - plain.rightWidth[i] - 0.2) < 0.01)
        }
    }

    @Test("Handles and painted berms round-trip, and each rail keeps its own")
    func roundTrip() throws {
        var blueprint = Self.blueprint(
            handles: [.init(side: .left, at: .init(piece: 4, along: 0.25), offset: 0.1)],
            berms: [RailFeelTests.cornerBerm]
        )
        blueprint.origin = "oval"
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let data = try encoder.encode(blueprint)
        let back = try JSONDecoder().decode(TrackBlueprint.self, from: data)
        #expect(back.handles == blueprint.handles)
        #expect(back.berms == blueprint.berms)
        #expect(back.origin == "oval")
        #expect(try encoder.encode(back) == data)
        #expect(TrackGeometry(blueprint: back).leftWidth == TrackGeometry(blueprint: blueprint).leftWidth)
    }

    /// Saved by build 29, before handles, painted berms or an origin.
    static let fixture = #"""
    [{"blurb":"Saved by build 29.","id":"custom_fixture","name":"Fixture","pieces":[{"halfWidth":0.45,"raised":false,"shape":{"flex":{}},"warble":{"berm":{"depth":0.08,"side":0}}},{"endHalfWidth":0.5,"halfWidth":0.45,"raised":false,"shape":{"arc":{"degrees":90,"radius":1.2}},"warble":{"berm":{"depth":0.08,"side":0}}},{"halfWidth":0.45,"raised":false,"shape":{"flex":{}},"warble":{"teeth":{"depth":0.06,"side":1,"spacing":0.35}}},{"halfWidth":0.45,"raised":true,"shape":{"arc":{"degrees":90,"radius":1.2}}},{"halfWidth":0.45,"raised":false,"shape":{"straight":{"_0":1}},"warble":{"alternating":{"depth":0.04,"wavelength":0.9}}},{"halfWidth":0.45,"raised":false,"shape":{"arc":{"degrees":90,"radius":1.2}},"warble":{"whoops":{"depth":0.05,"wavelength":0.8}}},{"halfWidth":0.45,"raised":false,"shape":{"straight":{"_0":1}}},{"halfWidth":0.45,"raised":false,"shape":{"arc":{"degrees":90,"radius":1.2}}}]}]
    """#

    @Test("A track saved before shaping existed still loads, solves and migrates")
    func oldSaveLoads() throws {
        let tracks = try JSONDecoder().decode([TrackBlueprint].self, from: Data(Self.fixture.utf8))
        #expect(tracks.count == 1)
        let old = tracks[0]
        #expect(old.handles.isEmpty && old.berms.isEmpty && old.origin == nil)
        #expect(TrackGeometry.canSolve(blueprint: old))
        let migrated = old.migratingPieceBerms()
        #expect(migrated.berms.count == 2)
        #expect(migrated.berms.allSatisfy { $0.side == .left })
        #expect(!migrated.pieces.contains { if case .berm = $0.warble { return true }; return false })
        // The other warbles stay on their pieces.
        #expect(migrated.pieces.compactMap(\.warble).count == 3)
        let before = TrackGeometry(blueprint: old)
        let after = TrackGeometry(blueprint: migrated)
        #expect(before.leftWidth == after.leftWidth)
        #expect(before.rightWidth == after.rightWidth)
        #expect(before.bermLeft == after.bermLeft)
    }

    @Test("Lifting piece berms off every built-in leaves each track identical")
    func migrationIsExact() {
        for blueprint in TrackCatalog.builtInBlueprints {
            let before = TrackGeometry(blueprint: blueprint)
            let after = TrackGeometry(blueprint: blueprint.migratingPieceBerms())
            #expect(before.leftWidth == after.leftWidth, "\(blueprint.id)")
            #expect(before.rightWidth == after.rightWidth, "\(blueprint.id)")
            #expect(before.bermLeft == after.bermLeft, "\(blueprint.id)")
            #expect(before.bermRight == after.bermRight, "\(blueprint.id)")
            #expect(before.centerBerm == after.centerBerm, "\(blueprint.id)")
        }
    }

    @Test("Removing a piece takes its marks and cuts stretches back")
    func removePieceRemapsMarks() {
        var blueprint = Self.blueprint(
            handles: [
                .init(side: .left, at: .init(piece: 2, along: 0.5), offset: 0.1),
                .init(side: .right, at: .init(piece: 5, along: 0.5), offset: 0.1),
            ],
            berms: [
                .init(side: .right, from: .init(piece: 1, along: 0.2), to: .init(piece: 3, along: 0.8)),
                .init(side: .left, from: .init(piece: 2, along: 0), to: .init(piece: 2, along: 1)),
                .init(side: .left, from: .init(piece: 5, along: 0.1), to: .init(piece: 6, along: 0.9)),
            ]
        )
        blueprint.removePiece(at: 2)
        #expect(blueprint.pieces.count == 7)
        #expect(blueprint.handles == [.init(side: .right, at: .init(piece: 4, along: 0.5), offset: 0.1)])
        #expect(blueprint.berms == [
            .init(side: .right, from: .init(piece: 1, along: 0.2), to: .init(piece: 2, along: 0.8)),
            .init(side: .left, from: .init(piece: 4, along: 0.1), to: .init(piece: 5, along: 0.9)),
        ])
        var ends = Self.blueprint(berms: [.init(side: .left, from: .init(piece: 3, along: 0.5), to: .init(piece: 5, along: 0.5))])
        ends.removePiece(at: 5)
        #expect(ends.berms == [.init(side: .left, from: .init(piece: 3, along: 0.5), to: .init(piece: 4, along: 1))])
        ends.removePiece(at: 3)
        #expect(ends.berms == [.init(side: .left, from: .init(piece: 3, along: 0), to: .init(piece: 3, along: 1))])
    }

    @Test("Moving a piece carries its marks with it")
    func movePieceRemapsMarks() {
        var blueprint = Self.blueprint(
            handles: [.init(side: .left, at: .init(piece: 4, along: 0.3), offset: 0.1)],
            berms: [.init(side: .right, from: .init(piece: 1, along: 0), to: .init(piece: 1, along: 1))]
        )
        let moved = blueprint.pieces[4]
        let corner = blueprint.pieces[1]
        blueprint.movePiece(from: 4, to: 0)
        #expect(blueprint.pieces[0] == moved)
        #expect(blueprint.pieces[2] == corner)
        #expect(blueprint.handles[0].at == .init(piece: 0, along: 0.3))
        #expect(blueprint.berms[0].from.piece == 2 && blueprint.berms[0].to.piece == 2)
        blueprint.movePiece(from: 0, to: 6)
        #expect(blueprint.pieces[6] == moved)
        #expect(blueprint.handles[0].at.piece == 6)
        #expect(blueprint.berms[0].from.piece == 1)
    }

    @Test("A spot and its arc length map back to each other")
    func spotMapping() {
        let track = TrackGeometry(blueprint: Self.blueprint())
        for piece in track.pieceSpans.indices {
            for along in [0.1, 0.5, 0.9] {
                let spot = TrackBlueprint.Spot(piece: piece, along: along)
                let back = track.spot(atArcLength: track.arcLength(of: spot)!)
                #expect(back.piece == piece)
                #expect(abs(back.along - along) < 1e-9)
            }
        }
        #expect(track.arcLength(of: .init(piece: 99, along: 0)) == nil)
    }
}
