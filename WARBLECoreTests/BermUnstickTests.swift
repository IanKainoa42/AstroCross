import Foundation
import Testing
import simd
@testable import WARBLECore

/// No ship, bot or pilot, may ever be trapped on a berm, at any hold and
/// squish. The squish spring used to add speed into the wall instead of
/// taking it out, pinning the ship against the rail at a high squish.
@Suite("Berm unstick")
struct BermUnstickTests {
    static let settings: [(hold: Double, squish: Double)] = [
        (1, 0), (1, 0.1), (0.5, 0.25), (0.5, 0.5), (1, 1), (0, 1), (0.2, 0.7), (2, 0.05)
    ]

    static func berm(hold: Double, squish: Double, piece: Int = RailFeelTests.straight) -> TrackBlueprint.BermStretch {
        TrackBlueprint.BermStretch(
            side: .right,
            from: .init(piece: piece, along: 0),
            to: .init(piece: piece, along: 1),
            hold: hold,
            squish: squish
        )
    }

    /// The part of the ship's velocity pushing into the right rail.
    static func intoWall(_ race: TrackEngine) -> Double {
        let car = race.state.player
        let placement = race.track.placement(of: car.position, near: car.sampleIndex)
        return -simd_dot(car.velocity, placement.normal)
    }

    @Test("A berm at any hold and squish never keeps speed pushing into its wall")
    func springNeverPinsTheShipAgainstTheWall() {
        for (hold, squish) in Self.settings {
            for degrees in [10.0, 45, 80] {
                let track = RailFeelTests.lab([Self.berm(hold: hold, squish: squish)])
                var race = RailFeelTests.riding(track, piece: RailFeelTests.straight, along: 0.1, speed: 1.0, configuration: RailFeelTests.configuration())
                race.state.cars[0].heading -= degrees * .pi / 180
                var worst = 0.0
                for tick in 0 ..< 240 {
                    race.step(input: PlayerInput(tick: 0, torque: 0, thrust: true))
                    // The first moments are the ship arriving at the wall. Only a
                    // ship at the rail can be pinned: since the bowls got steep
                    // (sim 93) a ship burning nose-in is thrown off the face and
                    // climbs back at speed, which is a ride, not a trap.
                    if tick > 30, race.state.player.railContact { worst = max(worst, Self.intoWall(race)) }
                }
                #expect(worst < 0.15, "hold \(hold) squish \(squish) at \(degrees)°: \(worst) still pushing into the wall")
            }
        }
    }

    @Test("A pilot who turns away leaves a berm within a second and a half, at any hold and squish")
    func pilotLeavesAtAnySetting() {
        for (hold, squish) in Self.settings {
            let track = RailFeelTests.lab([Self.berm(hold: hold, squish: squish)])
            for angle in [Double.pi / 4, .pi / 2] {
                var race = RailFeelTests.riding(track, piece: RailFeelTests.straight, along: 0.1, speed: 1.35, configuration: RailFeelTests.configuration())
                // Burn into the wall a while first: that is how a ship gets stuck.
                race.state.cars[0].heading -= .pi / 3
                for _ in 0 ..< 120 { race.step(input: PlayerInput(tick: 0, torque: 0, thrust: true)) }
                let left = RailFeelTests.ticksToLeave(&race, angle: angle, limit: 180)
                #expect(left != nil, "hold \(hold) squish \(squish): still on the berm after 1.5 s turning away at \(angle)")
            }
        }
    }

    @Test("Bots keep moving round a track with berms on every rail, at any squish")
    func botsNeverStallOnBerms() {
        for (hold, squish) in [(1.0, 0.0), (0.5, 1.0), (1.0, 0.3), (0.0, 1.0)] {
            let pieces = RailFeelTests.lab().blueprint.pieces.indices
            var berms: [TrackBlueprint.BermStretch] = []
            for piece in pieces {
                for side in [RailSide.left, .right] {
                    var stretch = Self.berm(hold: hold, squish: squish, piece: piece)
                    stretch.side = side
                    berms.append(stretch)
                }
            }
            var blueprint = RailFeelTests.lab().blueprint
            blueprint.berms = berms
            var configuration = RailFeelTests.configuration()
            configuration.rivalCount = 3
            var race = TrackEngine(track: TrackGeometry(blueprint: blueprint), configuration: configuration, laps: 20)
            race.state.phase = .racing
            race.state.elapsed = 5
            var mark = race.state.cars.map(\.lapProgress)
            var stalled: [Int] = []
            for tick in 1 ... 120 * 24 {
                race.step(input: PlayerInput(tick: 0, torque: 0, thrust: false))
                guard tick % 360 == 0 && tick > 360 else { continue }
                for (index, car) in race.state.cars.enumerated() where index > 0 && !car.wrecked {
                    let flown = (car.lapProgress - mark[index]) * race.track.totalLength
                    if flown < 1 { stalled.append(index) }
                    mark[index] = car.lapProgress
                }
            }
            #expect(stalled.isEmpty, "hold \(hold) squish \(squish): bots \(stalled) covered under 1 track unit in 3 s")
        }
    }

    @Test("A squish spring takes speed out of the wall and never adds any")
    func springOnlyRemovesSpeedFromTheWall() {
        let track = RailFeelTests.lab([Self.berm(hold: 0.5, squish: 1)])
        var race = RailFeelTests.riding(track, piece: RailFeelTests.straight, along: 0.1, speed: 1.0, configuration: RailFeelTests.configuration())
        race.state.cars[0].heading -= .pi / 3
        // A ship already against the wall, moving into it.
        let placement = track.placement(of: race.state.cars[0].position, near: race.state.cars[0].sampleIndex)
        race.state.cars[0].velocity = placement.tangent * 0.5 - placement.normal * 0.8
        let before = Self.intoWall(race)
        race.step(input: PlayerInput(tick: 0, torque: 0, thrust: false))
        #expect(before > 0.5)
        #expect(Self.intoWall(race) < before, "the spring must reduce speed into the wall")
    }
}
