import Foundation
import Testing
import simd
@testable import WARBLECore

/// The locked pass/fail: on the same corner, the berm run is clearly faster
/// and the rail run is clearly stickier.
@Suite("Rail and berm feel")
struct RailFeelTests {
    /// Four left-hand corners joined by straights. Piece 1 is the corner
    /// under test (outside rail: right); piece 4 is the straight.
    static func lab(_ berms: [TrackBlueprint.BermStretch] = []) -> TrackGeometry {
        TrackGeometry(blueprint: TrackBlueprint(
            id: "lab",
            name: "Lab",
            blurb: "",
            pieces: [
                .flex(0.45),
                .left(1.2, 90, 0.45),
                .flex(0.45),
                .left(1.2, 90, 0.45),
                .straight(5.0, 0.45),
                .left(1.2, 90, 0.45),
                .straight(5.0, 0.45),
                .left(1.2, 90, 0.45),
            ],
            berms: berms
        ))
    }

    static let corner = 1
    static let straight = 4
    static let cornerBerm = TrackBlueprint.BermStretch(
        side: .right,
        from: .init(piece: corner, along: 0),
        to: .init(piece: corner, along: 1)
    )
    static let straightBerm = TrackBlueprint.BermStretch(
        side: .right,
        from: .init(piece: straight, along: 0),
        to: .init(piece: straight, along: 1)
    )

    static func configuration(_ tweak: (inout TrackConfiguration) -> Void = { _ in }) -> TrackConfiguration {
        var configuration = TrackTuningSnapshot.defaults.configuration
        configuration.bermFaceGrip = 0
        configuration.rivalCount = 0
        // These scenarios were authored at the 1.35 / 5.0 / 0.4 handling
        // (entry speeds, nose-off thresholds); the slower 1.0 / 4.0 / 0.5
        // defaults (wire v53) would test the fixtures, not the rail.
        configuration.terminalSpeed = 1.35
        configuration.torqueRate = 5.0
        // And at the turn rate they were authored at: no slow-motion boost
        // (wire v70), so `torqueRate` is the nose's rate per tick.
        configuration.clockTurnShare = 0
        configuration.dragRate = 0.4
        tweak(&configuration)
        return configuration
    }

