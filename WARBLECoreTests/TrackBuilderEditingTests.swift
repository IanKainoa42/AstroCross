import Foundation
import Testing
import simd
@testable import WARBLECore

/// The track builder's editing tools: move vs aim, mirror, duplicate,
/// remix, nudges, undo, and old saves still reading back.
@Suite("Track builder editing")
struct TrackBuilderEditingTests {
    static var solvable: [TrackBlueprint] {
        TrackCatalog.templates.filter { TrackGeometry.validate(blueprint: $0) == nil }
    }

    // MARK: Move vs aim

    @Test("Move mode takes the pin even with an arrow leaving from it")
    func moveModeTakesThePin() {
        let candidates: [(grab: JumpGrab, distance: Double)] = [
            (.aim(rhythm: 0, link: 0), 4),
            (.pin(rhythm: 0, pocket: 0), 6),
        ]
        #expect(JumpGrabResolver.resolve(mode: .move, candidates: candidates) == .pin(rhythm: 0, pocket: 0))
        #expect(JumpGrabResolver.resolve(mode: .aim, candidates: candidates) == .aim(rhythm: 0, link: 0))
    }

    @Test("Each mode ignores the other's handles and lets an empty drag pan")
    func modesIgnoreTheOthersHandles() {
        let pinOnly: [(grab: JumpGrab, distance: Double)] = [(.pin(rhythm: 1, pocket: 2), 3)]
        let aimOnly: [(grab: JumpGrab, distance: Double)] = [(.aim(rhythm: 1, link: 0), 3)]
        #expect(JumpGrabResolver.resolve(mode: .aim, candidates: pinOnly) == nil)
        #expect(JumpGrabResolver.resolve(mode: .move, candidates: aimOnly) == nil)
        let far: [(grab: JumpGrab, distance: Double)] = [(.pin(rhythm: 0, pocket: 0), JumpGrabResolver.pinReach + 1)]
        #expect(JumpGrabResolver.resolve(mode: .move, candidates: far) == nil)
    }

    @Test("The nearest handle wins")
    func nearestWins() {
        let candidates: [(grab: JumpGrab, distance: Double)] = [
            (.pin(rhythm: 0, pocket: 0), 20),
            (.pin(rhythm: 0, pocket: 1), 9),
            (.pin(rhythm: 2, pocket: 0), 30),
        ]
        #expect(JumpGrabResolver.resolve(mode: .move, candidates: candidates) == .pin(rhythm: 0, pocket: 1))
    }

    @Test("An arrow is grabbed by its head and outer shaft, never its launch end on the pin")
    func arrowGrabSkipsTheLaunch() {
        let launch = SIMD2<Double>(100, 100), tip = SIMD2<Double>(160, 100)
        #expect(JumpGrabResolver.aimDistance(touch: tip, launch: launch, tip: tip) == 0)
        #expect(JumpGrabResolver.aimDistance(touch: [140, 105], launch: launch, tip: tip) == 5)
        // Right on the launch: only as near as the knob, out of reach.
        let atLaunch = JumpGrabResolver.aimDistance(touch: launch, launch: launch, tip: tip)
        #expect(atLaunch == 60)
        #expect(atLaunch > JumpGrabResolver.knobReach)
    }

    @Test("A finger's angle round the launch reads as heading off the road")
    func headingFromFinger() {
        // Road running right (angle 0). Screen y is down: a finger above
        // the road (negative angle) is toward the left rail.
        #expect(TrackBlueprint.ThrowAim.heading(roadAngle: 0, fingerAngle: 0) == 0)
        #expect(abs(TrackBlueprint.ThrowAim.heading(roadAngle: 0, fingerAngle: -.pi / 4) - 45) < 1e-9)
        #expect(abs(TrackBlueprint.ThrowAim.heading(roadAngle: 0, fingerAngle: .pi / 6) + 30) < 1e-9)
        // Wraps into -180...180 across the seam.
        let wrapped = TrackBlueprint.ThrowAim.heading(roadAngle: .pi * 0.9, fingerAngle: -.pi * 0.9)
        #expect(abs(wrapped + 36) < 1e-9)
        // The knob sits where the finger pulls it: length and strength round-trip.
        for strength in [0.12, 0.35, 0.5, 0.8, 1.0] {
            let length = TrackBlueprint.ThrowAim.arrowLength(strength: strength)
            #expect(abs(TrackBlueprint.ThrowAim.strength(arrowLength: length) - strength) < 1e-9)
        }
        #expect(TrackBlueprint.ThrowAim.strength(arrowLength: 10) == 1)
        #expect(TrackBlueprint.ThrowAim.strength(arrowLength: 0) == 0.12)
    }

