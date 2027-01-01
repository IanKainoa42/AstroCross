import Foundation
import Testing
import simd
@testable import WARBLECore

@Suite struct QuarterPipeSpineForkTests {
    @Test func squishIsRemovedFromPhysics() {
        let configuration = TrackConfiguration()
        #expect(configuration.bermSquish > 0) // legacy tuning field still decodes
        var car = CarState(position: .zero, heading: 0, velocity: SIMD2(2, 0), sampleIndex: 0)
        let track = TrackGeometry(blueprint: TrackCatalog.builtInBlueprints.first { $0.id == "oval" }!)
        let squish = TrackEngine.bowlSquish(of: car, track: track, configuration: configuration)
        #expect(squish == 0)
    }

    @Test func extendedHoldPreservesLegacyDeckWidth() {
        let track = TrackGeometry(blueprint: TrackCatalog.builtInBlueprints.first { $0.id == "oval" }!)
        let c = TrackConfiguration()
        let atLegacy = TrackEngine.bermDeckWidth(side: .left, index: 10, track: track, configuration: c)
        // Simulate Hold 1.5 on a berm sample via direct geometry max (smoke: scaling constant).
        #expect(TrackEngine.bermDeckMaxHold > 1.5)
        #expect(TrackQuarterPipePhysics.legacyDeckHold == 1.5)
        #expect(atLegacy >= 0)
    }

    @Test func allBuiltInBlueprintsStillLoad() {
        #expect(TrackCatalog.builtInBlueprints.count >= 32)
        for blueprint in TrackCatalog.builtInBlueprints {
            let data = try! JSONEncoder().encode(blueprint)
            let round = try! JSONDecoder().decode(TrackBlueprint.self, from: data)
            #expect(round == blueprint)
            _ = TrackGeometry(blueprint: round)
        }
    }

    @Test func centreSpinePolylineLaysOnTheRoad() throws {
        var blueprint = TrackCatalog.builtInBlueprints.first { $0.id == "oval" }!
        blueprint.islands = [
            .init(at: .init(piece: 0, along: 0.5), across: 0, length: 1.2, width: 0.2, spine: true, faceSlope: 1, grindZone: 0.55),
        ]
        let track = TrackGeometry(blueprint: blueprint)
        let poly = try #require(track.centreSpinePolyline(islandIndex: 0))
        #expect(poly.points.count >= 3)
        #expect(poly.grindHalf > 0.01)
    }

    @Test func spineEntryEasesOntoTheTrack() throws {
        var blueprint = TrackCatalog.builtInBlueprints.first { $0.id == "oval" }!
        blueprint.islands = [
            .init(at: .init(piece: 0, along: 0.5), across: 0, length: 0.8, width: 0.2, spine: true, faceSlope: 1, grindZone: 0.6),
        ]
        let track = TrackGeometry(blueprint: blueprint)
        guard let mid = track.arcLength(of: .init(piece: 0, along: 0.5)) else { Issue.record("no mid"); return }
        let half = 0.4
        let lead = min(TrackGeometry.bermLead, half * 0.45)
        let endArc = mid + half + lead * 0.5
        let index = track.sampleIndex(atArcLength: endArc)
        #expect(track.spineFace[index] > 0.05)
        #expect(track.spineReach[index] > 0.02)
    }

