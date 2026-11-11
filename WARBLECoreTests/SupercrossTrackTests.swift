import Foundation
import Testing
import simd
@testable import WARBLECore

/// Supercross laps where the outer wall is the ground. Every left turn
/// presses toward the right rail, and the doubles, triples, quads, whoops,
/// and tabletops are on that wall.
@Suite("Supercross tracks")
struct SupercrossTrackTests {
    static let ids = ["whoopyard", "gatepick", "outerbowl"]

    @Test("Rails stay open and the lap does not cross itself", arguments: ids)
    func geometryHolds(id: String) {
        let track = TrackCatalog.track(id: id)
        #expect(track.id == id)
        let count = track.samples.count
        for side in RailSide.allCases {
            var worst = Double.greatestFiniteMagnitude
            for index in 0 ..< count {
                let next = (index + 1) % count
                let width = { (i: Int) in track.halfWidth(side, index: i) + TrackGeometry.bendCap }
                let here = track.samples[index].point + track.samples[index].normal * (side.sign * width(index))
                let there = track.samples[next].point + track.samples[next].normal * (side.sign * width(next))
                let forward = simd_dot(there - here, track.samples[index].tangent) / track.segmentLength[index]
                worst = min(worst, forward)
            }
            #expect(worst > 0.1, "\(id) \(side) rail folds: \(worst)")
        }
        let hull = TrackConfiguration().shipRadius * 2
        #expect(track.narrowestHalfWidth * 2 >= hull, "\(id) is narrower than a ship")
        #expect(track.widestHalfWidth * 2 <= hull * 28, "\(id) is \(track.widestHalfWidth * 2 / hull) ships wide")
        var worst = Double.greatestFiniteMagnitude
        for i in stride(from: 0, to: count, by: 2) {
            for j in stride(from: i + 8, to: count, by: 2) {
                let along = track.samples[j].arcLength - track.samples[i].arcLength
                guard min(along, track.totalLength - along) > 1.2 else { continue }
                let gap = track.samples[j].point - track.samples[i].point
                let distance = simd_length(gap)
                guard distance > 1e-9 else { continue }
                let direction = gap / distance
                func wall(_ index: Int) -> SIMD2<Double> {
                    let sample = track.samples[index]
                    let side: RailSide = simd_dot(direction, sample.normal) >= 0 ? .left : .right
                    return sample.point + sample.normal * (side.sign * track.halfWidth(side, index: index))
                }
                let clearance = simd_dot(wall(j) - wall(i), direction) - 2 * TrackGeometry.bendCap
                worst = min(worst, clearance)
            }
        }
        #expect(worst > 0.06, "\(id) crosses itself, clearance \(worst)")
    }

    @Test("Each supercross track is a built-in the Mac app can race", arguments: ids)
    func builtIn(id: String) throws {
        let blueprint = try #require(TrackCatalog.builtInBlueprints.first { $0.id == id })
        #expect(TrackGeometry.validate(blueprint: blueprint) == nil)
        let track = TrackGeometry(blueprint: blueprint)
        #expect(track.totalLength > 12)
        #expect(blueprint.slopes.count == blueprint.pieces.count)
        #expect(blueprint.rhythms.count >= 5)
    }

    @Test("The whole lap presses toward the right wall", arguments: ids)
    func pressedToTheRightWall(id: String) {
        let track = TrackCatalog.track(id: id)
        #expect(track.id == id)
        var pressed = 0
        for index in track.samples.indices {
            let sample = track.samples[index]
            let across = simd_dot(track.slopeVector(at: index), sample.normal)
            // Negative is toward the right rail: the outside of every left turn.
            if across < -1.2 { pressed += 1 }
        }
        let share = Double(pressed) / Double(track.samples.count)
        #expect(share > 0.9, "\(id) only presses \(share) of the lap toward the right wall")
    }

    @Test("Doubles, triples, quads, rapid whoops, and a big gap", arguments: ids)
    func jumpMenu(id: String) {
        let track = TrackCatalog.track(id: id)
        let counts = track.blueprint.rhythms.map(\.pockets.count)
        #expect(counts.contains(2), "\(id) has no double")
        #expect(counts.contains(3), "\(id) has no triple")
        #expect(counts.contains { $0 >= 4 }, "\(id) has no quad")
        var gaps: [Double] = []
        for rhythm in track.blueprint.rhythms {
            let arcs = rhythm.pockets.map { spot -> Double in
                let span = track.pieceSpans[spot.piece]
                return span.lowerBound + spot.along * (span.upperBound - span.lowerBound)
            }.sorted()
            gaps += zip(arcs, arcs.dropFirst()).map { $1 - $0 }
        }
        #expect(gaps.contains { $0 < 1.05 }, "\(id) has no rapid whoops: \(gaps)")
        #expect(gaps.contains { $0 > 2.0 }, "\(id) has no big jump: \(gaps)")
    }

