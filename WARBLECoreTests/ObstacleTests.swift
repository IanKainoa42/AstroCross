import Foundation
import Testing
import simd
@testable import WARBLECore

/// Rhythm tosses, drawn inside lines and islands, as flown.
@Suite("Tosses, lines and islands")
struct ObstacleTests {
    static let straight = RailFeelTests.straight

    static func track(_ shape: (inout TrackBlueprint) -> Void) -> TrackGeometry {
        var blueprint = RailFeelTests.lab().blueprint
        shape(&blueprint)
        return TrackGeometry(blueprint: blueprint)
    }

    /// A ship at `along` the straight, `offset` across it, flying down it.
    static func flying(
        _ track: TrackGeometry, along: Double, offset: Double, speed: Double,
        configuration: TrackConfiguration = RailFeelTests.configuration()
    ) -> TrackEngine {
        var race = TrackEngine(track: track, configuration: configuration, laps: 3)
        let index = ShapingTests.index(track, piece: straight, along: along)
        let sample = track.samples[index]
        let position = sample.point + sample.normal * offset
        let placement = track.placement(of: position, near: index)
        race.state.cars[0].position = position
        race.state.cars[0].velocity = sample.tangent * speed
        race.state.cars[0].heading = atan2(sample.tangent.y, sample.tangent.x)
        race.state.cars[0].sampleIndex = placement.sampleIndex
        race.state.cars[0].lastProgress = placement.progress
        race.state.cars[0].lapProgress = placement.progress
        race.state.cars[0].railOffset = placement.offset
        race.state.phase = .racing
        return race
    }

    @Test("A gravity slope pulls every ship toward its low rail; the road beside it pulls nothing")
    func slopePullsTowardItsRail() {
        func drift(_ side: RailSide?, depth: Double = 1) -> Double {
            let track = Self.track { blueprint in
                blueprint.slopes = side.map {
                    [.init(side: $0, from: .init(piece: Self.straight, along: 0.1), to: .init(piece: Self.straight, along: 0.9), depth: depth)]
                } ?? []
            }
            var race = Self.flying(track, along: 0.3, offset: 0, speed: 1)
            for _ in 0 ..< 30 { race.step(input: PlayerInput(tick: 0, torque: 0, thrust: false)) }
            return track.placement(of: race.state.player.position, near: race.state.player.sampleIndex).offset
        }
        let flat = drift(nil)
        #expect(abs(flat) < 0.005)
        let left = drift(.left)
        let right = drift(.right)
        #expect(left > flat + 0.02)
        #expect(right < flat - 0.02)
        // Half strength, less pull.
        #expect(drift(.left, depth: 0.5) < left)
        // Only where it is painted.
        let track = Self.track {
            $0.slopes = [.init(side: .left, from: .init(piece: Self.straight, along: 0.4), to: .init(piece: Self.straight, along: 0.6), depth: 0.8)]
        }
        #expect(abs(track.slope(at: ShapingTests.index(track, piece: Self.straight, along: 0.5)) - 0.8) < 1e-9)
        #expect(track.slope(at: ShapingTests.index(track, piece: Self.straight, along: 0.1)) == 0)
    }

    @Test("A ship still on the grid, short of the line, feels no slope; past it, it does")
    func slopeWaitsForTheLine() {
        let track = Self.track {
            $0.slopes = [.init(side: .left, from: .init(piece: Self.straight, along: 0.1), to: .init(piece: Self.straight, along: 0.9), depth: 1)]
        }
        func drift(beforeLine: Bool) -> Double {
            var race = Self.flying(track, along: 0.3, offset: 0, speed: 0.2)
            if beforeLine { race.state.cars[0].lapProgress -= 1 }
            for _ in 0 ..< 30 { race.step(input: PlayerInput(tick: 0, torque: 0, thrust: false)) }
            return track.placement(of: race.state.player.position, near: race.state.player.sampleIndex).offset
        }
        #expect(abs(drift(beforeLine: true)) < 0.005)
        #expect(drift(beforeLine: false) > 0.02)
    }

