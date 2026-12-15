import Foundation
import Testing
import simd
@testable import WARBLECore

/// Ian 2026-12-14 on build 159 (solo): "the turns and shit are real weird
/// right now... it kind of felt like I was online almost. It was like
/// skipping". Build 159 was the first TestFlight with the steep, squishy
/// berm bowl (sim 93). The bowl is a spring: whatever sideways speed a ship
/// climbed it with came straight back the other way (the squish's release
/// kicked it harder still), so every outside berm threw the ship back across
/// the road on its own, the sideways jump a lag correction makes online.
/// Berm carve (TrackConfiguration.bermBowlCarve) turns the drop along the
/// berm instead, speed kept.
@Suite("Berm carve") struct BermCarveTests {
    /// Coast into the lab corner's outside berm with the burn held and no
    /// steer; the largest speed back across the road (toward the inside)
    /// while the corner lasts.
    static func fling(speed: Double, configuration: TrackConfiguration) -> (inward: Double, exit: Double, rail: Int, peak: Double) {
        let track = BermCurveTests.corner()
        var race = TrackEngine(track: track, configuration: configuration, laps: 3)
        let index = track.sampleIndex(atArcLength: track.pieceSpans[4].upperBound - 0.3)
        let sample = track.samples[index]
        let placement = track.placement(of: sample.point, near: index)
        race.state.cars[0].position = sample.point
        race.state.cars[0].velocity = sample.tangent * speed
        race.state.cars[0].heading = atan2(sample.tangent.y, sample.tangent.x)
        race.state.cars[0].sampleIndex = placement.sampleIndex
        race.state.cars[0].lastProgress = placement.progress
        race.state.cars[0].lapProgress = placement.progress
        race.state.cars[0].railOffset = placement.offset
        race.state.phase = .racing
        race.state.timeScale = 1
        var inward = 0.0, rail = 0, peak = 0.0
        let end = track.pieceSpans[5].upperBound
        for tick in 0 ..< 1200 {
            race.step(input: PlayerInput(tick: UInt64(tick), torque: 0, thrust: true))
            let car = race.state.player
            // A left corner: the berm is on the right, so + normal is back
            // toward the inside.
            inward = max(inward, simd_dot(car.velocity, track.samples[car.sampleIndex].normal))
            peak = max(peak, TrackEngine.bowlHeight(of: car, track: track, configuration: configuration))
            if car.railContact { rail += 1 }
            if track.samples[car.sampleIndex].arcLength > end { break }
        }
        return (inward, race.state.player.speed, rail, peak)
    }

    @Test("An outside berm turns the ship along the corner, not back across the road")
    func theBermCarvesInsteadOfBouncing() {
        let now = BermCurveTests.configuration()
        for speed in [2.5, 4.5, 6.0] {
            let run = Self.fling(speed: speed, configuration: now)
            // Build 159 flung 1.1 / 2.2 / 2.9 back across a 0.9-wide road.
            #expect(run.inward < 0.8, "at \(speed) the berm threw the ship back across the road at \(run.inward)")
            // Carving keeps most of the speed (the old even bowl kept 0.85 at
            // 6) and the berm still holds a fast ship off the rail.
            #expect(run.exit > speed * 0.8, "at \(speed) exit speed \(run.exit)")
            #expect(run.rail == 0, "at \(speed) reached the rail")
        }
    }

    @Test("Berm carve 0 with build 159's release is build 159's bounce (the knob has teeth)")
    func carveOffIsTheOldBounce() {
        let bounce = BermCurveTests.configuration { $0.bermBowlCarve = 0; $0.bermSquishKick = 0.6; $0.bermBowlReturn = 1 }
        let run = Self.fling(speed: 4.5, configuration: bounce)
        #expect(run.inward > 1.8, "159's bowl flung 2.2, got \(run.inward)")
        let carved = Self.fling(speed: 4.5, configuration: BermCurveTests.configuration())
        #expect(carved.inward < run.inward * 0.4)
    }

    @Test("A ship riding the rail onto a berm is not launched off it")
    func railRiderIsNotLaunched() {
        let configuration = RailFeelTests.configuration {
            $0.bermHold = TrackConfiguration().bermHold
            $0.railHold = TrackConfiguration().railHold
        }
        func lock(_ c: TrackConfiguration) -> Double {
            var berm = RailFeelTests.riding(RailFeelTests.lab([RailFeelTests.cornerBerm]), piece: RailFeelTests.corner, along: 0.2, speed: 1.35, configuration: c)
            for _ in 0 ..< 40 { berm.step(input: PlayerInput(tick: 0, torque: 1, thrust: false)) }
            return berm.state.player.speed
        }
        var catapult = configuration
        catapult.bermBowlReturn = 1
        catapult.bermBowlCarve = 0
        catapult.bermSquishKick = 0.6
        let launched = lock(catapult)
        let now = lock(configuration)
        // Build 159: 1.35 -> 3.2 in a third of a second, no gas.
        #expect(launched > 3, "159's bowl launched to \(launched)")
        #expect(now < launched - 0.4, "still launched: \(now) vs 159's \(launched)")
    }

