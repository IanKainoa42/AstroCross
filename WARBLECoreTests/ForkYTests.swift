import Foundation
import Testing
import simd
@testable import WARBLECore

/// The fork Y (Ian 2027-01-01): two Y pieces in the list, and a second road
/// between them that is built, and flown, like any other road.
@Suite struct ForkYTests {
    /// The stock oval with a Y put in after its first piece.
    static func oval(_ second: [TrackBlueprint.Piece]? = nil, left: Bool = false, length: Double = 5) -> TrackBlueprint {
        var blueprint = TrackCatalog.builtInBlueprints.first { $0.id == "oval" }!
        blueprint.insertFork(at: 1, left: left, halfWidth: 0.45, length: length)
        if let second { blueprint.second!.pieces.replaceSubrange(1 ..< blueprint.second!.pieces.count - 1, with: second) }
        return blueprint
    }

    @Test(arguments: ["oval", "soggygram"]) func aYGoesInLikeAnyPieceAndTheLapStillCloses(id: String) throws {
        do {
            var tried = 0, solved = 0
            let plain = TrackCatalog.builtInBlueprints.first { $0.id == id }!
            for index in stride(from: 1, to: plain.pieces.count, by: max(1, plain.pieces.count / 3)) {
                var blueprint = plain
                tried += 1
                guard blueprint.placeFork(at: index, left: index % 2 == 0) != nil else { continue }
                solved += 1
                let long = blueprint.pieces.count
                let track = TrackGeometry(blueprint: blueprint)
                let fork = try #require(track.forks.first)
                let road = try #require(fork.road)
                // The two laps are one road outside the Ys.
                var apart = 0.0
                for (i, sample) in track.samples.enumerated() where sample.arcLength < fork.splitArc - 0.6 || sample.arcLength > fork.joinArc + 0.6 {
                    apart = max(apart, simd_distance(sample.point, road.samples[fork.roadIndex[i]].point))
                }
                #expect(apart < 0.01)
                // Each Y's two roads part, and stay parted, with ground between.
                #expect(fork.mouthIn > 0.3 && fork.mouthOut < fork.totalLength - 0.3)
                // Taking the Y out gives the lap back.
                blueprint.removeFork()
                #expect(blueprint.pieces.count == long - 2 && blueprint.forkRange == nil && blueprint.second == nil)
            }
            #expect(solved == tried && tried >= 3, "\(id): \(solved) of \(tried) places took a Y")
        }
    }