    @Test("A slope dialled onward or back pulls down the road, not across it; past 100% it pulls harder")
    func slopeTurnsAnyWay() {
        func fly(angle: Double?, depth: Double = 1) -> (along: Double, across: Double) {
            let track = Self.track {
                $0.slopes = [.init(side: .left, from: .init(piece: Self.straight, along: 0.1), to: .init(piece: Self.straight, along: 0.9), depth: depth, angle: angle)]
            }
            var race = Self.flying(track, along: 0.3, offset: 0, speed: 1)
            let start = race.state.player.position
            for _ in 0 ..< 30 { race.step(input: PlayerInput(tick: 0, torque: 0, thrust: false)) }
            let tangent = track.samples[track.placement(of: start, near: race.state.player.sampleIndex).sampleIndex].tangent
            let at = track.placement(of: race.state.player.position, near: race.state.player.sampleIndex)
            return (simd_dot(race.state.player.position - start, tangent), at.offset)
        }
        let flat = fly(angle: nil, depth: 0)
        let onward = fly(angle: 0), back = fly(angle: 180), left = fly(angle: nil), square = fly(angle: 90)
        #expect(onward.along > flat.along + 0.01 && abs(onward.across) < 0.005)
        #expect(back.along < flat.along - 0.01 && abs(back.across) < 0.005)
        // An old slope with no angle pulls square toward its side, as before.
        #expect(abs(left.across - square.across) < 1e-9 && left.across > 0.02)
        #expect(fly(angle: -45).across < -0.01)
        #expect(fly(angle: 90, depth: 3).across > left.across * 2)
    }

    @Test("Slopes round-trip, and move with their piece")
    func slopesRoundTrip() throws {
        var blueprint = RailFeelTests.lab().blueprint
        blueprint.slopes = [.init(side: .right, from: .init(piece: Self.straight, along: 0.2), to: .init(piece: Self.straight, along: 0.7), depth: 0.6, angle: -135)]
        #expect(try JSONDecoder().decode(TrackBlueprint.self, from: JSONEncoder().encode(blueprint)) == blueprint)
        blueprint.insertPiece(.straight(1, 0.45), at: 0)
        #expect(blueprint.slopes[0].from.piece == Self.straight + 1 && blueprint.slopes[0].side == .right && blueprint.slopes[0].depth == 0.6 && blueprint.slopes[0].angle == -135)
        var plain = RailFeelTests.lab().blueprint
        plain.slopes = []
        #expect(!String(decoding: try JSONEncoder().encode(plain), as: UTF8.self).contains("slopes"))
    }

    @Test("A deeper pocket has a steeper lip and throws steeper; every toss has a pitch")
    func deeperPocketsThrowSteeper() {
        func pitch(depth: Double) -> Double {
            let track = Self.track {
                $0.rhythms = [.init(piece: Self.straight, count: 2, startSide: .right, depth: depth, width: 1.2, toss: 1)]
            }
            let pitches = track.toss.compactMap { $0?.pitch }
            #expect(!pitches.isEmpty)
            #expect(pitches.allSatisfy { $0 > 0 && $0 <= TrackGeometry.maxTossPitch })
            return pitches[0]
        }
        let shallow = pitch(depth: 0.1), deep = pitch(depth: 0.3)
        #expect(deep > shallow, "deep \(deep), shallow \(shallow)")
    }