    @MainActor @Test("Berm carve is a Race Tuning knob: it reaches the engine, clamps, rides the host's race")
    func carveKnob() {
        #expect(TrackTuningSnapshot.defaults.configuration.bermBowlCarve == TrackTuningSnapshot.defaultBermBowlCarve)
        #expect(TrackConfiguration().bermBowlCarve == TrackTuningSnapshot.defaultBermBowlCarve)
        var tuning = TrackTuningSnapshot.defaults
        tuning.bermBowlCarve = 12
        #expect(tuning.configuration.bermBowlCarve == 12)
        #expect(TrackTuningSnapshot(bermBowlCarve: 999).bermBowlCarve == TrackTuningSnapshot.bermBowlCarveRange.upperBound)
        #expect(TrackTuningSnapshot(bermBowlCarve: .nan).bermBowlCarve == TrackTuningSnapshot.defaultBermBowlCarve)
        #expect(OnlineSeating.raceTuning(tuning, pilots: 2).bermBowlCarve == 12)
        let defaults = UserDefaults(suiteName: "BermCarveTests-\(UUID().uuidString)")!
        #expect(TrackConfiguration().bermBowlReturn == TrackTuningSnapshot.defaultBermBowlReturn)
        #expect(TrackTuningSnapshot.defaults.configuration.bermBowlReturn == TrackTuningSnapshot.defaultBermBowlReturn)
        tuning.bermBowlReturn = 0.8
        #expect(tuning.configuration.bermBowlReturn == 0.8)
        #expect(OnlineSeating.raceTuning(tuning, pilots: 2).bermBowlReturn == 0.8)
        #expect(TrackTuningSnapshot(bermBowlReturn: 5).bermBowlReturn == 1)
        let store = TrackTuningStore(defaults: defaults)
        store.bermBowlCarve = 7
        #expect(TrackTuningStore(defaults: defaults).snapshot.bermBowlCarve == 7)
    }
}

/// Solo frame pacing (Ian 2026-12-14: "it kind of felt like I was online
/// almost... skipping"). The solo loop feeds real time x the race clock into
/// a 120 Hz fixed step and draws every ship the unflown part of a step ahead
/// (TrackSession.hostFrame / advanceForDisplay). This flies that loop at 120
/// and 60 Hz through whole laps of berm tracks and checks what reaches the
/// screen moves on smoothly: every frame forward, no step dropped or doubled,
/// and no sideways jump in a berm.
@Suite("Solo frame pacing") struct SoloFramePacingTests {
    struct Pace { var frames = 0; var hitches = 0; var bermHitches = 0; var backwards = 0; var maxSteps = 0; var lostTicks = 0 }

    static func fly(_ track: TrackGeometry, fps: Double, configuration: TrackConfiguration) -> Pace {
        var race = TrackEngine(track: track, configuration: configuration, laps: 1)
        let step = configuration.stepDuration
        var accumulator = 0.0, gameTime = 0.0
        var pace = Pace()
        var shown: [SIMD2<Double>] = []
        var inBerm: [Bool] = []
        while race.state.finishOrder.isEmpty, !race.state.player.wrecked, race.state.elapsed < 120 {
            pace.frames += 1
            let advance = (1 / fps) * race.state.timeScale
            accumulator += advance
            gameTime += advance
            var steps = 0
            while accumulator >= step {
                accumulator -= step
                var traffic = race.state.cars
                traffic.removeFirst()
                race.step(input: TrackEngine.paceCommand(
                    track: race.track, car: race.state.player, configuration: race.configuration,
                    pace: race.configuration.rivalPace, traffic: traffic, tick: race.state.tick
                ))
                steps += 1
            }
            pace.maxSteps = max(pace.maxSteps, steps)
            let car = race.state.player
            shown.append(car.position + car.velocity * accumulator)
            inBerm.append(TrackEngine.bowlHeight(of: car, track: track, configuration: configuration) > 0)
        }
        // Every tick the clock paid for was flown, none twice.
        pace.lostTicks = abs(Int(race.state.tick) - Int((gameTime / step).rounded(.down)))
        for k in 2 ..< shown.count {
            let d1 = shown[k - 1] - shown[k - 2], d2 = shown[k] - shown[k - 1]
            let length = max(simd_length(d1), simd_length(d2))
            guard length > 1e-6 else { continue }
            if simd_dot(d1, d2) < 0 { pace.backwards += 1 }
            let jerk = simd_length(d2 - d1) / length
            if jerk > 0.25 { pace.hitches += 1; if inBerm[k] { pace.bermHitches += 1 } }
        }
        return pace
    }

    static let bermTracks = ["omega", "crossover", "lasso", TrackCatalog.defaultID]

    @Test("Solo draws every frame forward through berms at 120 and 60 Hz, no step dropped or doubled", arguments: [120.0, 60.0])
    func soloFramesStaySmooth(fps: Double) {
        var configuration = TrackTuningSnapshot.defaults.configuration
        configuration.rivalCount = 3
        for id in Self.bermTracks {
            guard let track = TrackCatalog.onlineTracks.first(where: { $0.blueprint.id == id }) else {
                Issue.record("no built-in track \(id)")
                continue
            }
            let pace = Self.fly(track, fps: fps, configuration: configuration)
            #expect(pace.frames > 600, "\(id) at \(fps): \(pace.frames) frames")
            #expect(pace.backwards == 0, "\(id) at \(fps): \(pace.backwards) frames drawn backwards")
            // At 120 Hz a frame is at most one 120 Hz step (the clock is
            // never over 1); at 60 Hz, two.
            #expect(pace.maxSteps <= Int(120 / fps), "\(id) at \(fps): \(pace.maxSteps) steps in one frame")
            #expect(pace.lostTicks <= 1, "\(id) at \(fps): \(pace.lostTicks) ticks lost or doubled")
            // Visible hitches through the berms: under 1% of frames.
            #expect(Double(pace.bermHitches) < Double(pace.frames) * 0.01, "\(id) at \(fps): \(pace.bermHitches) berm hitches in \(pace.frames) frames")
        }
    }
}