    @Test func roadTwoIsBuiltWithOrdinaryPieces() throws {
        // Every stage of building it is a track that flies: each run back to
        // the Y closes by itself.
        let pieces: [TrackBlueprint.Piece] = [.right(1.0, 60, 0.45), .straight(1.0, 0.6), .left(1.0, 120, 0.5), .straight(1, 0.45), .right(1.0, 60, 0.45)]
        for count in 0 ... pieces.count {
            let blueprint = Self.oval(Array(pieces.prefix(count)))
            #expect(TrackGeometry.validate(blueprint: blueprint) == nil)
            let track = TrackGeometry(blueprint: blueprint)
            let fork = track.forks[0], road = fork.road!
            #expect(fork.problem == nil)
            // No kink anywhere on it.
            for (a, b) in zip(fork.samples, fork.samples.dropFirst()) { #expect(simd_dot(a.tangent, b.tangent) > 0.97) }
            // It wears its own widths.
            if count >= 2 {
                let k = road.sampleIndex(atArcLength: road.arcLength(of: .init(piece: 3, along: 0.5))!)
                #expect(abs(road.leftWidth[k] - 0.6) < 0.02)
            }
        }
    }

    @Test func editsToRoadTwoStayOnRoadTwo() throws {
        let blueprint = Self.oval([.right(1.0, 60, 0.45), .left(1.0, 60, 0.45)])
        var lap = try #require(blueprint.secondRoad)
        #expect(blueprint.settingSecondRoad(lap).pieces == blueprint.pieces)
        #expect(blueprint.settingSecondRoad(lap).second!.pieces == blueprint.second!.pieces)
        // A berm on road 2, a new piece on it, and a piece changed after the Y.
        lap.berms.append(.init(side: .left, from: .init(piece: 2, along: 0), to: .init(piece: 2, along: 1)))
        lap.insertPiece(.straight(0.7, 0.45), at: 3)
        let after = lap.forkRange!.upperBound + 1
        lap.pieces[after].halfWidth = 0.61
        let back = blueprint.settingSecondRoad(lap)
        #expect(back.pieces.count == blueprint.pieces.count)
        #expect(back.pieces[blueprint.forkRange!.upperBound + 1].halfWidth == 0.61)
        #expect(back.berms.count == blueprint.berms.count)
        #expect(back.second!.pieces.count == 5 && back.second!.berms.count == 1 && back.second!.berms[0].from.piece == 1)
        #expect(back.secondRoad!.berms.contains { $0.side == .left && $0.from.piece == 2 })
        // The berm is on road 2 and not on road 1.
        // (Only the lap's own straight changed its width.)
        let track = TrackGeometry(blueprint: back), fork = track.forks[0], road = fork.road!
        let before = TrackGeometry(blueprint: blueprint)
        #expect(before.samples.count == track.samples.count && track.samples.indices.allSatisfy { abs(track.berm(.left, at: $0) - before.berm(.left, at: $0)) < 1e-9 })
        let k = road.sampleIndex(atArcLength: road.arcLength(of: .init(piece: 2, along: 0.5))!)
        #expect(road.berm(.left, at: k) > 0.5)
        // Saved and read back, it is the same track.
        let again = try JSONDecoder().decode(TrackBlueprint.self, from: JSONEncoder().encode(back))
        #expect(again == back)
        #expect(OnlineCourse({ var c = back; c.id = "custom_y"; return c }()) != nil)
    }

    @Test func roadTwoBridgesWhatItCrossesAndSaysWhenItCannot() throws {
        // Over to the far side of road 1 and back.
        let across = TrackGeometry(blueprint: Self.oval([.left(1.0, 90, 0.45), .straight(1.2, 0.45), .right(1.0, 180, 0.45), .straight(1.2, 0.45), .left(1.0, 90, 0.45)])).forks[0]
        #expect(across.problem == nil)
        #expect((across.lift.max() ?? 0) == 1)
        #expect(across.lift.first == 0 && across.lift.last == 0)
        // Laid along road 1: red, with a reason, and never a crash.
        let along = TrackGeometry(blueprint: Self.oval([.left(1.2, 40, 0.45), .right(1.2, 40, 0.45), .straight(3, 0.45)])).forks[0]
        #expect(along.problem != nil && along.blocked.contains(true))
    }

    /// In the middle of the lap, and with its last Y right at the line.
    @Test(arguments: [false, true]) func aFieldRacesBothRoadsOfAY(atTheLine: Bool) throws {
        var blueprint = Self.oval([.right(1.0, 60, 0.45), .straight(1.0, 0.45), .left(1.0, 120, 0.45), .straight(1, 0.45), .right(1.0, 60, 0.45)])
        if atTheLine {
            blueprint = TrackCatalog.builtInBlueprints.first { $0.id == "oval" }!
            blueprint.insertFork(at: blueprint.pieces.count, left: true, halfWidth: 0.45, length: 3)
            #expect(TrackGeometry.validate(blueprint: blueprint) == nil)
        }
        let track = TrackGeometry(blueprint: blueprint)
        let fork = track.forks[0]
        #expect(fork.problem == nil)
        var tuning = TrackTuningSnapshot.defaults
        tuning.rivalCount = 5
        // The field these bounds were set on (stock is 0.3 since b243).
        tuning.carveEdgeBuild = 0.15
        var engine = TrackEngine(track: track, configuration: tuning.configuration, laps: 99, pilots: 1)
        engine.state.phase = .racing
        var last = engine.state.cars.map(\.lapProgress), holds = 0, jumps = 0, hops = 0, second = 0, first = 0
        for tick in 0 ..< 120 * 60 {
            let before = engine.state.cars
            engine.step(input: TrackEngine.paceCommand(track: track, car: engine.state.cars[0], configuration: tuning.configuration, pace: 1.0, tick: engine.state.tick))
            for (i, car) in engine.state.cars.enumerated() {
                if abs(car.lapProgress - before[i].lapProgress) * track.totalLength > 0.3 { jumps += 1 }
                if car.forkBranch == 1 { second += 1 } else { first += 1 }
                if car.forkBranch != before[i].forkBranch, let arc = track.forkArc(atSample: car.sampleIndex),
                   arc > fork.mouthIn + 0.3, arc < fork.mouthOut - 0.3 { hops += 1 }
            }
            if tick % 240 == 239 {
                for (i, car) in engine.state.cars.enumerated() {
                    if !car.wrecked, abs(car.lapProgress - last[i]) * track.totalLength < 0.15 { holds += 1 }
                    last[i] = car.lapProgress
                }
            }
        }
        #expect(holds == 0)
        #expect(jumps == 0)
        #expect(hops == 0)
        #expect(second > 500 && first > 500)
        // Bots wreck on the plain oval too, but the fork must not be where.
        let wrecks = engine.state.cars.filter(\.wrecked).map { $0.lapProgress.truncatingRemainder(dividingBy: 1) * track.totalLength }
        #expect(wrecks.allSatisfy { $0 < fork.splitArc || $0 > fork.joinArc }, "wrecked in the fork: \(wrecks)")
        let laps = engine.state.cars.filter { !$0.wrecked }.map(\.lapProgress)
        #expect(laps.allSatisfy { $0 > 2 }, "\(laps)")
    }

    /// A shared track comes off the wire: a broken Y is turned away or laid
    /// safely, never a hang or a crash on the guest.
    @Test func aBrokenSharedYIsHarmless() throws {
        var good = Self.oval([.right(1.0, 60, 0.45), .straight(1, 0.45), .left(1.0, 60, 0.45)])
        good.id = "custom_y"
        #expect(OnlineCourse(good) != nil)
        // Marks on pieces neither road has.
        var bad = good
        bad.berms.append(.init(side: .left, from: .init(piece: 2, along: 0), to: .init(piece: 400, along: 1)))
        #expect(OnlineCourse(bad) == nil)
        _ = TrackGeometry(blueprint: bad)
        bad = good
        bad.second!.berms = [.init(side: .left, from: .init(piece: -3, along: 0), to: .init(piece: 1, along: 1))]
        #expect(OnlineCourse(bad) == nil)
        // A Y inside road 2.
        bad = good
        bad.second!.pieces.insert(bad.second!.pieces[0], at: 2)
        if TrackGeometry.canSolve(blueprint: bad) { #expect(TrackGeometry(blueprint: bad).forks.first?.road != nil) }
        // No road 2 at all.
        bad = good
        bad.second = nil
        if TrackGeometry.canSolve(blueprint: bad) { _ = TrackGeometry(blueprint: bad) }
        // A ship that says it is somewhere the track is not.
        let track = TrackGeometry(blueprint: good), fork = try #require(track.forks.first), road = try #require(fork.road)
        var car = TrackEngine(track: track, configuration: TrackTuningSnapshot.defaults.configuration, laps: 3, pilots: 1).state.cars[0]
        car.sampleIndex = 16_000
        TrackEngine.takeRoad(&car, fork: fork, road: road, track: track)
        #expect(TrackEngine.aboard(car, track: track) == nil)
    }

    /// Editing road 2 leaves every berm of the rest of the lap as painted,
    /// and putting a Y in leaves the rest of the lap where it was.
    @Test(arguments: TrackCatalog.builtInBlueprints.map(\.id)) func theRestOfTheLapIsLeftAlone(id: String) throws {
        let plain = TrackCatalog.builtInBlueprints.first { $0.id == id }!
        var blueprint = plain
        let placed = blueprint.placeFork(at: 0, left: true) ?? blueprint.placeFork(at: 0, left: false)
        #expect(placed != nil)
        var road = try #require(blueprint.secondRoad)
        #expect(blueprint.settingSecondRoad(road) == blueprint)
        let at = try #require(road.forkRange)
        road.insertPiece(.straight(0.5, 0.4), at: at.upperBound)
        let edited = blueprint.settingSecondRoad(road)
        #expect(edited.berms == blueprint.berms)
        #expect(edited.insideBerms == blueprint.insideBerms)
        #expect(edited.slopes == blueprint.slopes)
        #expect(edited.second!.pieces.count == blueprint.second!.pieces.count + 1)
    }

    /// A track saved with build 239's fork: pairs of turns in the main road.
    /// It opens, and its pairs go with it when a Fork Y takes its place.
    @Test func aForkFromBuild239ComesOutWhole() throws {
        let plain = TrackCatalog.builtInBlueprints.first { $0.id == "oval" }!
        var old: TrackBlueprint?
        for split in 1 ..< plain.pieces.count where old == nil {
            var track = plain
            for (k, piece) in TrackBlueprint.yArm(left: false, halfWidth: 0.5).enumerated() { track.insertPiece(piece, at: split + 1 + k) }
            for (k, piece) in TrackBlueprint.yArm(left: true, halfWidth: 0.5).enumerated() { track.insertPiece(piece, at: split + k) }
            guard TrackGeometry.validate(blueprint: track) == nil else { continue }
            let arm = TrackBlueprint.yArm(left: false, halfWidth: 0.5) + TrackBlueprint.yArm(left: true, halfWidth: 0.5)
            track.forks = [.init(split: .init(piece: split, along: 0), join: .init(piece: split + 4, along: 1), alternate: arm, laid: true)]
            old = track
        }
        var track = try #require(old)
        track = try JSONDecoder().decode(TrackBlueprint.self, from: JSONEncoder().encode(track))
        #expect(track.yFork.split != nil && track.yFork.merge != nil)
        #expect(TrackGeometry(blueprint: track).forks.count == 1)
        #expect(track.withoutFork().pieces.map(\.shape) == plain.pieces.map(\.shape))
        #expect(track.withoutFork().berms.count == plain.berms.count)
        var renewed = track, fresh = plain
        #expect(renewed.placeFork(at: 0, left: true) != nil && fresh.placeFork(at: 0, left: true) != nil)
        #expect(renewed.forks.isEmpty && renewed.pieces.map(\.shape) == fresh.pieces.map(\.shape))
    }

    /// A berm on road 2 dragged out across the joining Y stays one berm
    /// (Ian 2027-01-01: "As I drag it across, it created 20 berms").
    @Test func aBermDraggedAcrossAYStaysOneBerm() throws {
        var course = Self.oval()
        var lap = try #require(course.secondRoad)
        let range = try #require(lap.forkRange)
        let before = lap.berms.count
        lap.berms.append(.init(side: .left, from: .init(piece: range.lowerBound + 1, along: 0.2), to: .init(piece: range.lowerBound + 1, along: 0.8), depth: 0.5))
        let index = lap.berms.count - 1
        func commit() {
            course = course.settingSecondRoad(lap)
            lap = course.keptSecondRoad(lap)
        }
        commit()
        let count = lap.pieces.count
        for (piece, along) in [(range.upperBound, 0.3), (range.upperBound, 0.9), (range.upperBound + 1, 0.2), (range.upperBound + 1, 0.5), (range.upperBound + 1, 0.8)] {
            lap.berms[index].to = .init(piece: piece % count, along: along)
            commit()
            #expect(lap.berms.count == before + 1)
            #expect(lap.berms[index].from == .init(piece: range.lowerBound + 1, along: 0.2))
        }
        // Read back from the saved track it is still one run of berm, parted at most at the Y.
        let fresh = try #require(course.secondRoad)
        #expect(fresh.berms.count <= before + 2)
        #expect(TrackGeometry.validate(blueprint: course) == nil)
        let road = try #require(TrackGeometry(blueprint: course).forks.first?.road)
        // It runs on along the wedge between the roads, and stops where
        // that side becomes the other road's floor.
        func strength(_ along: Double) throws -> Double {
            let arc = try #require(road.arcLength(of: .init(piece: range.upperBound, along: along)))
            return road.bermLeft[road.sampleIndex(atArcLength: arc)]
        }
        let along = try stride(from: 0.0, through: 1.0, by: 0.05).map(strength)
        print("berm along the joining Y:", along.map { String(format: "%.2f", $0) })
        #expect(along.prefix(8).max()! > 0.5)
        #expect(try strength(0.7) == 0)
    }
}