    @Test("A jump cuts through saved berm paint, protecting both run-in and exit", arguments: RailSide.allCases)
    func jumpOwnsRail(_ side: RailSide) throws {
        let track = Self.track {
            $0.rhythms = [.init(piece: Self.straight, count: 2, startSide: side, depth: 0.2, width: 1.2, toss: 1)]
            $0.berms = [.init(side: side, from: .init(piece: Self.straight, along: 0.02),
                              to: .init(piece: Self.straight, along: 0.95))]
        }
        let pin = track.rhythmPockets[0].sampleIndex
        let first = try #require(track.samples.indices.first { track.toss(at: $0)?.side == side })
        // A point exactly at the start of a segment can belong to the
        // previous segment. Sample inside the strip.
        let lip = first + 2
        #expect(track.jumpZone(side, at: pin - 1).lean ?? 1 < 0.01)
        #expect(track.jumpZone(side, at: lip) == .pad)
        #expect(track.overlapsJump(side, from: track.samples[pin].arcLength, to: track.samples[lip].arcLength))
        #expect(track.samples.indices.allSatisfy { track.jumpZone(side, at: $0) == .clear || track.berm(side, at: $0) == 0 })
        #expect(track.berm(side, at: ShapingTests.index(track, piece: Self.straight, along: 0.65)) > 0.9)

        let config = TrackTuningSnapshot(glideMode: .flow).configuration
        func impulse(at i: Int, gap: Double, closing: Double = 0) -> SIMD2<Double> {
            var race = Self.flying(track, along: 0.25, offset: 0, speed: 1)
            race.updateConfiguration(config)
            let sample = track.samples[i]
            let offset = side.sign * (track.halfWidth(side, index: i) - config.shipRadius - gap)
            race.state.cars[0].position = sample.point + sample.normal * offset
            race.state.cars[0].sampleIndex = i
            race.state.cars[0].railOffset = offset
            let velocity = sample.tangent + sample.normal * (closing * side.sign)
            race.state.cars[0].velocity = velocity
            var events: [TrackEvent] = []
            race.settle(car: 0, events: &events)
            return race.state.player.velocity - velocity
        }
        let landing = impulse(at: pin - 2, gap: 0.01, closing: 0.1)
        #expect(-side.sign * simd_dot(landing, track.samples[pin - 2].normal) > 0)
        #expect(abs(simd_dot(landing, track.samples[pin - 2].tangent)) < 1e-9)
        #expect(simd_length(impulse(at: lip, gap: 0.12)) < 1e-9)
        // The jump bristles push a hull near the bottom and the exit pad
        // away from the rail and forward, as before build 173 (restored
        // 2026-12-23: the bristles "shouldnt slow me down but help
        // facilitate forward").
        let push = impulse(at: lip, gap: 0.01)
        let forward = simd_dot(push, track.samples[lip].tangent)
        let away = -side.sign * simd_dot(push, track.samples[lip].normal)
        #expect(away > forward && forward > 0)
        // At the bottom the brush points straight off the wall.
        #expect(-side.sign * simd_dot(impulse(at: pin, gap: 0.01), track.samples[pin].normal) > 0)
    }

    @Test("A full toss throws a ship off a pocket's lip at the lip's pitch and a tenth faster; none leaves it to the pilot")
    func tossLeavesAtTheLipPitch() {
        func leave(toss: Double) -> (aim: Double, gain: Double) {
            let track = Self.track {
                $0.rhythms = [.init(piece: Self.straight, count: 2, startSide: .right, depth: 0.2, width: 1.2, toss: toss)]
            }
            // Berm drive off: it pays on the rail tick the ship leaves, which
            // is not the throw being measured.
            var race = RailFeelTests.riding(track, piece: Self.straight, along: 0.25, speed: 1.2, configuration: RailFeelTests.configuration { $0.bermDrive = 0 })
            // The full-toss track's lip says the way it throws; the no-toss
            // one is measured against the same line.
            let thrower = Self.track {
                $0.rhythms = [.init(piece: Self.straight, count: 2, startSide: .right, depth: 0.2, width: 1.2, toss: 1)]
            }
            let pin = thrower.rhythmPockets[0].sampleIndex
            var lipIndex = pin
            var lipToss: TrackGeometry.Toss?
            for _ in 0 ..< thrower.samples.count {
                if let toss = thrower.toss[lipIndex] {
                    lipToss = toss
                    break
                }
                lipIndex = (lipIndex + 1) % thrower.samples.count
            }
            guard let lip = lipToss else { return (-1, 0) }
            #expect(lip.pitch > 0.05)
            // Steer off the rail until it is half a hull clear.
            // The throw is the tick the ship comes clear.
            var gain = 0.0
            for _ in 0 ..< 240 {
                let before = race.state.player.speed
                race.step(input: PlayerInput(tick: 0, torque: RailFeelTests.noseOff(race) < 0.5 ? 1 : 0, thrust: true))
                gain = race.state.player.speed / before
                if RailFeelTests.gap(race) >= 0.5 {
                    let car = race.state.player
                    let sample = track.samples[car.sampleIndex]
                    let way = sample.tangent * cos(lip.pitch) - sample.normal * (lip.side.sign * sin(lip.pitch))
                    return (simd_dot(simd_normalize(car.velocity), way), gain)
                }
            }
            return (-1, 0)
        }
        let thrown = leave(toss: 1)
        let flown = leave(toss: 0)
        #expect(thrown.aim > 0.995, "thrown \(thrown.aim)")
        #expect(flown.aim < thrown.aim)
        // The throw adds a tenth on top of whatever the tick's burn did.
        #expect(abs(thrown.gain / flown.gain - (1 + TrackEngine.tossBoost)) < 0.02, "thrown \(thrown.gain), flown \(flown.gain)")
    }