    /// A ship riding the right rail at `along` (0...1) through `piece`,
    /// flying along the road at `speed` with its nose on the rail.
    static func riding(
        _ track: TrackGeometry,
        piece: Int,
        along: Double,
        speed: Double,
        configuration: TrackConfiguration
    ) -> TrackEngine {
        var race = TrackEngine(track: track, configuration: configuration, laps: 3)
        let span = track.pieceSpans[piece]
        let index = track.sampleIndex(atArcLength: span.lowerBound + (span.upperBound - span.lowerBound) * along)
        let sample = track.samples[index]
        let limit = track.halfWidth(.right, index: index) - configuration.shipRadius * configuration.hullWidth
        let position = sample.point - sample.normal * limit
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

    /// Distance from the right rail's riding line, in hull radii.
    static func gap(_ race: TrackEngine) -> Double {
        let car = race.state.player
        let placement = race.track.placement(of: car.position, near: car.sampleIndex)
        let limit = race.track.halfWidth(.right, at: placement) - race.configuration.shipRadius
        return (limit + placement.offset) / race.configuration.shipRadius
    }

    /// Nose angle off the road's direction, radians, positive toward the
    /// inside (left).
    static func noseOff(_ race: TrackEngine) -> Double {
        let car = race.state.player
        let placement = race.track.placement(of: car.position, near: car.sampleIndex)
        let road = atan2(placement.tangent.y, placement.tangent.x)
        let off = car.heading - road
        return atan2(sin(off), cos(off))
    }

    /// Full lock toward the inside with `duty` of the ticks on the gas,
    /// holding the nose at `angle` off the road once it gets there. Ticks
    /// until the ship is a hull radius off the rail, or nil.
    static func ticksToLeave(
        _ race: inout TrackEngine,
        angle: Double = .pi / 2,
        duty: Int = 1,
        limit: Int = 240
    ) -> Int? {
        for tick in 0 ..< limit {
            let torque = noseOff(race) < angle ? 1.0 : 0.0
            race.step(input: PlayerInput(tick: 0, torque: torque, thrust: tick % duty == 0))
            if gap(race) > 1 { return tick }
        }
        return nil
    }

    /// Flies the ship through the corner piece with the nose held on the
    /// road. Seconds to reach the next piece and speed there.
    static func run(_ race: inout TrackEngine, thrust: Bool) -> (seconds: Double, speed: Double, strikes: Int) {
        let end = race.track.pieceSpans[corner].upperBound
        var strikes = 0
        for tick in 0 ..< 1200 {
            let off = noseOff(race)
            let torque = off < -0.02 ? 1.0 : off > 0.02 ? -1.0 : 0.0
            race.step(input: PlayerInput(tick: 0, torque: torque, thrust: thrust))
            strikes += race.lastEvents.filter { if case .railStrike = $0 { return true }; return false }.count
            let car = race.state.player
            if race.track.samples[car.sampleIndex].arcLength >= end {
                return (Double(tick + 1) * race.configuration.stepDuration, car.speed, strikes)
            }
        }
        return (.infinity, race.state.player.speed, strikes)
    }

    static func strikes(_ events: [TrackEvent]) -> [(severity: Double, angle: Double)] {
        events.compactMap {
            if case let .railStrike(_, _, severity, angle, _) = $0 { return (severity, angle) }
            return nil
        }
    }

    /// A ship on the straight's centre line flying `degrees` off the road
    /// into the right rail, no input, until it first strikes. The strike's
    /// speed into the rail, or 0 if it never struck, and its speed after.
    static func dive(_ track: TrackGeometry, degrees: Double, _ tweak: (inout TrackConfiguration) -> Void = { _ in }) -> (impact: Double, speed: Double) {
        let configuration = Self.configuration(tweak)
        var race = TrackEngine(track: track, configuration: configuration, laps: 3)
        let span = track.pieceSpans[straight]
        let index = track.sampleIndex(atArcLength: span.lowerBound + (span.upperBound - span.lowerBound) * 0.3)
        let sample = track.samples[index]
        let angle = degrees * .pi / 180
        let direction = sample.tangent * cos(angle) - sample.normal * sin(angle)
        race.state.cars[0].position = sample.point
        race.state.cars[0].velocity = direction * 1.35
        race.state.cars[0].heading = atan2(direction.y, direction.x)
        let placement = track.placement(of: sample.point, near: index)
        race.state.cars[0].sampleIndex = placement.sampleIndex
        race.state.cars[0].lastProgress = placement.progress
        race.state.cars[0].lapProgress = placement.progress
        race.state.cars[0].railOffset = placement.offset
        race.state.phase = .racing
        var impact = 0.0
        for _ in 0 ..< 180 {
            race.step(input: PlayerInput(tick: 0, torque: 0, thrust: false))
            for event in race.lastEvents {
                if case let .railStrike(_, _, _, _, speed) = event { impact = max(impact, speed) }
            }
        }
        return (impact, race.state.player.speed)
    }

    @Test("A berm is a cushion: it catches a dive before the rail, so a square hit lands about half as hard and a glance never strikes")
    func bermCushionsTheHit() {
        for degrees in [20.0, 45.0, 80.0] {
            let rail = Self.dive(Self.lab(), degrees: degrees)
            let berm = Self.dive(Self.lab([Self.straightBerm]), degrees: degrees)
            let bare = Self.dive(Self.lab([Self.straightBerm]), degrees: degrees) { $0.bermCushionDepth = 0 }
            print("dive \(degrees)°: rail \(rail), berm \(berm), uncushioned berm \(bare)")
            #expect(rail.impact > 0)
            #expect(berm.impact <= bare.impact * 0.6)
            if degrees > 60 { #expect(berm.impact > 0, "a square hit is still felt") }
            if degrees < 30 { #expect(berm.impact == 0 && berm.speed >= 1.35, "a glance keeps its speed") }
        }
    }

    @Test("The same corner is clearly faster on a berm than on a plain rail")
    func bermCornerIsFaster() {
        let configuration = Self.configuration {
            // Pin this lab's rail/berm contract independently of garage defaults.
            $0.bermHold = TrackConfiguration().bermHold
            $0.railHold = TrackConfiguration().railHold
        }
        for thrust in [true, false] {
            var rail = Self.riding(Self.lab(), piece: Self.corner, along: 0.02, speed: 1.35, configuration: configuration)
            var berm = Self.riding(Self.lab([Self.cornerBerm]), piece: Self.corner, along: 0.02, speed: 1.35, configuration: configuration)
            let railRun = Self.run(&rail, thrust: thrust)
            let bermRun = Self.run(&berm, thrust: thrust)
            print("corner, thrust \(thrust): rail \(railRun), berm \(bermRun)")
            #expect(bermRun.seconds < railRun.seconds * (thrust ? 0.93 : 0.8))
            #expect(bermRun.speed > railRun.speed * 1.05)
            // A berm never costs speed.
            #expect(bermRun.speed >= 1.35)
        }
    }

    @Test("The same corner is clearly stickier on a plain rail: the nose is held and speed scrapes off")
    func railCornerIsStickier() {
        let configuration = Self.configuration {
            // Pin this lab's rail/berm contract independently of garage defaults.
            $0.bermHold = TrackConfiguration().bermHold
            $0.railHold = TrackConfiguration().railHold
        }
        var rail = Self.riding(Self.lab(), piece: Self.corner, along: 0.2, speed: 1.35, configuration: configuration)
        var berm = Self.riding(Self.lab([Self.cornerBerm]), piece: Self.corner, along: 0.2, speed: 1.35, configuration: configuration)
        // Full lock toward the inside, no gas, for a third of a second.
        for _ in 0 ..< 40 {
            rail.step(input: PlayerInput(tick: 0, torque: 1, thrust: false))
            berm.step(input: PlayerInput(tick: 0, torque: 1, thrust: false))
        }
        print("corner lock: rail nose \(Self.noseOff(rail)) gap \(Self.gap(rail)) speed \(rail.state.player.speed); berm nose \(Self.noseOff(berm)) gap \(Self.gap(berm)) speed \(berm.state.player.speed)")
        #expect(Self.noseOff(rail) < 0.9)
        #expect(Self.noseOff(berm) > 1.2)
        // Steering alone throws the ship off neither. A berm corner is a
        // banked bowl, so the rider slides a little down its face.
        #expect(Self.gap(rail) < 0.5)
        // Since sim 134 nothing holds a ship at a berm's lip, so it slides
        // further down (3.05 radii here; it was held under 1.5; 3.07 measured).
        #expect(Self.gap(berm) < 4, "gap \(Self.gap(berm))")
        #expect(rail.state.player.speed < 1.35 * 0.97)
        #expect(berm.state.player.speed >= 1.35)
    }

    @Test("A berm holds the ship at part throttle and lets it go at full throttle, nose hard off")
    func bermPeelsAtFullThrottle() {
        let configuration = Self.configuration {
            // Pin this lab's rail/berm contract independently of garage defaults.
            $0.bermHold = TrackConfiguration().bermHold
            $0.railHold = TrackConfiguration().railHold
        }
        let track = Self.lab([Self.straightBerm])
        var part = Self.riding(track, piece: Self.straight, along: 0.1, speed: 1.35, configuration: configuration)
        #expect(Self.ticksToLeave(&part, angle: .pi / 4, duty: 2, limit: 150) == nil)
        var full = Self.riding(track, piece: Self.straight, along: 0.1, speed: 1.35, configuration: configuration)
        let peel = Self.ticksToLeave(&full, angle: .pi / 4, limit: 150)
        #expect(peel != nil && peel! < 90)
        // The nose is the pilot's the whole ride.
        var steer = Self.riding(track, piece: Self.straight, along: 0.1, speed: 1.35, configuration: configuration)
        for _ in 0 ..< 24 { steer.step(input: PlayerInput(tick: 0, torque: 1, thrust: false)) }
        let turned = Self.noseOff(steer)
        #expect(abs(turned - configuration.torqueRate * 24 * configuration.stepDuration) < 0.05)
        #expect(Self.gap(steer) < 0.5)
        #expect(steer.state.player.speed >= 1.35)
    }

    @Test("A plain rail is harder to leave than a berm, and still can be left")
    func railIsHarderToLeave() {
        let configuration = Self.configuration {
            // Pin this lab's rail/berm contract independently of garage defaults.
            $0.bermHold = TrackConfiguration().bermHold
            $0.railHold = TrackConfiguration().railHold
        }
        let rail = Self.lab()
        let berm = Self.lab([Self.straightBerm])
        for angle in [Double.pi / 4, .pi / 2] {
            var onRail = Self.riding(rail, piece: Self.straight, along: 0.1, speed: 1.35, configuration: configuration)
            var onBerm = Self.riding(berm, piece: Self.straight, along: 0.1, speed: 1.35, configuration: configuration)
            let railTicks = Self.ticksToLeave(&onRail, angle: angle, limit: 150) ?? 150
            let bermTicks = Self.ticksToLeave(&onBerm, angle: angle, limit: 150) ?? 150
            print("leave at \(angle): rail \(railTicks) ticks, berm \(bermTicks) ticks")
            #expect(Double(railTicks + 1) >= Double(bermTicks) * 1.4) // one fixed tick of crossing uncertainty
        }
        var pinned = Self.riding(rail, piece: Self.straight, along: 0.1, speed: 1.35, configuration: configuration)
        let leaves = Self.ticksToLeave(&pinned, limit: 150)
        #expect(leaves != nil && leaves! < 120)
        var part = Self.riding(rail, piece: Self.straight, along: 0.1, speed: 1.35, configuration: configuration)
        #expect(Self.ticksToLeave(&part, angle: .pi / 4, duty: 2, limit: 150) == nil)
    }

    @Test("Riding from a plain rail onto a berm at racing speed throws nothing")
    func bermEntryIsSmooth() {
        let configuration = Self.configuration {
            // Pin this lab's rail/berm contract independently of garage defaults.
            $0.bermHold = TrackConfiguration().bermHold
            $0.railHold = TrackConfiguration().railHold
        }
        let track = Self.lab([Self.straightBerm])
        for speed in [1.35, 2.0, 3.0] {
            var race = Self.riding(track, piece: Self.corner + 2, along: 0.8, speed: speed, configuration: configuration)
            let target = track.pieceSpans[Self.straight].lowerBound + 1.5
            var events: [TrackEvent] = []
            var inward = 0.0
            for _ in 0 ..< 600 {
                let off = Self.noseOff(race)
                let torque = off < -0.02 ? 1.0 : off > 0.02 ? -1.0 : 0.0
                race.step(input: PlayerInput(tick: 0, torque: torque, thrust: false))
                events += race.lastEvents
                let car = race.state.player
                let placement = track.placement(of: car.position, near: car.sampleIndex)
                inward = max(inward, simd_dot(car.velocity, placement.normal))
                if track.samples[car.sampleIndex].arcLength >= target { break }
            }
            let hits = Self.strikes(events)
            print("berm entry at \(speed): \(hits), peak inward \(inward)")
            #expect(!hits.contains { $0.angle == 0 }, "a kicker launch at \(speed)")
            #expect(hits.allSatisfy { $0.severity < 0.2 })
            #expect(inward < 0.15)
            #expect(Self.gap(race) < 0.5)
        }
    }
}