    @Test("Nudging an aim turns it in 5° steps and stays in range")
    func nudgingAnAim() {
        let aim = TrackBlueprint.ThrowAim(heading: 20, strength: 0.5)
        #expect(aim.nudged(degrees: 5) == .init(heading: 25, strength: 0.5))
        #expect(aim.nudged(strength: 0.05) == .init(heading: 20, strength: 0.55))
        #expect(aim.nudged(degrees: 500).heading == TrackBlueprint.Rhythm.maxThrowHeading)
        #expect(aim.nudged(degrees: -500).heading == -TrackBlueprint.Rhythm.maxThrowHeading)
        #expect(aim.nudged(strength: 5).strength == 1)
        #expect(aim.nudged(strength: -5).strength == 0.1)
    }

    @Test("Nudging a pin slides it along the lap and wraps past the line")
    func nudgingAPin() throws {
        let blueprint = try #require(Self.solvable.first)
        let track = TrackGeometry(blueprint: blueprint)
        let rhythm = TrackBlueprint.Rhythm(pockets: [track.spot(atArcLength: 0.05), track.spot(atArcLength: 1.0)])
        let back = try #require(rhythm.nudgingPocket(0, by: -0.15, on: track))
        let arc = try #require(track.arcLength(of: back.pockets[0]))
        #expect(abs(arc - (track.totalLength - 0.1)) < 1e-6)
        let on = try #require(rhythm.nudgingPocket(1, by: 0.25, on: track))
        #expect(abs(try #require(track.arcLength(of: on.pockets[1])) - 1.25) < 1e-6)
        #expect(rhythm.nudgingPocket(5, by: 1, on: track) == nil)
    }

    // MARK: Mirror

    @Test("A mirrored track still closes, as long, and mirrors back")
    func mirrorClosesAndReturns() {
        let tracks = Self.solvable
        #expect(!tracks.isEmpty)
        for blueprint in tracks {
            let mirrored = blueprint.mirrored()
            #expect(TrackGeometry.validate(blueprint: mirrored) == nil, "\(blueprint.id) mirrored won't solve")
            #expect(mirrored.mirrored() == blueprint, "\(blueprint.id) doesn't mirror back")
            guard TrackGeometry.canSolve(blueprint: mirrored) else { continue }
            let a = TrackGeometry(blueprint: blueprint).totalLength
            let b = TrackGeometry(blueprint: mirrored).totalLength
            #expect(abs(a - b) / a < 0.01, "\(blueprint.id): \(a) vs \(b)")
        }
    }

    @Test("Mirroring reflects the road across the start heading")
    func mirrorReflectsTheRoad() throws {
        let blueprint = try #require(Self.solvable.first { !$0.pieces.contains { $0.shape.uTurnLeft != nil } })
        let plain = TrackGeometry(blueprint: blueprint)
        let flipped = TrackGeometry(blueprint: blueprint.mirrored())
        #expect(plain.samples.count == flipped.samples.count)
        for index in stride(from: 0, to: plain.samples.count, by: max(1, plain.samples.count / 40)) {
            let p = plain.samples[index].point, q = flipped.samples[index].point
            #expect(abs(p.x - q.x) < 1e-6 && abs(p.y + q.y) < 1e-6)
        }
    }

    @Test("Mirroring swaps every mark's rail and turns every pull and throw")
    func mirrorSwapsMarks() {
        let spot = TrackBlueprint.Spot(piece: 0, along: 0.5)
        var blueprint = TrackBlueprint(
            id: "m", name: "m", blurb: "",
            pieces: [.left(1, 90, 0.4, .teeth(side: .left, spacing: 0.3, depth: 0.05)), .hairpin(left: true, 0.4), .bankTurn(left: false, 0.4)],
            handles: [.init(side: .left, at: spot, offset: 0.1)],
            berms: [.init(side: .right, from: spot, to: spot, hold: 1.4)],
            rhythms: [.init(pockets: [spot, .init(piece: 1, along: 0.2)], startSide: .left, throwAims: [.init(heading: 30, strength: 0.5)])],
            insideLines: [.init(points: [.init(at: spot, across: 0.3), .init(at: spot, across: -0.2)])],
            islands: [.init(at: spot, across: 0.4)],
            slopes: [.init(side: .left, from: spot, to: spot, angle: 70)],
            pads: [.init(at: spot, across: -0.5, angle: 180)]
        )
        blueprint.scenery = Scenery(landmarks: [.init(kind: .planet, x: 2, y: 3, turn: 0.5)])
        let m = blueprint.mirrored()
        #expect(m.pieces[0].shape == .arc(radius: 1, degrees: -90))
        #expect(m.pieces[0].warble == .teeth(side: .right, spacing: 0.3, depth: 0.05))
        #expect(m.pieces[1].shape == .hairpin(left: false))
        #expect(m.pieces[2].shape == .bankTurn(left: true))
        #expect(m.pieces.map(\.id) == blueprint.pieces.map(\.id))
        #expect(m.handles[0].side == .right && m.handles[0].offset == 0.1)
        #expect(m.berms[0].side == .left && m.berms[0].hold == 1.4)
        #expect(m.rhythms[0].startSide == .right)
        #expect(m.rhythms[0].throwAims == [.init(heading: -30, strength: 0.5)])
        #expect(m.insideLines[0].points.map(\.across) == [-0.3, 0.2])
        #expect(m.islands[0].across == -0.4)
        #expect(m.slopes[0].side == .right && m.slopes[0].angle == -70)
        #expect(m.pads[0].across == 0.5 && m.pads[0].angle == 180)
        #expect(m.scenery?.landmarks[0].y == -3 && m.scenery?.landmarks[0].x == 2 && m.scenery?.landmarks[0].turn == -0.5)
    }