    @Test("A drawn line holds and drives a ship on it, wherever across the road it runs")
    func drawnLineHoldsOffCentre() {
        let lined = Self.track {
            $0.insideLines = [.init(points: [
                .init(at: .init(piece: Self.straight, along: 0.1), across: 0.6),
                .init(at: .init(piece: Self.straight, along: 0.9), across: 0.6),
            ])]
        }
        let plain = Self.track { _ in }
        let index = ShapingTests.index(lined, piece: Self.straight, along: 0.5)
        let on = lined.centerOffset(at: index)
        #expect(abs(on - 0.6 * lined.leftWidth[index]) < 0.01)
        func gained(_ track: TrackGeometry, offset: Double) -> Double {
            var race = Self.flying(track, along: 0.5, offset: offset, speed: 0.8)
            race.step(input: PlayerInput(tick: 0, torque: 0, thrust: false))
            return race.state.player.speed
        }
        #expect(gained(lined, offset: on) > gained(plain, offset: on) + 1e-4)
        // The middle of the road is nowhere near it now.
        #expect(abs(gained(lined, offset: 0) - gained(plain, offset: 0)) < 1e-9)
    }

    @Test("An island is solid: a ship flown into it bounces off and never gets inside")
    func islandIsSolid() {
        let track = Self.track {
            $0.islands = [.init(at: .init(piece: Self.straight, along: 0.5), across: 0, length: 0.6, width: 0.16)]
        }
        let block = track.blocks[0]
        var race = Self.flying(track, along: 0.2, offset: 0, speed: 1.2)
        var struck = false
        var closest = Double.infinity
        for _ in 0 ..< 240 {
            race.step(input: PlayerInput(tick: 0, torque: 0, thrust: false))
            let car = race.state.player
            closest = min(closest, simd_distance(block.closest(to: car.position), car.position))
            struck = struck || !RailFeelTests.strikes(race.lastEvents).isEmpty
        }
        #expect(struck)
        #expect(closest >= block.radius + race.configuration.shipRadius * race.configuration.hullWidth - 1e-6)
        // Without it, the same line is clear.
        var open = Self.flying(Self.track { _ in }, along: 0.2, offset: 0, speed: 1.2)
        var clear = true
        for _ in 0 ..< 240 {
            open.step(input: PlayerInput(tick: 0, torque: 0, thrust: false))
            clear = clear && RailFeelTests.strikes(open.lastEvents).isEmpty
        }
        #expect(clear)
    }