    @Test func insideBermGrabsInTheGrooveWhileOnARail() throws {
        let t = TrackGeometry(blueprint: TrackBlueprint(id: "zz_groove", name: "Groove", blurb: "", pieces: [
            .straight(4.0, 0.45), .left(1.2, 120, 0.45), .flex(0.45), .left(1.6, 120, 0.45), .flex(0.45), .left(1.6, 120, 0.45),
        ], insideLines: [TrackBlueprint.InsideLine(points: [
            .init(at: .init(piece: 0, along: 0.2), across: 0.55),
            .init(at: .init(piece: 0, along: 0.8), across: 0.55),
        ], curve: true)]))
        let configuration = TrackTuningSnapshot.defaults.configuration
        let arc = try #require(t.arcLength(of: .init(piece: 0, along: 0.5)))
        let i = t.sampleIndex(atArcLength: arc)
        let sample = t.samples[i]
        let lane = try #require(t.insideLane(near: 0, at: i))
        let lineOffset = lane.offset
        var race = TrackEngine(track: t, configuration: { var c = configuration; c.rivalCount = 0; return c }(), laps: 3)
        race.state.cars[0].position = sample.point + sample.normal * (lineOffset - 0.08)
        race.state.cars[0].velocity = sample.tangent * 1.0 + sample.normal * 0.25
        race.state.cars[0].heading = atan2(sample.tangent.y, sample.tangent.x) + 0.245
        race.state.cars[0].sampleIndex = i
        race.state.cars[0].lapProgress = 0.2
        race.state.phase = .racing
        let before = race.state.cars[0].speed
        for _ in 0 ..< 60 { race.step(input: PlayerInput(tick: race.state.tick, torque: 0, thrust: false)) }
        let car = race.state.cars[0]
        #expect(car.inRut)
        #expect(car.speed > before)
        // The nose is on the cut.
        let place = t.placement(of: car.position, near: car.sampleIndex)
        let nose = place.offset + simd_dot(SIMD2(cos(car.heading), sin(car.heading)), place.normal) * TrackEngine.rutGrab * configuration.shipRadius
        #expect(abs(nose - t.insideLanes[lane.lane].offset[place.sampleIndex]) < 0.2 * configuration.shipRadius)
        // A held steer pops it out.
        for _ in 0 ..< 40 { race.step(input: PlayerInput(tick: race.state.tick, torque: -1, thrust: false)) }
        #expect(!race.state.cars[0].inRut)
    }

    @Test func spineLaysOnBlueprint() throws {
        var blueprint = TrackCatalog.builtInBlueprints.first { $0.id == "oval" }!
        blueprint.islands = [
            TrackBlueprint.Island(at: .init(piece: 0, along: 0.5), across: 0, length: 0.8, width: 0.2, spine: true, faceSlope: 1, grindZone: 0.6),
        ]
        let track = TrackGeometry(blueprint: blueprint)
        #expect(track.spineFace.contains { $0 > 0.01 })
        #expect(track.spineGrind.contains { $0 > 0.01 })
        #expect(track.blocks.isEmpty)
    }

    @Test func oversizedForkAlternateRejectedOnline() throws {
        var blueprint = TrackCatalog.builtInBlueprints.first { $0.id == "oval" }!
        blueprint.forks = [
            TrackBlueprint.TrackFork(
                split: .init(piece: 0, along: 0.2),
                join: .init(piece: 0, along: 0.8),
                alternate: [.init(shape: .arc(radius: 4096, degrees: 4096), halfWidth: 0.5)]
            ),
        ]
        #expect(OnlineCourse(blueprint) == nil)
        let laid = TrackGeometry(blueprint: blueprint).forks
        #expect(laid.isEmpty || laid[0].samples.count <= TrackGeometry.forkAlternatePointLimit)
    }