    // MARK: Duplicate

    @Test("Duplicating a piece puts a fresh copy after it and keeps marks on their pieces")
    func duplicateAPiece() {
        var blueprint = TrackBlueprint(
            id: "d", name: "d", blurb: "",
            pieces: [.flex(0.4), .left(1, 90, 0.5), .straight(2, 0.4), .flex(0.4)],
            handles: [.init(side: .left, at: .init(piece: 2, along: 0.5), offset: 0.1)],
            berms: [.init(side: .right, from: .init(piece: 1, along: 0), to: .init(piece: 1, along: 1))]
        )
        let original = blueprint.pieces[1]
        let at = blueprint.duplicatePiece(at: 1)
        #expect(at == 2)
        #expect(blueprint.pieces.count == 5)
        #expect(blueprint.pieces[2] == original)
        #expect(blueprint.pieces[2].id != original.id)
        #expect(blueprint.pieces[1].id == original.id)
        // The handle that was on piece 2 is on that piece still, now #3.
        #expect(blueprint.handles[0].at.piece == 3)
        #expect(blueprint.berms[0].from.piece == 1 && blueprint.berms[0].to.piece == 1)
    }

    @Test("A flex straight cannot be duplicated")
    func flexWontDuplicate() {
        var blueprint = TrackBlueprint(id: "f", name: "f", blurb: "", pieces: [.flex(0.4), .left(1, 180, 0.4), .flex(0.4), .left(1, 180, 0.4)])
        #expect(!blueprint.canDuplicatePiece(at: 0))
        #expect(blueprint.duplicatePiece(at: 0) == nil)
        #expect(blueprint.duplicatePiece(at: 9) == nil)
        #expect(blueprint.pieces.count == 4)
    }

    // MARK: Remix

    @Test("A remix is repeatable, keeps every turn, and some seed still closes")
    func remixIsRepeatable() throws {
        let blueprint = try #require(Self.solvable.first)
        let a = blueprint.remixed(seed: 7, intensity: 0.5)
        let b = blueprint.remixed(seed: 7, intensity: 0.5)
        #expect(a == b)
        #expect(a != blueprint)
        #expect(a.pieces.map(\.id) == blueprint.pieces.map(\.id))
        for (old, new) in zip(blueprint.pieces, a.pieces) {
            switch (old.shape, new.shape) {
            case let (.arc(_, d0), .arc(_, d1)): #expect(d0 == d1)
            case (.straight, .straight), (.flex, .flex), (.hairpin, .hairpin), (.bankTurn, .bankTurn): break
            default: Issue.record("remix changed a piece's kind")
            }
        }
        #expect(blueprint.remixed(seed: 1, intensity: 0) == blueprint)
        let closes = (1 ... 12).contains { TrackGeometry.validate(blueprint: blueprint.remixed(seed: UInt64($0), intensity: 0.3)) == nil }
        #expect(closes)
    }

    @Test("Randomized throws stay inside the dial")
    func randomThrows() throws {
        var blueprint = try #require(Self.solvable.first)
        blueprint.rhythms = [.init(piece: 0, count: 3, toss: 0.3), .init(piece: 1, count: 2)]
        let thrown = blueprint.randomizingThrows(seed: 42)
        #expect(thrown == blueprint.randomizingThrows(seed: 42))
        for rhythm in thrown.rhythms {
            let aims = try #require(rhythm.throwAims)
            #expect(aims.count == rhythm.count - 1)
            for aim in aims {
                #expect(abs(aim.heading) <= TrackBlueprint.Rhythm.maxThrowHeading)
                #expect(aim.strength >= 0.12 && aim.strength <= 1)
            }
        }
    }