    @Test("Full burn rides a lap; the wall holds and does not wreck", arguments: ids)
    func fullBurnSurvives(id: String) throws {
        let track = TrackCatalog.track(id: id)
        var race = race(on: track)
        let start = Spot(track, arc: 0.4)
        race.place(0, at: start.point, velocity: start.tangent * race.configuration.cruiseSpeed, heading: atan2(start.tangent.y, start.tangent.x))
        var ticks = 0
        let limit = Int(track.totalLength / race.configuration.cruiseSpeed * 120) + 240
        while ticks < limit, race.state.player.lapProgress < 1.05, !race.state.player.wrecked {
            // A berm carries the ship but leaves the nose to the pilot, so
            // the pilot holds the nose on the lap, full lock either way.
            let ship = race.state.player
            let tangent = track.samples[track.placement(of: ship.position, near: ship.sampleIndex).sampleIndex].tangent
            let error = atan2(sin(atan2(tangent.y, tangent.x) - ship.heading), cos(atan2(tangent.y, tangent.x) - ship.heading))
            let torque: Double = abs(error) < 0.05 ? 0 : (error > 0 ? 1 : -1)
            race.step(input: PlayerInput(tick: 0, torque: torque, thrust: true, fire: false, tractor: false))
            ticks += 1
        }
        #expect(!race.state.player.wrecked, "\(id) wrecked a full-burn ship at lap \(race.state.player.lapProgress)")
        #expect(race.state.player.lapProgress > 0.85, "\(id) did not finish a lap: \(race.state.player.lapProgress)")
    }

    @Test("Riding the wall runs you through the jumps", arguments: ids)
    func jumpsAreOnTheWall(id: String) {
        let track = TrackCatalog.track(id: id)
        var race = race(on: track)
        let start = Spot(track, arc: 1.2)
        race.place(0, at: start.point, velocity: start.tangent * race.configuration.cruiseSpeed, heading: atan2(start.tangent.y, start.tangent.x))
        let gas = PlayerInput(tick: 0, torque: 0, thrust: true, fire: false, tractor: false)
        var onWall = 0
        var facesOnWall = 0
        let ticks = Int(track.totalLength / race.configuration.cruiseSpeed * 120) + 120
        for _ in 0 ..< ticks {
            race.step(input: gas)
            if race.state.player.wrecked { break }
            let at = track.placement(of: race.state.player.position, near: race.state.player.sampleIndex)
            // Right of the centreline: on the wall the lap treats as the ground.
            if at.offset < -0.12 {
                onWall += 1
                if track.toss(at: at.sampleIndex) != nil { facesOnWall += 1 }
            }
        }
        #expect(!race.state.player.wrecked, "\(id) wrecked while pressed to the wall at lap \(race.state.player.lapProgress)")
        #expect(onWall > ticks / 3, "\(id) was not pressed to the wall: \(onWall) of \(ticks)")
        #expect(facesOnWall > 40, "\(id) wall had no jumps: \(facesOnWall) face ticks")
    }

    private func race(on track: TrackGeometry) -> TrackEngine {
        var configuration = TrackConfiguration()
        configuration.rivalCount = 0
        configuration.crashOutEnabled = true
        return TrackEngine(track: track, configuration: configuration, laps: 3)
    }
}

private struct Spot {
    let point: SIMD2<Double>
    let tangent: SIMD2<Double>

    init(_ track: TrackGeometry, arc: Double, offset: Double = 0) {
        let index = track.sampleIndex(atArcLength: arc)
        let sample = track.samples[index]
        tangent = sample.tangent
        point = sample.point + sample.normal * offset
    }
}

private extension TrackEngine {
    mutating func place(_ car: Int, at position: SIMD2<Double>, velocity: SIMD2<Double>, heading: Double) {
        let placement = track.placement(of: position)
        state.cars[car].position = position
        state.cars[car].velocity = velocity
        state.cars[car].heading = heading
        state.cars[car].sampleIndex = placement.sampleIndex
        state.cars[car].lastProgress = placement.progress
        state.cars[car].lapProgress = placement.progress
        state.phase = .racing
    }
}
