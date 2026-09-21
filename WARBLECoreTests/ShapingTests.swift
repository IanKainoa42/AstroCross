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

    /// The lab with its far side pulled in: two long straights 2.7 apart,
    /// centre to centre, and open ground between them.
    static var narrow: TrackBlueprint {
        TrackBlueprint(
            id: "narrow",
            name: "Narrow",
            blurb: "",
            pieces: [
                .flex(0.45),
                .left(1.2, 90, 0.45),
                .flex(0.45),
                .left(1.2, 90, 0.45),
                .straight(8.0, 0.45),
                .left(1.2, 90, 0.45),
                .straight(0.3, 0.45),
                .left(1.2, 90, 0.45),
            ]
        )
    }

    /// The least room between the walls of two stretches of the lap, bends
    /// allowed for -- the same measure `neverTouchesItself` holds the
    /// catalog to.
    static func clearance(_ track: TrackGeometry) -> Double {
        func wall(_ i: Int, towards gap: SIMD2<Double>) -> SIMD2<Double> {
            let sample = track.samples[i]
            let side: RailSide = simd_dot(gap, sample.normal) >= 0 ? .left : .right
            return sample.point + sample.normal * (side.sign * track.halfWidth(side, index: i))
        }
        var worst = Double.greatestFiniteMagnitude
        for i in track.samples.indices {
            for j in (i + 1) ..< track.samples.count {
                let along = track.samples[j].arcLength - track.samples[i].arcLength
                guard min(along, track.totalLength - along) > 1.2 else { continue }
                let gap = track.samples[j].point - track.samples[i].point
                let clearance = simd_dot(wall(j, towards: -gap) - wall(i, towards: gap), simd_normalize(gap))
                worst = min(worst, clearance - 2 * TrackGeometry.bendCap)
            }
        }
        return worst
    }

    @Test("A handle pushes a rail as far as it's asked where there's room, and reaches further for it")
    func bigPushIsKept() {
        let at = TrackBlueprint.Spot(piece: Self.straight, along: 0.5)
        let plain = TrackGeometry(blueprint: Self.blueprint())
        // The outside rail of the lab's long straight: nothing out there.
        let far = TrackGeometry(blueprint: Self.blueprint(handles: [.init(side: .right, at: at, offset: 3)]))
        let middle = Self.index(far, piece: Self.straight, along: 0.5)
        #expect(abs(far.rightWidth[middle] - plain.rightWidth[middle] - 3) < 0.01)
        #expect(abs(far.heldRight[middle]) < 0.01)
        // A small pull's reach would have it back already; this one is
        // still well out, so the rail leans no steeper than it may.
        let beyond = far.sampleIndex(atArcLength: far.samples[middle].arcLength + TrackGeometry.handleReach + 0.1)
        #expect(far.rightWidth[beyond] - plain.rightWidth[beyond] > 2)
        for i in far.samples.indices {
            let next = (i + 1) % far.samples.count
            #expect(abs(far.rightWidth[next] - far.rightWidth[i]) <= TrackGeometry.handleLean * far.segmentLength[i] + 1e-9)
        }
    }

    @Test("A pull stops at the floor, and says how far it was let out")
    func bigPullStopsAtTheFloor() {
        let at = TrackBlueprint.Spot(piece: Self.straight, along: 0.5)
        let pulled = TrackGeometry(blueprint: Self.blueprint(handles: [.init(side: .left, at: at, offset: -5)]))
        let middle = Self.index(pulled, piece: Self.straight, along: 0.5)
        #expect(pulled.leftWidth[middle] == TrackGeometry.pinchFloor)
        #expect(abs(pulled.heldLeft[middle] - (0.45 - 5 - TrackGeometry.pinchFloor)) < 0.01)
    }

    @Test("A push that would meet another stretch stops short of it, keeping what room there is")
    func pushStopsShortOfTheNextStretch() {
        let at = TrackBlueprint.Spot(piece: Self.straight, along: 0.5)
        var blueprint = Self.narrow
        #expect(TrackGeometry.validate(blueprint: blueprint) == nil)
        let plain = TrackGeometry(blueprint: blueprint)
        // The inside rail, pushed clean across to the straight opposite.
        blueprint.handles = [.init(side: .left, at: at, offset: 2.5)]
        let pushed = TrackGeometry(blueprint: blueprint)
        let middle = Self.index(pushed, piece: Self.straight, along: 0.5)
        #expect(Self.clearance(pushed) >= TrackGeometry.railClearance - 1e-6)
        #expect(pushed.leftWidth[middle] - plain.leftWidth[middle] > 1.5)
        #expect(pushed.heldLeft[middle] > 0.5)
        // Only the push was given back: the straight opposite is untouched.
        #expect(pushed.rightWidth == plain.rightWidth)
        for i in pushed.samples.indices {
            #expect(pushed.leftWidth[i] >= plain.leftWidth[i] - 1e-12)
        }
    }

    @Test("Handles set close with far-apart pulls meet part way, never leaning past the limit")
    func steepHandlesMeetPartWay() {
        let plain = TrackGeometry(blueprint: Self.blueprint())
        let push = TrackBlueprint.RailHandle(side: .right, at: .init(piece: Self.straight, along: 0.5), offset: 1)
        let pull = TrackBlueprint.RailHandle(side: .right, at: .init(piece: Self.straight, along: 0.54), offset: -0.3)
        let shaped = TrackGeometry(blueprint: Self.blueprint(handles: [push, pull]))
        let pushed = Self.index(shaped, piece: Self.straight, along: 0.5)
        let pulled = Self.index(shaped, piece: Self.straight, along: 0.54)
        #expect(shaped.heldRight[pushed] > 0.05)
        #expect(shaped.heldRight[pulled] < -0.05)
        #expect(shaped.rightWidth[pushed] > plain.rightWidth[pushed])
        #expect(shaped.rightWidth[pulled] < plain.rightWidth[pulled])
        for i in shaped.samples.indices {
            let next = (i + 1) % shaped.samples.count
            #expect(abs(shaped.rightWidth[next] - shaped.rightWidth[i]) <= TrackGeometry.handleLean * shaped.segmentLength[i] + 1e-9)
        }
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

    @Test("Inserting a piece mid-track keeps every mark on its own piece")
    func insertPieceRemapsMarks() {
        var blueprint = Self.blueprint(
            handles: [
                .init(side: .left, at: .init(piece: 1, along: 0.5), offset: 0.1),
                .init(side: .right, at: .init(piece: 4, along: 0.3), offset: -0.2),
            ],
            berms: [
                .init(side: .right, from: .init(piece: 4, along: 0), to: .init(piece: 4, along: 1)),
                .init(side: .left, from: .init(piece: 2, along: 0.5), to: .init(piece: 3, along: 0.5)),
            ]
        )
        let marked = blueprint.pieces[4]
        let added = TrackBlueprint.Piece.straight(1.0, 0.45)
        blueprint.insertPiece(added, at: 3)
        #expect(blueprint.pieces.count == 9)
        #expect(blueprint.pieces[3].id == added.id)
        #expect(blueprint.pieces[5] == marked)
        #expect(blueprint.handles == [
            .init(side: .left, at: .init(piece: 1, along: 0.5), offset: 0.1),
            .init(side: .right, at: .init(piece: 5, along: 0.3), offset: -0.2),
        ])
        #expect(blueprint.berms == [
            .init(side: .right, from: .init(piece: 5, along: 0), to: .init(piece: 5, along: 1)),
            // Painted across the gap, so it runs across the new piece.
            .init(side: .left, from: .init(piece: 2, along: 0.5), to: .init(piece: 4, along: 0.5)),
        ])
        // Appending moves nothing.
        let before = blueprint
        blueprint.insertPiece(.straight(1.0, 0.45), at: blueprint.pieces.count)
        #expect(blueprint.handles == before.handles && blueprint.berms == before.berms)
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

    @Test("A long move never turns a painted berm round the lap")
    func longMoveKeepsBermsOnTheirPieces() {
        let across = TrackBlueprint.BermStretch(side: .left, from: .init(piece: 2, along: 0.5), to: .init(piece: 3, along: 0.5))
        // Dragged far away: each half stays on its own piece.
        var far = Self.blueprint(berms: [across])
        far.movePiece(from: 3, to: 7)
        #expect(far.berms == [
            .init(side: .left, from: .init(piece: 2, along: 0.5), to: .init(piece: 2, along: 1)),
            .init(side: .left, from: .init(piece: 7, along: 0), to: .init(piece: 7, along: 0.5)),
        ])
        // One chevron step past the stretch's own start.
        var step = Self.blueprint(berms: [across])
        step.movePiece(from: 3, to: 2)
        #expect(step.berms == [
            .init(side: .left, from: .init(piece: 2, along: 0), to: .init(piece: 2, along: 0.5)),
            .init(side: .left, from: .init(piece: 3, along: 0.5), to: .init(piece: 3, along: 1)),
        ])
        // Pulled out of the middle of a run: the run closes up behind it.
        let run = TrackBlueprint.BermStretch(side: .right, from: .init(piece: 2, along: 0), to: .init(piece: 4, along: 1))
        var middle = Self.blueprint(berms: [run])
        middle.movePiece(from: 3, to: 7)
        #expect(middle.berms == [
            .init(side: .right, from: .init(piece: 2, along: 0), to: .init(piece: 3, along: 1)),
            .init(side: .right, from: .init(piece: 7, along: 0), to: .init(piece: 7, along: 1)),
        ])
        // And put back, it's the same track it was.
        middle.movePiece(from: 7, to: 3)
        let original = TrackGeometry(blueprint: Self.blueprint(berms: [run]))
        let restored = TrackGeometry(blueprint: middle)
        #expect(restored.bermRight == original.bermRight)
        #expect(restored.rightWidth == original.rightWidth)
        // A run across the line stays one run when something else moves.
        let round = TrackBlueprint.BermStretch(side: .left, from: .init(piece: 6, along: 0.5), to: .init(piece: 1, along: 0.5))
        var other = Self.blueprint(berms: [round])
        other.movePiece(from: 3, to: 4)
        #expect(other.berms == [round])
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