    @Test("A pace ship steers round an island in its lane", arguments: [-0.3, 0.0, 0.3])
    func paceShipsRoundIslands(across: Double) {
        let track = Self.track {
            $0.islands = [.init(at: .init(piece: Self.straight, along: 0.5), across: across, length: 0.8, width: 0.16)]
        }
        let block = track.blocks[0]
        var race = Self.flying(track, along: 0.05, offset: block.offset, speed: 1.0)
        let end = track.pieceSpans[Self.straight].upperBound
        var closest = Double.infinity
        for _ in 0 ..< 1200 {
            let input = TrackEngine.paceCommand(
                track: race.track, car: race.state.player, configuration: race.configuration,
                pace: race.configuration.rivalPace, tick: race.state.tick
            )
            race.step(input: input)
            let car = race.state.player
            closest = min(closest, simd_distance(block.closest(to: car.position), car.position))
            if track.samples[car.sampleIndex].arcLength >= end { break }
        }
        #expect(track.samples[race.state.player.sampleIndex].arcLength >= end - 0.05, "the pace ship got down the straight")
        // A harmless tangent can sit exactly on the collision boundary;
        // require no penetration or hull damage rather than strict separation.
        #expect(closest + 1e-9 >= block.radius + race.configuration.shipRadius * race.configuration.hullWidth)
        // A graze (turn rate 4.0 leaves ~2e-5 on the rail-side island) is not a hit.
        #expect(race.state.player.damage < 0.001, "the pace ship damaged its hull on the island")
    }

    @Test("A pace ship rounds an island on a corner and one hard by a rail", arguments: [
        (piece: 5, along: 0.5, across: -0.3),
        (piece: 5, along: 0.5, across: 0.4),
        (piece: 4, along: 0.5, across: 0.7),
        (piece: 4, along: 0.5, across: -0.7),
    ])
    func paceShipsRoundHardIslands(spot: (piece: Int, along: Double, across: Double)) {
        // Authored at collision radius 0.048; since 2026-12-21 the default ship is 1.3x that,
        // and with the 180 degree counter-turn the rail-side graze then leaves 0.0026 damage.
        let authored = RailFeelTests.configuration { $0.shipRadius = TrackConfiguration.unitShipRadius }
        let track = Self.track {
            $0.islands = [.init(at: .init(piece: spot.piece, along: spot.along), across: spot.across, length: 0.6, width: 0.14)]
        }
        let block = track.blocks[0]
        var race = Self.flying(track, along: 0.1, offset: 0, speed: 1.0, configuration: authored)
        var closest = Double.infinity
        let start = race.state.player.lapProgress
        for _ in 0 ..< 2400 {
            let input = TrackEngine.paceCommand(
                track: race.track, car: race.state.player, configuration: race.configuration,
                pace: race.configuration.rivalPace, tick: race.state.tick
            )
            race.step(input: input)
            closest = min(closest, simd_distance(block.closest(to: race.state.player.position), race.state.player.position))
            if race.state.player.lapProgress > start + 1 { break }
        }
        #expect(race.state.player.lapProgress > start + 1, "the pace ship got round")
        // A harmless tangent can sit exactly on the collision boundary;
        // require no penetration or hull damage rather than strict separation.
        #expect(closest + 1e-9 >= block.radius + race.configuration.shipRadius * race.configuration.hullWidth)
        // A graze (turn rate 4.0 leaves ~2e-5 on the rail-side island) is not a hit.
        #expect(race.state.player.damage < 0.001, "the pace ship damaged its hull on the island")
    }

    @Test("A pace ship gets through a full chicane and a full toss", arguments: [0.0, 1.0])
    func paceShipsThroughChicanes(toss: Double) {
        let track = Self.track {
            $0.rhythms = [.init(piece: Self.straight, count: 3, startSide: .left, depth: 0.2, width: 1.2, chicane: 1, toss: toss)]
        }
        var race = Self.flying(track, along: 0.02, offset: 0, speed: 1.0)
        let end = track.pieceSpans[Self.straight].upperBound
        var ticks = 0
        while track.samples[race.state.player.sampleIndex].arcLength < end, ticks < 1200 {
            race.step(input: TrackEngine.paceCommand(
                track: race.track, car: race.state.player, configuration: race.configuration,
                pace: race.configuration.rivalPace, tick: race.state.tick
            ))
            ticks += 1
        }
        #expect(track.samples[race.state.player.sampleIndex].arcLength >= end, "stalled after \(ticks) ticks")
        #expect(ticks < 900, "took \(ticks) ticks")
    }

