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

/// Handle reach, rhythm sections and painted inside berms.
@Suite("Rhythm and reach")
struct RhythmTests {
    static let straight = RailFeelTests.straight
    static func blueprint() -> TrackBlueprint { ShapingTests.blueprint() }
    static func index(_ track: TrackGeometry, piece: Int, along: Double) -> Int {
        ShapingTests.index(track, piece: piece, along: along)
    }

    @Test("A longer reach carries a handle's bulge further along the rail, a shorter one tucks it in")
    func reachShapesTheBulge() {
        let at = TrackBlueprint.Spot(piece: Self.straight, along: 0.5)
        let plain = TrackGeometry(blueprint: Self.blueprint())
        var short = Self.blueprint()
        short.handles = [.init(side: .right, at: at, offset: 0.2, reach: 0.4)]
        var long = Self.blueprint()
        long.handles = [.init(side: .right, at: at, offset: 0.2, reach: 2.5)]
        let tight = TrackGeometry(blueprint: short)
        let wide = TrackGeometry(blueprint: long)
        let centre = tight.arcLength(of: at)!
        // Both put the rail where it was asked at the handle.
        let middle = Self.index(tight, piece: Self.straight, along: 0.5)
        #expect(abs(tight.rightWidth[middle] - plain.rightWidth[middle] - 0.2) < 0.01)
        #expect(abs(wide.rightWidth[middle] - plain.rightWidth[middle] - 0.2) < 0.01)
        // A unit along, the tight one is back on the piece; the wide one is still well out.
        let beyond = tight.sampleIndex(atArcLength: centre + 1.0)
        #expect(abs(tight.rightWidth[beyond] - plain.rightWidth[beyond]) < 0.01)
        #expect(wide.rightWidth[beyond] - plain.rightWidth[beyond] > 0.1)
        // And the wide one never leans steeper than the tight one anywhere.
        func steepest(_ track: TrackGeometry) -> Double {
            track.samples.indices.map { i in
                abs(track.rightWidth[(i + 1) % track.samples.count] - track.rightWidth[i]) / max(track.segmentLength[i], 1e-9)
            }.max() ?? 0
        }
        #expect(steepest(wide) < steepest(tight))
    }

    @Test func landingBlend() throws {
        var blueprint = Self.blueprint()
        var rhythm = TrackBlueprint.Rhythm(piece: Self.straight, count: 3)
        rhythm.setLandingBlend(0.5, for: 0)
        rhythm.setLandingBlend(2, for: 2)
        let data = try JSONEncoder().encode(rhythm)
        let saved = try JSONDecoder().decode(TrackBlueprint.Rhythm.self, from: data)
        #expect(saved == rhythm)
        blueprint.rhythms = [saved]
        let track = TrackGeometry(blueprint: blueprint)
        for pin in track.rhythmPockets {
            let values = (-3 ... 3).compactMap { track.jumpZone(pin.side, at: pin.sampleIndex + $0).lean }
            #expect(values.count == 7)
            #expect(values.first == [0.5, 0, 1][pin.pocket])
            #expect(values == values.sorted())
        }
        rhythm.removePocket(at: 1)
        #expect(rhythm.landingBlend(for: 1) == 1)
    }