    // MARK: Undo

    @Test("Undo and redo walk the history; a burst of changes is one step")
    func undoHistory() {
        var history = EditHistory<Int>(coalesceWindow: 0.5)
        history.record(from: 0, to: 1, at: 0)
        // A drag: many changes close together.
        history.record(from: 1, to: 2, at: 0.1)
        history.record(from: 2, to: 3, at: 0.2)
        history.record(from: 3, to: 4, at: 2)
        #expect(history.undoStack == [0, 3])
        #expect(history.undo(from: 4) == 3)
        #expect(history.undo(from: 3) == 0)
        #expect(history.undo(from: 0) == nil)
        #expect(history.redo(from: 0) == 3)
        #expect(history.redo(from: 3) == 4)
        #expect(history.redo(from: 4) == nil)
        // A fresh change after undo drops the redo branch.
        _ = history.undo(from: 4)
        history.record(from: 3, to: 9, at: 10)
        #expect(!history.canRedo)
        #expect(history.undo(from: 9) == 3)
    }

    @Test("breakCoalescing splits steps, no-op changes record nothing, and the stack is capped")
    func undoEdges() {
        var history = EditHistory<Int>(coalesceWindow: 10, limit: 3)
        history.record(from: 0, to: 0, at: 0)
        #expect(!history.canUndo)
        history.record(from: 0, to: 1, at: 0)
        history.breakCoalescing()
        history.record(from: 1, to: 2, at: 0.1)
        #expect(history.undoStack == [0, 1])
        for value in 2 ..< 10 {
            history.breakCoalescing()
            history.record(from: value, to: value + 1, at: Double(value))
        }
        #expect(history.undoStack.count == 3)
        #expect(history.undoStack.last == 9)
        history.reset()
        #expect(!history.canUndo && !history.canRedo)
    }

    @Test("Undo restores a whole blueprint after a mirror and a duplicate")
    func undoBlueprint() throws {
        let start = try #require(Self.solvable.first)
        var history = EditHistory<TrackBlueprint>()
        var blueprint = start
        let mirrored = blueprint.mirrored()
        history.record(from: blueprint, to: mirrored, at: 0)
        blueprint = mirrored
        var duplicated = blueprint
        let index = try #require(duplicated.pieces.indices.first { duplicated.canDuplicatePiece(at: $0) })
        duplicated.duplicatePiece(at: index)
        history.record(from: blueprint, to: duplicated, at: 5)
        blueprint = duplicated
        let first = history.undo(from: blueprint)
        blueprint = try #require(first)
        #expect(blueprint == mirrored)
        let second = history.undo(from: blueprint)
        blueprint = try #require(second)
        #expect(blueprint == start)
    }

    // MARK: Old saves

    @Test("A track saved before pins, aims and the new tools still reads, mirrors and saves")
    func oldSaveStillReads() throws {
        let json = """
        {
          "id": "custom-old", "name": "Old Loop", "blurb": "",
          "pieces": [
            {"halfWidth": 0.45, "raised": false, "shape": {"flex": {}}},
            {"halfWidth": 0.45, "raised": false, "shape": {"arc": {"degrees": 180, "radius": 1.2}}},
            {"halfWidth": 0.45, "raised": false, "shape": {"flex": {}}},
            {"halfWidth": 0.45, "raised": false, "shape": {"arc": {"degrees": 180, "radius": 1.2}}, "warble": {"berm": {"side": 1, "depth": 0.1}}}
          ],
          "rhythms": [{"piece": 0, "count": 3, "depth": 0.25, "toss": 0.4}]
        }
        """
        let blueprint = try JSONDecoder().decode(TrackBlueprint.self, from: Data(json.utf8))
        #expect(blueprint.handles.isEmpty && blueprint.berms.isEmpty && blueprint.scenery == nil)
        #expect(blueprint.rhythms.count == 1)
        #expect(blueprint.rhythms[0].count == 3)
        #expect(blueprint.rhythms[0].throwAims == nil)
        #expect(blueprint.rhythms[0].toss == 0.4)
        let mirrored = blueprint.mirrored()
        #expect(mirrored.pieces[3].warble == .berm(side: .left, depth: 0.1))
        #expect(mirrored.rhythms[0].throwAims == nil)
        let round = try JSONDecoder().decode(TrackBlueprint.self, from: JSONEncoder().encode(mirrored))
        #expect(round == mirrored)
        #expect(round.mirrored() == blueprint)
    }
}