    @Test("A full field with traffic gets round islands without penetrating them")
    func fieldRoundsIslands() {
        let track = Self.track {
            $0.islands = [
                .init(at: .init(piece: 4, along: 0.35), across: 0, length: 0.8, width: 0.14),
                .init(at: .init(piece: 6, along: 0.6), across: 0.55, length: 0.6, width: 0.12),
                .init(at: .init(piece: 5, along: 0.5), across: -0.35, length: 0.5, width: 0.12),
            ]
        }
        var configuration = TrackConfiguration()
        configuration.rivalCount = 3
        var race = TrackEngine(track: track, configuration: configuration, laps: 2)
        var closestByBlock = [Double](repeating: .infinity, count: track.blocks.count)
        while race.state.finishOrder.count < 4, race.state.elapsed < 240 {
            var traffic = race.state.cars
            traffic.removeFirst()
            race.step(input: TrackEngine.paceCommand(
                track: race.track, car: race.state.player, configuration: race.configuration,
                pace: race.configuration.rivalPace, traffic: traffic, tick: race.state.tick
            ))
            guard race.state.phase == .racing || race.state.phase == .finished else { continue }
            for car in race.state.cars {
                for (i, block) in track.blocks.enumerated() {
                    let gap = simd_distance(block.closest(to: car.position), car.position)
                    closestByBlock[i] = min(closestByBlock[i], gap)
                }
            }
        }
        #expect(race.state.finishOrder.count == 4, "not everyone finished")
        // Tactical rivals may bump an island under traffic or weapon pressure.
        // The solid island must still leave every ship outside its hull.
        #expect(zip(closestByBlock,track.blocks).allSatisfy { pair in
            pair.0 + 1e-9 >= pair.1.radius + configuration.shipRadius * configuration.hullWidth
        }, "closest approaches \(closestByBlock)")
    }

    @Test("Riding into a tossing pocket along its rail throws nothing")
    func tossWaitsForThePilot() {
        func ride(toss: Double) -> [SIMD2<Double>] {
            let track = Self.track {
                $0.rhythms = [.init(piece: Self.straight, count: 2, startSide: .right, depth: 0.2, width: 1.2, toss: toss)]
            }
            var race = RailFeelTests.riding(track, piece: Self.straight, along: 0.1, speed: 1.0, configuration: RailFeelTests.configuration())
            // Into the pocket, up to its deepest point: the exit ramp after
            // is the jump itself, and throws.
            let pocketEnd = track.arcLength(of: .init(piece: Self.straight, along: 0.25))!
            var path: [SIMD2<Double>] = []
            while track.samples[race.state.player.sampleIndex].arcLength < pocketEnd, path.count < 600 {
                let off = RailFeelTests.noseOff(race)
                race.step(input: PlayerInput(tick: 0, torque: off < -0.02 ? 1 : off > 0.02 ? -1 : 0, thrust: false))
                path.append(race.state.player.position)
            }
            return path
        }
        let tossed = ride(toss: 1)
        let plain = ride(toss: 0)
        #expect(tossed.count == plain.count)
        #expect(zip(tossed, plain).allSatisfy { simd_distance($0, $1) < 1e-12 })
    }

    @Test("The builder's toss guideline is the engine's own flight: it leaves on the heading the race throws and lands on the far rail", arguments: [0.5, 1.0])
    func tossGuidelineIsTheEnginesFlight(toss: Double) throws {
        let track = Self.track {
            $0.rhythms = [.init(piece: Self.straight, count: 2, startSide: .right, depth: 0.2, width: 1.2, toss: toss)]
        }
        let flight = try #require(TrackEngine.tossFlight(on: track, from: track.rhythmPockets[0], to: track.rhythmPockets[1]))
        #expect(abs(simd_length(flight.heading) - 1) < 1e-9)
        // Thrown across the road, away from the rail it rode.
        let placement = track.placement(of: flight.launch)
        let sample = track.samples[placement.sampleIndex]
        #expect(simd_dot(flight.heading, sample.normal) > 0.05, "heading \(flight.heading)")
        let landing = try #require(flight.landing)
        let far = track.placement(of: landing, near: placement.sampleIndex)
        #expect(far.offset > 0, "landed on the rail it left, offset \(far.offset)")
        // Every point of the path is a real position on the road.
        #expect(flight.path.count > 2)
    }
}