    @Test("A triple lays three clear approaches on alternating rails")
    func tripleLaysPockets() {
        var blueprint = Self.blueprint()
        blueprint.rhythms = [.init(piece: Self.straight, count: 3, startSide: .left, depth: 0.25, width: 1.2)]
        let plain = TrackGeometry(blueprint: Self.blueprint())
        let track = TrackGeometry(blueprint: blueprint)
        #expect(track.rhythmHandles.count == 3)
        #expect(track.rhythmHandles.map(\.side) == [.left, .right, .left])
        for (pocket, centre) in TrackBlueprint.Rhythm.centres(count: 3).enumerated() {
            let i = Self.index(track, piece: Self.straight, along: centre)
            let side: RailSide = pocket.isMultiple(of: 2) ? .left : .right
            let out = side == .left ? track.leftWidth[i] - plain.leftWidth[i] : track.rightWidth[i] - plain.rightWidth[i]
            let other = side == .left ? track.rightWidth[i] - plain.rightWidth[i] : track.leftWidth[i] - plain.leftWidth[i]
            #expect(abs(out - 0.25) < 0.02, "pocket \(pocket) bulges its rail")
            #expect(abs(other) < 0.02, "pocket \(pocket) leaves the other rail")
            #expect(track.jumpZone(side, at: i).lean != nil)
            #expect(track.berm(side, at: i) == 0)
            #expect(!track.isBermed(side == .left ? .right : .left, at: i))
        }
        // Between pockets, neither rail is bermed: the pilot has to hop.
        let between = Self.index(track, piece: Self.straight, along: 1.0 / 3)
        #expect(!track.isBermed(.left, at: between) && !track.isBermed(.right, at: between))
        #expect(ShapingTests.clearance(track) > 0)
        // Old saves with the berm switch off have the same jump zones.
        blueprint.rhythms[0].bermed = false
        let bare = TrackGeometry(blueprint: blueprint)
        #expect(bare.leftWidth == track.leftWidth)
        #expect(bare.jumpZones == track.jumpZones)
        #expect(track.overlapsJump(.left, from: track.totalLength - 0.01, to: track.samples[track.rhythmPockets[0].sampleIndex].arcLength))
        #expect(!bare.bermLeft.contains { $0 > 0 } && !bare.bermRight.contains { $0 > 0 })
    }

    @Test("Pockets are pins: slid anywhere, across pieces, their sides alternate in lap order")
    func pocketsArePins() {
        var blueprint = Self.blueprint()
        // Listed out of order and spread over the corner and the straight after it.
        blueprint.rhythms = [.init(pockets: [
            .init(piece: Self.straight, along: 0.6),
            .init(piece: Self.straight - 1, along: 0.5),
            .init(piece: Self.straight, along: 0.2),
        ], startSide: .left, depth: 0.2, width: 0.8)]
        let track = TrackGeometry(blueprint: blueprint)
        let pockets = track.rhythmPockets.sorted { $0.sampleIndex < $1.sampleIndex }
        #expect(pockets.map(\.pocket) == [1, 2, 0])
        #expect(pockets.map(\.side) == [.left, .right, .left])
        let plain = TrackGeometry(blueprint: Self.blueprint())
        let second = Self.index(track, piece: Self.straight, along: 0.2)
        #expect(abs(track.rightWidth[second] - plain.rightWidth[second] - 0.2) < 0.02)
        #expect(track.jumpZone(.right, at: second).lean != nil)
        #expect(track.berm(.right, at: second) == 0)
        // A quad is four.
        blueprint.rhythms = [.init(piece: Self.straight, count: 4)]
        #expect(TrackGeometry(blueprint: blueprint).rhythmPockets.map(\.side) == [.left, .right, .left, .right])
    }

    @Test("Throw links follow lap order and launch from the lip toward the next pin")
    func throwLinksUseLapOrderAndLip() {
        var blueprint = Self.blueprint()
        blueprint.rhythms = [.init(
            pockets: [
                .init(piece: Self.straight, along: 0.85),
                .init(piece: Self.straight, along: 0.15),
                .init(piece: Self.straight, along: 0.45),
            ],
            startSide: .left,
            throwAims: [
                .init(heading: 30, strength: 0.5),
                .init(heading: 36, strength: 0.68),
            ]
        )]
        let track = TrackGeometry(blueprint: blueprint)
        let order = track.rhythmPocketsInLapOrder(0)
        #expect(order.count == 3)
        // Lap order is road order (increasing arc length), not the order the
        // pockets were authored in (0.85, 0.15, 0.45 along the straight).
        let roadOrder = order.sorted { track.samples[$0.sampleIndex].arcLength < track.samples[$1.sampleIndex].arcLength }.map(\.pocket)
        #expect(order.map(\.pocket) == roadOrder)
        #expect(order.map(\.pocket) != [0, 1, 2])
        let from = order[1]
        let to = order[2]
        let ramp = TrackEngine.throwRampSamples(on: track, from: from, to: to)
        #expect(ramp != nil)
        guard let ramp else { return }
        let pinArc = track.samples[from.sampleIndex].arcLength
        let lipArc = track.samples[ramp.exit].arcLength
        var ahead = lipArc - pinArc
        if ahead < 0 { ahead += track.totalLength }
        #expect(ahead > 0.02, "Launch must sit on the lip past the pin, not on the approach")
        #expect(track.toss[ramp.exit]?.landing == to.sampleIndex)
    }

