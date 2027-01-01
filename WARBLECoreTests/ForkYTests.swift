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
            let plain = TrackCatalog.builtInBlueprints.first { $0.id == id }!
            for index in stride(from: 1, to: plain.pieces.count, by: max(1, plain.pieces.count / 3)) {
                var blueprint = plain
                blueprint.insertFork(at: index, left: index % 2 == 0, halfWidth: blueprint.pieces[index].halfWidth)
                guard TrackGeometry.canSolve(blueprint: blueprint) else { continue }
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
                #expect(blueprint.pieces.count == plain.pieces.count + 1 && blueprint.forkRange == nil && blueprint.second == nil)
            }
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

    @Test func aFieldRacesBothRoadsOfAY() throws {
        let track = TrackGeometry(blueprint: Self.oval([.right(1.0, 60, 0.45), .straight(1.0, 0.45), .left(1.0, 120, 0.45), .straight(1, 0.45), .right(1.0, 60, 0.45)]))
        let fork = track.forks[0]
        #expect(fork.problem == nil)
        var tuning = TrackTuningSnapshot.defaults
        tuning.rivalCount = 5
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
        let laps = engine.state.cars.filter { !$0.wrecked }.map(\.lapProgress)
        #expect(laps.allSatisfy { $0 > 2 }, "\(laps)")
    }
}