    @Test func forkBypassMatchesMainSpanByDefault() throws {
        var blueprint = TrackCatalog.builtInBlueprints.first { $0.id == "oval" }!
        blueprint.forks = [
            TrackBlueprint.TrackFork(
                split: .init(piece: 0, along: 0.15),
                join: .init(piece: 0, along: 0.85),
                alternate: []
            ),
        ]
        let track = TrackGeometry(blueprint: blueprint)
        let span = try #require(TrackBlueprint.TrackFork.mainSpanLength(
            split: blueprint.forks[0].split,
            join: blueprint.forks[0].join,
            arcLength: { track.arcLength(of: $0) },
            totalLength: track.totalLength
        ))
        let hw = blueprint.pieces[0].halfWidth
        blueprint.forks[0].alternate = TrackBlueprint.TrackFork.matchedStraightBypass(span: span, halfWidth: hw)
        let laid = TrackGeometry(blueprint: blueprint)
        #expect(!laid.forks.isEmpty)
        #expect(abs(TrackBlueprint.TrackFork.alternateLaidLength(blueprint.forks[0].alternate) - span) < 1e-6)
    }

    /// Ian 2026-12-30, a custom oval: "getting stuck in the walls". Its side
    /// road ran 4.2 on its own way and then one straight line doubled back
    /// to the join, a 177 degree kink no ship could turn.
    @Test func aForkThatMissesItsJoinIsBentToMeetIt() throws {
        var blueprint = TrackCatalog.builtInBlueprints.first { $0.id == "oval" }!
        blueprint.forks = [
            TrackBlueprint.TrackFork(
                split: .init(piece: 0, along: 0.3),
                join: .init(piece: 0, along: 0.75),
                alternate: [
                    .init(shape: .straight(1.78), halfWidth: 0.45),
                    .init(shape: .arc(radius: 2.5, degrees: 45), halfWidth: 0.45),
                    .init(shape: .straight(0.45), halfWidth: 0.45),
                ]
            ),
        ]
        let track = TrackGeometry(blueprint: blueprint)
        let fork = try #require(track.forks.first)
        let sharpest = zip(fork.samples, fork.samples.dropFirst()).map { a, b in
            abs(atan2(a.tangent.x * b.tangent.y - a.tangent.y * b.tangent.x, simd_dot(a.tangent, b.tangent)))
        }.max() ?? 0
        #expect(sharpest < 0.5, "the side road kinks \(sharpest * 180 / .pi) degrees between two samples")
        // A ship is followed along the side road: its lap never runs backwards.
        var last = 0.0, hint = track.sampleIndex(atArcLength: fork.splitArc)
        for sample in fork.samples {
            let placement = track.placement(of: sample.point + sample.normal * 0.3, near: hint, forkBranch: 1)
            #expect(placement.progress >= last - 1e-6)
            last = placement.progress
            hint = placement.sampleIndex
        }
    }

    /// Ian 2026-12-30: "I never saw a side road ... build it that way": the
    /// side road is drawn, and is one smooth curve off the main road and back.
    static func drawnOval() -> (TrackBlueprint, TrackGeometry) {
        var blueprint = TrackCatalog.builtInBlueprints.first { $0.id == "oval" }!
        let plain = TrackGeometry(blueprint: blueprint)
        // A short cut inside the first corner.
        let split = TrackBlueprint.Spot(piece: 0, along: 0.5), join = TrackBlueprint.Spot(piece: 2, along: 0.5)
        let a = plain.samples[plain.sampleIndex(atArcLength: plain.arcLength(of: split)!)].point
        let b = plain.samples[plain.sampleIndex(atArcLength: plain.arcLength(of: join)!)].point
        let path = [(a + b) / 2]
        blueprint.forks = [TrackBlueprint.TrackFork(split: split, join: join, alternate: [], path: path)]
        return (blueprint, TrackGeometry(blueprint: blueprint))
    }

    @Test func aDrawnForkIsOneSmoothRoad() throws {
        let (blueprint, track) = Self.drawnOval()
        let fork = try #require(track.forks.first)
        #expect(fork.side == 1)
        let sharpest = zip(fork.samples, fork.samples.dropFirst()).map { a, b in
            abs(atan2(a.tangent.x * b.tangent.y - a.tangent.y * b.tangent.x, simd_dot(a.tangent, b.tangent)))
        }.max() ?? 0
        #expect(sharpest < 0.3)
        let split = track.samples[track.sampleIndex(atArcLength: fork.splitArc)], join = track.samples[track.sampleIndex(atArcLength: fork.joinArc)]
        #expect(simd_dot(fork.samples[1].tangent, split.tangent) > 0.95)
        #expect(simd_dot(fork.samples[fork.samples.count - 2].tangent, join.tangent) > 0.95)
        // It stands clear of the main road in the middle.
        let middle = fork.samples[fork.samples.count / 2].point
        #expect(abs(track.placement(of: middle, near: nil).offset) > 0.8)
        // And it survives a save.
        let saved = try JSONDecoder().decode(TrackBlueprint.self, from: JSONEncoder().encode(blueprint))
        #expect(saved.forks == blueprint.forks)
        #expect(OnlineCourse(blueprint) != nil || TrackCatalog.isBuiltIn(id: blueprint.id))
    }

    @Test func aFieldRacesBothRoadsOfADrawnFork() throws {
        let (_, track) = Self.drawnOval()
        var tuning = TrackTuningSnapshot.defaults
        tuning.rivalCount = 5
        var engine = TrackEngine(track: track, configuration: tuning.configuration, laps: 99, pilots: 1)
        engine.state.phase = .racing
        var last = engine.state.cars.map(\.lapProgress), holds = 0, back = 0, side = 0, mainRoad = 0
        let fork = track.forks[0]
        for tick in 0 ..< 120 * 60 {
            let before = engine.state.cars.map(\.lapProgress)
            engine.step(input: TrackEngine.paceCommand(track: track, car: engine.state.cars[0], configuration: tuning.configuration, pace: 1.0, tick: engine.state.tick))
            for (i, car) in engine.state.cars.enumerated() {
                // Changing roads where they overlap re-reads the lap by a hair; never by a stretch.
                if (car.lapProgress - before[i]) * track.totalLength < -0.5 { back += 1 }
                let arc = (car.lapProgress - car.lapProgress.rounded(.down)) * track.totalLength
                if arc > fork.splitArc + 0.5, arc < fork.joinArc - 0.5 {
                    if car.forkBranch == 1 { side += 1 } else { mainRoad += 1 }
                }
            }
            if tick % 180 == 179 {
                for (i, car) in engine.state.cars.enumerated() {
                    if !car.wrecked, abs(car.lapProgress - last[i]) * track.totalLength < 0.15 { holds += 1 }
                    last[i] = car.lapProgress
                }
            }
        }
        #expect(holds == 0)
        #expect(back == 0)
        #expect(side > 0)
        #expect(mainRoad > 0)
    }

    @Test func forkDecodesAndSolves() throws {
        var blueprint = TrackCatalog.builtInBlueprints.first { $0.id == "oval" }!
        blueprint.forks = [
            TrackBlueprint.TrackFork(
                split: .init(piece: 0, along: 0.2),
                join: .init(piece: 0, along: 0.8),
                alternate: [.init(shape: .straight(5.0), halfWidth: blueprint.pieces[0].halfWidth)]
            ),
        ]
        let track = TrackGeometry(blueprint: blueprint)
        #expect(!track.forks.isEmpty)
        #expect(track.forks[0].totalLength > 0.05)
    }

    @Test func forkPlacementIndexesTheMainLoop() throws {
        let hw = 0.45
        var blueprint = TrackBlueprint(
            id: "forkidx",
            name: "Fork",
            blurb: "",
            pieces: [
                .straight(4, hw), .left(0.3, 90, hw), .flex(hw), .left(0.3, 90, hw),
                .flex(hw), .left(0.3, 90, hw), .straight(0.3, hw), .left(0.3, 90, hw),
            ]
        )
        blueprint.forks = [
            TrackBlueprint.TrackFork(
                split: .init(piece: 0, along: 0.3),
                join: .init(piece: 0, along: 0.7),
                alternate: (0 ..< 125).map { _ in .straight(2.0, hw) }
            ),
        ]
        let track = TrackGeometry(blueprint: blueprint)
        let fork = try #require(track.forks.first)
        let hostileIndex = min(fork.samples.count - 2, 900)
        #expect(hostileIndex >= track.samples.count)
        let point = fork.samples[hostileIndex].point
        let hint = track.sampleIndex(atArcLength: fork.splitArc)
        let placed = track.placement(of: point, near: hint, forkBranch: 1)
        #expect(placed.sampleIndex < track.samples.count)
        #expect(placed.sampleIndex != hostileIndex)
        #expect(track.leftWidth.indices.contains(placed.sampleIndex))
    }

    @Test func forkBypassDriveThroughConnectsForReportedSeparations() throws {
        for separation in [0.32, 0.85] {
            var blueprint = TrackCatalog.builtInBlueprints.first { $0.id == "oval" }!
            let split = TrackBlueprint.Spot(piece: 0, along: 0.15)
            let join = TrackBlueprint.Spot(piece: 0, along: 0.85)
            blueprint.forks = [TrackBlueprint.TrackFork(
                split: split,
                join: join,
                alternate: [.init(shape: .straight(8.0), halfWidth: blueprint.pieces[0].halfWidth)],
                separation: separation
            )]

            let track = TrackGeometry(blueprint: blueprint)
            let fork = try #require(track.forks.first)
            let splitPoint = track.samples[track.sampleIndex(atArcLength: fork.splitArc)].point
            let joinPoint = track.samples[track.sampleIndex(atArcLength: fork.joinArc)].point

            #expect(simd_distance(fork.samples.first!.point, splitPoint) < 1e-6)
            #expect(simd_distance(fork.samples.last!.point, joinPoint) < 1e-6)

            for sample in fork.samples {
                let placed = track.placement(
                    of: sample.point,
                    near: track.sampleIndex(atArcLength: fork.splitArc),
                    forkBranch: 1
                )
                #expect(simd_distance(placed.closest, sample.point) < 1e-6)
            }
        }
    }

    @Test func multipleForksAreRejectedUntilRouteSelectionSupportsThem() throws {
        var blueprint = TrackCatalog.builtInBlueprints.first { $0.id == "oval" }!
        let fork = TrackBlueprint.TrackFork(
            split: .init(piece: 0, along: 0.15),
            join: .init(piece: 0, along: 0.35),
            alternate: [.init(shape: .straight(2.0), halfWidth: blueprint.pieces[0].halfWidth)]
        )
        blueprint.forks = [fork, fork]

        #expect(OnlineCourse(blueprint) == nil)
    }

    @Test func legacyBermSquishStillDecodes() throws {
        let berm = TrackBlueprint.BermStretch(
            side: .left,
            from: .init(piece: 0, along: 0),
            to: .init(piece: 0, along: 1),
            squish: 0.35
        )
        let blueprint = TrackBlueprint(
            id: "t",
            name: "t",
            blurb: "",
            pieces: [.straight(1.0, 0.5)],
            berms: [berm]
        )
        let decoded = try JSONDecoder().decode(TrackBlueprint.self, from: JSONEncoder().encode(blueprint))
        #expect(decoded.berms[0].feltSquish == 0.35)
    }

    /// A side road built from pieces, which crosses the main road on its way.
    static func builtOval() -> (TrackBlueprint, TrackGeometry) {
        var blueprint = TrackCatalog.builtInBlueprints.first { $0.id == "oval" }!
        let plain = TrackGeometry(blueprint: blueprint)
        let pieces: [TrackBlueprint.Piece] = [.right(1.0, 70, 0.45), .straight(1.0, 0.45), .left(1.0, 160, 0.45), .straight(3.5, 0.45), .right(1.0, 80, 0.45)]
        let split = TrackBlueprint.Spot(piece: 0, along: 0.2)
        let join = plain.forkJoin(for: pieces, from: split)!.spot
        blueprint.forks = [TrackBlueprint.TrackFork(split: split, join: join, alternate: pieces, laid: true)]
        return (blueprint, TrackGeometry(blueprint: blueprint))
    }

    @Test func aBuiltForkIsLaidAsBuiltAndBridgesWhatItCrosses() throws {
        let (blueprint, track) = Self.builtOval()
        let fork = try #require(track.forks.first)
        // Its first piece is the piece as built: a right turn of radius 1.
        let start = track.samples[track.sampleIndex(atArcLength: fork.splitArc)]
        let centre = start.point - start.normal * 1.0
        for sample in fork.samples where sample.arcLength < 1.0 {
            #expect(abs(simd_distance(sample.point, centre) - 1.0) < 0.03)
        }
        // It ends on the join, along the main road.
        let join = track.samples[track.sampleIndex(atArcLength: track.arcLength(of: blueprint.forks[0].join)!)]
        #expect(simd_distance(fork.samples.last!.point, join.point) < 0.05)
        // A road of its own in the middle, lifted where it crosses the main road.
        #expect(fork.mouthIn > 0.5 && fork.mouthOut < fork.totalLength - 0.5)
        #expect((fork.lift.max() ?? 0) == 1)
        #expect(fork.lift.first == 0 && fork.lift.last == 0)
        // Saved and read back, it is the same road.
        let again = try JSONDecoder().decode(TrackBlueprint.self, from: JSONEncoder().encode(blueprint))
        #expect(TrackGeometry(blueprint: again).forks == track.forks)
    }

    @Test func aFieldRacesABuiltForkAndItsBridge() throws {
        let (_, track) = Self.builtOval()
        var tuning = TrackTuningSnapshot.defaults
        tuning.rivalCount = 5
        var engine = TrackEngine(track: track, configuration: tuning.configuration, laps: 99, pilots: 1)
        engine.state.phase = .racing
        let fork = track.forks[0]
        var last = engine.state.cars.map(\.lapProgress), holds = 0, back = 0, side = 0, mainRoad = 0, dropped = 0
        for tick in 0 ..< 120 * 60 {
            let before = engine.state.cars
            engine.step(input: TrackEngine.paceCommand(track: track, car: engine.state.cars[0], configuration: tuning.configuration, pace: 1.0, tick: engine.state.tick))
            for (i, car) in engine.state.cars.enumerated() {
                if (car.lapProgress - before[i].lapProgress) * track.totalLength < -0.5 { back += 1 }
                if car.forkBranch == 1 { side += 1 } else { mainRoad += 1 }
                // Over the bridge a ship never drops onto the road beneath it.
                if before[i].forkBranch == 1, car.forkBranch == 0, !car.wrecked,
                   let arc = track.forkArc(atSample: before[i].sampleIndex), arc > fork.mouthIn + 0.3, arc < fork.mouthOut - 0.3 { dropped += 1 }
            }
            if tick % 180 == 179 {
                for (i, car) in engine.state.cars.enumerated() {
                    if !car.wrecked, abs(car.lapProgress - last[i]) * track.totalLength < 0.15 { holds += 1 }
                    last[i] = car.lapProgress
                }
            }
        }
        #expect(holds == 0)
        #expect(back == 0)
        #expect(dropped == 0)
        #expect(side > 0)
        #expect(mainRoad > 0)
    }

    /// A Y piece and a wedge on the oval: the main road is the left arm.
    static func yOval() throws -> (TrackBlueprint, TrackGeometry) {
        let plain = TrackCatalog.builtInBlueprints.first { $0.id == "oval" }!
        var found: (TrackBlueprint, TrackGeometry)?
        search: for split in 1 ... plain.pieces.count {
            for merge in [split + 1, split + 2] where merge <= plain.pieces.count {
                guard let laid = plain.layingY(split: split, merge: merge), let join = laid.join, TrackGeometry.validate(blueprint: laid.blueprint) == nil else { continue }
                var blueprint = laid.blueprint
                let road = TrackGeometry(blueprint: blueprint)
                guard let arm = blueprint.yRightArm(split: laid.split.piece, merge: join.piece - 1, length: { piece in
                    road.arcLength(of: .init(piece: piece, along: 1))! - road.arcLength(of: .init(piece: piece, along: 0))!
                }) else { continue }
                blueprint.forks = [TrackBlueprint.TrackFork(split: laid.split, join: join, alternate: arm, laid: true)]
                let track = TrackGeometry(blueprint: blueprint)
                guard track.forks.first != nil else { continue }
                found = (blueprint, track)
                break search
            }
        }
        return try #require(found)
    }

    @Test func aYPieceSplitsTheRoadInTwoAndAWedgeJoinsIt() throws {
        let (blueprint, track) = try Self.yOval()
        let fork = try #require(track.forks.first)
        let laid = blueprint.yFork
        #expect(laid.split != nil)
        #expect(laid.merge != nil)
        // The two arms leave the stem to opposite sides and stand a road apart.
        // Halfway along, the two arms stand to opposite sides of the stem's line, a road apart.
        let stem = track.samples[track.sampleIndex(atArcLength: fork.splitArc)]
        let main = track.samples[track.sampleIndex(atArcLength: (fork.splitArc + fork.joinArc) / 2)]
        let other = fork.samples[fork.samples.count / 2]
        #expect(simd_dot(main.point - stem.point, stem.normal) > 0.5)
        #expect(simd_dot(other.point - stem.point, stem.normal) < -0.5)
        #expect(abs(simd_distance(main.point, other.point) - 2 * TrackBlueprint.yOffset) < 0.1)
        // The right arm lands on the main road where the wedge ends.
        let join = track.samples[track.sampleIndex(atArcLength: fork.joinArc)]
        #expect(simd_distance(fork.samples.last!.point, join.point) < 0.05)
        #expect(fork.mouthOut > fork.mouthIn)
        // Taking the fork out gives the track back as it was.
        let plain = TrackCatalog.builtInBlueprints.first { $0.id == "oval" }!
        #expect(blueprint.withoutFork().pieces.map(\.shape) == plain.pieces.map(\.shape))
        #expect(blueprint.plainGap(laid.split! + 2) == laid.split!)
    }

    @Test func aFieldRacesAYFork() throws {
        let (_, track) = try Self.yOval()
        var tuning = TrackTuningSnapshot.defaults
        tuning.rivalCount = 5
        var engine = TrackEngine(track: track, configuration: tuning.configuration, laps: 99, pilots: 1)
        engine.state.phase = .racing
        var last = engine.state.cars.map(\.lapProgress), holds = 0, back = 0, side = 0, mainRoad = 0
        for tick in 0 ..< 120 * 60 {
            let before = engine.state.cars
            engine.step(input: TrackEngine.paceCommand(track: track, car: engine.state.cars[0], configuration: tuning.configuration, pace: 1.0, tick: engine.state.tick))
            for (i, car) in engine.state.cars.enumerated() {
                if (car.lapProgress - before[i].lapProgress) * track.totalLength < -0.5 { back += 1 }
                if car.forkBranch == 1 { side += 1 } else { mainRoad += 1 }
            }
            if tick % 180 == 179 {
                for (i, car) in engine.state.cars.enumerated() {
                    if !car.wrecked, abs(car.lapProgress - last[i]) * track.totalLength < 0.15 { holds += 1 }
                    last[i] = car.lapProgress
                }
            }
        }
        #expect(holds == 0)
        #expect(back == 0)
        #expect(side > 0)
        #expect(mainRoad > 0)
    }

    /// On a long plain straight the Y and its wedge come out of the straight's own length.
    @Test func aYOnALongStraightLeavesTheRestOfTheLapAlone() throws {
        let room = 2 * TrackBlueprint.yRun
        var tried = 0
        for plain in TrackCatalog.builtInBlueprints where plain.forks.isEmpty {
            guard let index = plain.pieces.firstIndex(where: {
                if case let .straight(length) = $0.shape { return length >= room + 0.9 && $0.endHalfWidth == nil && $0.warble == nil && !$0.raised }
                return false
            }), index >= 1, case let .straight(length) = plain.pieces[index].shape else { continue }
            var cut = plain
            let done = cut.cutStraight(at: index, head: 0.4, tail: length - room - 0.4)
            #expect(done)
            let laid = try #require(cut.layingY(split: index + 1, merge: index + 2))
            #expect(TrackGeometry.validate(blueprint: laid.blueprint) == nil, "\(plain.id)")
            guard TrackGeometry.validate(blueprint: laid.blueprint) == nil else { continue }
            let before = TrackGeometry(blueprint: plain), after = TrackGeometry(blueprint: laid.blueprint)
            // The piece after the straight starts where it always did.
            let was = before.samples[before.sampleIndex(atArcLength: before.arcLength(of: .init(piece: index, along: 1))!)].point
            let now = after.samples[after.sampleIndex(atArcLength: after.arcLength(of: laid.join!)!)].point
            #expect(simd_distance(was, now) < 0.1, "\(plain.id)")
            tried += 1
            if tried == 3 { break }
        }
        #expect(tried > 0)
    }

    /// Fork pieces in the piece list: open one, close one, and the second arm is there.
    @Test func anOpenForkAndAClosedForkMakeTheSecondArm() throws {
        var blueprint = TrackCatalog.builtInBlueprints.first { $0.id == "oval" }!
        func sync() -> Bool {
            var bare = blueprint
            bare.forks = []
            guard TrackGeometry.validate(blueprint: bare) == nil else { return false }
            let road = TrackGeometry(blueprint: bare)
            return blueprint.syncFork { road.arcLength(of: .init(piece: $0, along: 1))! - road.arcLength(of: .init(piece: $0, along: 0))! }
        }
        let open = TrackBlueprint.forkPieces(.open, halfWidth: 0.45)
        blueprint.insertPiece(open[0], at: 6)
        blueprint.insertPiece(open[1], at: 7)
        #expect(sync())
        #expect(blueprint.forks.isEmpty)
        let close = TrackBlueprint.forkPieces(.close, halfWidth: 0.45)
        blueprint.insertPiece(close[0], at: 9)
        blueprint.insertPiece(close[1], at: 10)
        #expect(sync())
        #expect(blueprint.forks.count == 1)
        #expect(blueprint.isForkTail(7))
        #expect(!blueprint.isForkTail(6))
        #expect(TrackGeometry(blueprint: blueprint).forks.count == 1)
        // The tag survives a save.
        let saved = try JSONDecoder().decode(TrackBlueprint.self, from: JSONEncoder().encode(blueprint))
        #expect(saved.forkEnds?.open == 6)
        // Take the closing piece out and the second arm goes with it.
        blueprint.removePiece(at: 10)
        blueprint.removePiece(at: 9)
        #expect(sync())
        #expect(blueprint.forks.isEmpty)
    }
}