    @Test("Each throw aim sizes only its launch pocket")
    func throwAimsSizePocketsIndependently() {
        var blueprint = Self.blueprint()
        blueprint.rhythms = [.init(
            piece: Self.straight,
            count: 3,
            throwAims: [
                .init(heading: 20, strength: 0.25),
                .init(heading: 45, strength: 0.9),
            ]
        )]
        let plain = TrackGeometry(blueprint: Self.blueprint())
        let track = TrackGeometry(blueprint: blueprint)
        let pins = track.rhythmPockets.sorted { $0.sampleIndex < $1.sampleIndex }
        #expect(pins.count == 3)
        func bulge(at pocket: TrackGeometry.RhythmPocket) -> Double {
            let index = pocket.sampleIndex
            let side = pocket.side
            let out = side == .left ? track.leftWidth[index] - plain.leftWidth[index] : track.rightWidth[index] - plain.rightWidth[index]
            return out
        }
        let soft = bulge(at: pins[0])
        let hard = bulge(at: pins[1])
        #expect(soft < hard - 0.05, "A stronger later throw must not shrink an earlier pocket")
    }

    @Test("Throw aims set pitch on the laid toss without legacy depth tuning")
    func throwAimsDriveTossPitch() {
        var blueprint = Self.blueprint()
        blueprint.rhythms = [.init(
            pockets: [
                .init(piece: Self.straight, along: 0.3),
                .init(piece: Self.straight, along: 0.7),
            ],
            throwAims: [.init(heading: 40, strength: 0.8)]
        )]
        let track = TrackGeometry(blueprint: blueprint)
        let tosses = track.toss.compactMap { $0 }
        #expect(tosses.contains { abs($0.pitch - 40 * .pi / 180) < 0.02 })
        #expect(tosses.contains { abs($0.strength - 0.8) < 0.02 })
    }

    @Test("Squishy berms lay a squish sample the ship can read")
    func squishyBermsLay() {
        var blueprint = Self.blueprint()
        blueprint.berms = [.init(
            side: .left,
            from: .init(piece: Self.straight, along: 0.2),
            to: .init(piece: Self.straight, along: 0.8),
            hold: 1.4,
            squish: 0.6
        )]
        let track = TrackGeometry(blueprint: blueprint)
        let index = Self.index(track, piece: Self.straight, along: 0.5)
        #expect(track.bermSquish(.left, at: index) > 0.4)
        #expect(track.bermHoldScale(.left, at: index) > 1.2)
    }

    @Test("Duplicating a rhythm shifts every pocket forward by its lap span")
    func duplicatingShiftsPockets() {
        var blueprint = Self.blueprint()
        blueprint.rhythms = [.init(pockets: [
            .init(piece: Self.straight, along: 0.25),
            .init(piece: Self.straight, along: 0.75),
        ], toss: 0.4)]
        let track = TrackGeometry(blueprint: blueprint)
        let duplicate = track.duplicating(blueprint.rhythms[0])
        let order = track.lapOrder(of: blueprint.rhythms[0])
        let shift = order[1].at - order[0].at
        let dupOrder = track.lapOrder(of: duplicate)
        #expect(dupOrder.count == 2)
        #expect(abs(dupOrder[0].at - (order[0].at + shift)) < 0.05)
        #expect(abs(dupOrder[1].at - (order[1].at + shift)) < 0.05)
        #expect(duplicate.toss == 0.4)
        #expect(duplicate.depth == blueprint.rhythms[0].depth)
    }

    @Test("Resizing a rhythm adds pins after the last at its own spacing and drops them off the end")
    func resizingKeepsSpacing() {
        var blueprint = Self.blueprint()
        blueprint.rhythms = [.init(pockets: [
            .init(piece: Self.straight, along: 0.3),
            .init(piece: Self.straight, along: 0.1),
        ])]
        let track = TrackGeometry(blueprint: blueprint)
        let quad = track.resizing(blueprint.rhythms[0], to: 4)
        let arcs = track.lapOrder(of: quad).map(\.at)
        #expect(arcs.count == 4)
        let gaps = zip(arcs.dropFirst(), arcs).map { $0 - $1 }
        #expect(gaps.allSatisfy { abs($0 - gaps[0]) < 0.02 }, "gaps \(gaps)")
        #expect(Array(quad.pockets.prefix(2)) == blueprint.rhythms[0].pockets)
        let double = track.resizing(quad, to: 2)
        #expect(double.pockets == blueprint.rhythms[0].pockets)
        #expect(track.resizing(quad, to: 9).count == 4)
    }

    @Test("A chicane pulls the other rail in opposite each pocket, so no straight line runs through")
    func chicaneClosesTheStraightLine() {
        var blueprint = Self.blueprint()
        blueprint.rhythms = [.init(piece: Self.straight, count: 2, startSide: .left, depth: 0.2, width: 1.2)]
        let open = TrackGeometry(blueprint: blueprint)
        blueprint.rhythms[0].chicane = 1
        let closed = TrackGeometry(blueprint: blueprint)
        let ship = TrackConfiguration().shipRadius
        // Across the rhythm, the band a ship can hold without steering.
        func straightBand(_ track: TrackGeometry) -> Double {
            let from = Self.index(track, piece: Self.straight, along: 0.25)
            let to = Self.index(track, piece: Self.straight, along: 0.75)
            let low = (from ... to).map { -track.rightWidth[$0] + ship }.max()!
            let high = (from ... to).map { track.leftWidth[$0] - ship }.min()!
            return high - low
        }
        #expect(straightBand(open) > 0)
        #expect(straightBand(closed) < 0)
        // The other rail comes in to the floor, opposite the pocket, and half a chicane half way.
        let first = Self.index(closed, piece: Self.straight, along: 0.25)
        #expect(abs(closed.rightWidth[first] - TrackGeometry.chicaneFloor) < 0.01)
        blueprint.rhythms[0].chicane = 0.5
        let half = TrackGeometry(blueprint: blueprint)
        #expect(abs(half.rightWidth[first] - (0.45 + TrackGeometry.chicaneFloor) / 2) < 0.01)
        #expect(ShapingTests.clearance(closed) > 0)
    }

    @Test("A drawn inside line runs where it was drawn across the road")
    func drawnInsideLine() {
        var blueprint = Self.blueprint()
        blueprint.insideLines = [.init(points: [
            .init(at: .init(piece: Self.straight, along: 0.2), across: 0.5),
            .init(at: .init(piece: Self.straight, along: 0.8), across: -0.5),
        ])]
        let track = TrackGeometry(blueprint: blueprint)
        let start = Self.index(track, piece: Self.straight, along: 0.2)
        let middle = Self.index(track, piece: Self.straight, along: 0.5)
        let end = Self.index(track, piece: Self.straight, along: 0.8)
        #expect(track.centerBerm(at: middle) > 0.99)
        #expect(abs(track.centerOffset(at: start) - 0.5 * track.leftWidth[start]) < 0.01)
        #expect(abs(track.centerOffset(at: middle)) < 0.01)
        #expect(abs(track.centerOffset(at: end) + 0.5 * track.rightWidth[end]) < 0.01)
        var edited = blueprint.paintingInsideBerms(from: track)
        edited.insideLines.remove(at: 0)
        #expect(edited.insideBerms == [])
        #expect(!TrackGeometry(blueprint: edited).centerBerm.contains { $0 > 0 })
        // Drawn backwards, it is the same line.
        blueprint.insideLines[0].points.reverse()
        #expect(TrackGeometry(blueprint: blueprint).centerOffset == track.centerOffset)
        // Nothing drawn, nothing held.
        #expect(!TrackGeometry(blueprint: Self.blueprint()).centerBerm.contains { $0 > 0 })
    }

    @Test("Two inside lines side by side both hold, each nearest its own")
    func sideBySideInsideLines() {
        var blueprint = Self.blueprint()
        blueprint.insideLines = [-0.4, 0.4].map { across in
            .init(points: [
                .init(at: .init(piece: Self.straight, along: 0.2), across: across),
                .init(at: .init(piece: Self.straight, along: 0.8), across: across),
            ])
        }
        let track = TrackGeometry(blueprint: blueprint)
        let middle = Self.index(track, piece: Self.straight, along: 0.5)
        let left = 0.4 * track.leftWidth[middle], right = -0.4 * track.rightWidth[middle]
        let nearLeft = track.insideLane(near: left + 0.02, at: middle)
        let nearRight = track.insideLane(near: right - 0.02, at: middle)
        #expect(abs((nearLeft?.offset ?? 0) - left) < 0.01)
        #expect(abs((nearRight?.offset ?? 0) - right) < 0.01)
        #expect(nearLeft?.lane != nearRight?.lane)
        #expect((nearLeft?.strength ?? 0) > 0.99 && (nearRight?.strength ?? 0) > 0.99)
        // One line alone reads the same lane as before.
        #expect(TrackGeometry(blueprint: Self.blueprint()).insideLane(near: 0, at: middle) == nil)
    }

    @Test("A shakily drawn inside line still runs smooth")
    func drawnInsideLineIsSmooth() {
        var blueprint = Self.blueprint()
        // A zigzag scrawled every 0.05 from rail to rail.
        blueprint.insideLines = [.init(points: (0 ... 12).map { step in
            .init(at: .init(piece: Self.straight, along: 0.2 + 0.05 * Double(step)), across: step % 2 == 0 ? 0.6 : -0.6)
        })]
        let track = TrackGeometry(blueprint: blueprint)
        let from = Self.index(track, piece: Self.straight, along: 0.3)
        let to = Self.index(track, piece: Self.straight, along: 0.7)
        for index in from + 1 ... to {
            #expect(abs(track.centerOffset(at: index) - track.centerOffset(at: index - 1)) < 0.02)
            // Rail to rail every 0.05 averages out to the middle.
            #expect(abs(track.centerOffset(at: index)) < 0.02)
        }
    }

    @Test("An island stands where it is set, as long and wide as asked")
    func islandBlock() {
        var blueprint = Self.blueprint()
        blueprint.islands = [.init(at: .init(piece: Self.straight, along: 0.5), across: 0.4, length: 1.0, width: 0.1)]
        let track = TrackGeometry(blueprint: blueprint)
        #expect(track.blocks.count == 1)
        let block = track.blocks[0]
        let middle = Self.index(track, piece: Self.straight, along: 0.5)
        let sample = track.samples[middle]
        let expected = sample.point + sample.normal * 0.4 * track.leftWidth[middle]
        #expect(simd_length(block.closest(to: expected) - expected) < 0.02)
        #expect(abs(block.radius - 0.05) < 1e-9)
        let spine = simd_length(block.spine.first! - block.spine.last!)
        #expect(abs(spine - 0.9) < 0.05)
    }

    @Test("A rhythm moves with its piece and goes with it")
    func rhythmFollowsItsPiece() {
        var blueprint = Self.blueprint()
        blueprint.rhythms = [.init(piece: Self.straight, count: 2)]
        blueprint.insertPiece(.straight(1, 0.45), at: 0)
        #expect(blueprint.rhythms[0].pockets.map(\.piece) == [Self.straight + 1, Self.straight + 1])
        blueprint.movePiece(from: Self.straight + 1, to: 1)
        #expect(blueprint.rhythms[0].pockets.map(\.piece) == [1, 1])
        blueprint.removePiece(at: 0)
        #expect(blueprint.rhythms[0].pockets.map(\.piece) == [0, 0])
        blueprint.removePiece(at: 0)
        #expect(blueprint.rhythms.isEmpty)
    }

    @Test("A painted inside berm holds where it's painted; a track without any keeps the drawn ones")
    func insideBermsPaint() {
        let cornerBerm = RailFeelTests.cornerBerm
        var legacy = Self.blueprint()
        legacy.berms = [cornerBerm]
        let drawn = TrackGeometry(blueprint: legacy)
        #expect(drawn.centerBerm.contains { $0 > 0.99 })
        // Painting them on explicitly lands them where they were drawn.
        let painted = legacy.paintingInsideBerms(from: drawn)
        #expect(painted.insideBerms?.count == 1)
        let same = TrackGeometry(blueprint: painted)
        let drawnRuns = drawn.insideBermRuns()
        let paintedRuns = same.insideBermRuns()
        #expect(drawnRuns.count == 1 && paintedRuns.count == 1)
        #expect(abs(drawnRuns[0].start - paintedRuns[0].start) < 0.1)
        #expect(abs(drawnRuns[0].end - paintedRuns[0].end) < 0.1)
        // Once painted, the rail berm draws nothing of its own down the middle.
        var bare = legacy
        bare.insideBerms = []
        #expect(!TrackGeometry(blueprint: bare).centerBerm.contains { $0 > 0 })
        // And one down a straight holds there, eased in like a rail berm.
        var straight = Self.blueprint()
        straight.insideBerms = [.init(side: .left, from: .init(piece: Self.straight, along: 0.2), to: .init(piece: Self.straight, along: 0.8))]
        let held = TrackGeometry(blueprint: straight)
        #expect(held.centerBerm(at: Self.index(held, piece: Self.straight, along: 0.5)) > 0.99)
        // It swells Silk over what was painted, never a flat-topped plateau.
        let quarter = held.centerBerm(at: Self.index(held, piece: Self.straight, along: 0.3))
        #expect(quarter > 0.05 && quarter < 0.9, "\(quarter)")
        #expect(held.centerBerm(at: Self.index(held, piece: Self.straight, along: 0.05)) == 0)
        #expect(held.centerBerm(at: Self.index(held, piece: Self.straight, along: 0.95)) == 0)
        #expect(held.bermLeft == TrackGeometry(blueprint: Self.blueprint()).bermLeft)
    }

    @Test("Reach, rhythms and inside berms round-trip, and an old save reads without them")
    func roundTrip() throws {
        var blueprint = Self.blueprint()
        blueprint.handles = [.init(side: .left, at: .init(piece: 4, along: 0.25), offset: 0.1, reach: 2)]
        blueprint.rhythms = [.init(piece: 6, count: 3, startSide: .right, depth: 0.3, width: 0.9, bermed: false)]
        blueprint.insideBerms = [.init(side: .left, from: .init(piece: 1, along: 0.2), to: .init(piece: 1, along: 0.8))]
        let data = try JSONEncoder().encode(blueprint)
        let back = try JSONDecoder().decode(TrackBlueprint.self, from: data)
        #expect(back == blueprint)
        let old = try JSONDecoder().decode([TrackBlueprint].self, from: Data(ShapingTests.fixture.utf8))[0]
        #expect(old.insideBerms == nil && old.rhythms.isEmpty)
        #expect(old.handles.allSatisfy { $0.reach == nil })
        // A rhythm saved before pockets were pins reads back spread along its piece.
        let legacy = try JSONDecoder().decode(
            TrackBlueprint.Rhythm.self,
            from: Data(#"{"piece":6,"count":3,"startSide":1,"depth":0.3,"width":0.9,"bermed":false}"#.utf8)
        )
        #expect(legacy == .init(piece: 6, count: 3, startSide: .right, depth: 0.3, width: 0.9, bermed: false))
        #expect(legacy.chicane == 0 && legacy.toss == 0)
        // Pins, chicanes, tosses, drawn lines and islands all come back.
        var full = Self.blueprint()
        full.rhythms = [.init(pockets: [.init(piece: 4, along: 0.9), .init(piece: 5, along: 0.3)], chicane: 0.1, toss: 0.7)]
        full.insideLines = [.init(points: [.init(at: .init(piece: 4, along: 0.1), across: 0.5), .init(at: .init(piece: 4, along: 0.6), across: -0.2)])]
        full.islands = [.init(at: .init(piece: 6, along: 0.5), across: 0.3, length: 0.8, width: 0.12)]
        #expect(try JSONDecoder().decode(TrackBlueprint.self, from: JSONEncoder().encode(full)) == full)
        // A save without rhythms carries no key for them.
        var plain = Self.blueprint()
        plain.rhythms = []
        #expect(!String(decoding: try JSONEncoder().encode(plain), as: UTF8.self).contains("rhythms"))
    }
}
