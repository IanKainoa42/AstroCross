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
/// Build 160 cut the rebound (bermBowlReturn 0.5) and turned the drop along
/// the berm (bermBowlCarve). Sim 98 keeps the rebound cut on corner berms,
/// makes the carve a soak that only bleeds the drop (turning it along the
/// berm made speed random, see PredictableBermTests) and soaks 20 on corner
/// berms; rhythm pockets keep build 160's carve, with their own rebound
/// knob (bermPocketReturn).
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
            // Most of the speed is kept (the old even bowl kept 0.85 at 6)
            // and the berm still holds a fast ship off the rail.
            // Build 160 kept 0.81 at 6 only by turning the drop into forward
            // speed (PredictableBermTests); the climb the corner doesn't
            // hand back is the price of not being thrown.
            // Sim 132: 6 climbs nearly to the lip and pays for it. The speed
            // the top of the face used to hand out is the lip rail's now.
            // b198: the cut on the inside only tops a ship up to 8% over its top
            // speed, so these far faster test ships get less back from it.
            #expect(run.exit > speed * (speed > 5 ? 0.65 : speed > 4 ? 0.7 : 0.78), "at \(speed) exit speed \(run.exit)")
            #expect(run.rail == 0, "at \(speed) reached the rail")
        }
    }

    @Test("Rebound 1 with build 159's release is build 159's bounce (the knob has teeth)")
    func carveOffIsTheOldBounce() {
        let bounce = BermCurveTests.configuration { $0.bermBowlCarve = 0; $0.bermSquishKick = 0.6; $0.bermBowlReturn = 1; $0.bermPump = 0; $0.bermBowlWidth = 0.7 }
        let run = Self.fling(speed: 4.5, configuration: bounce)
        // Sim 140: the lip rail charges slower, so the old bounce comes back at 1.69.
        #expect(run.inward > 1.5, "159's bowl flung 2.2, got \(run.inward)")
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
            let car = berm.state.player, sample = berm.track.samples[car.sampleIndex]
            return abs(simd_dot(car.velocity, sample.normal))
        }
        var catapult = configuration
        catapult.bermBowlReturn = 1
        catapult.bermBowlCarve = 0
        catapult.bermSquishKick = 0.6
        // Build 159: 1.35 -> 3.2 in a third of a second, no gas, across the
        // road. The lip rail (sim 132) speeds a ship along the berm, but it
        // never throws one off it, whatever the bowl's rebound.
        #expect(lock(configuration) < 0.4 && lock(catapult) < 0.4, "thrown at \(lock(configuration)), \(lock(catapult))")
    }

    @MainActor @Test("Berm carve is a Race Tuning knob: it reaches the engine and clamps; online it is the stock value")
    func carveKnob() {
        #expect(TrackTuningSnapshot.defaults.configuration.bermBowlCarve == TrackTuningSnapshot.defaultBermBowlCarve)
        #expect(TrackConfiguration().bermBowlCarve == TrackTuningSnapshot.defaultBermBowlCarve)
        var tuning = TrackTuningSnapshot.defaults
        tuning.bermBowlCarve = 12
        #expect(tuning.configuration.bermBowlCarve == 12)
        #expect(TrackTuningSnapshot(bermBowlCarve: 999).bermBowlCarve == TrackTuningSnapshot.bermBowlCarveRange.upperBound)
        #expect(TrackTuningSnapshot(bermBowlCarve: .nan).bermBowlCarve == TrackTuningSnapshot.defaultBermBowlCarve)
        #expect(OnlineSeating.raceTuning(tuning, pilots: 2).bermBowlCarve == TrackTuningSnapshot.defaultBermBowlCarve)
        let defaults = UserDefaults(suiteName: "BermCarveTests-\(UUID().uuidString)")!
        #expect(TrackConfiguration().bermBowlReturn == TrackTuningSnapshot.defaultBermBowlReturn)
        #expect(TrackTuningSnapshot.defaults.configuration.bermBowlReturn == TrackTuningSnapshot.defaultBermBowlReturn)
        tuning.bermBowlReturn = 0.8
        #expect(tuning.configuration.bermBowlReturn == 0.8)
        #expect(OnlineSeating.raceTuning(tuning, pilots: 2).bermBowlReturn == TrackTuningSnapshot.defaultBermBowlReturn)
        #expect(TrackConfiguration().bermPocketReturn == TrackTuningSnapshot.defaultBermPocketReturn)
        #expect(TrackTuningSnapshot.defaults.configuration.bermPocketReturn == 0.5)
        tuning.bermPocketReturn = 0.7
        #expect(tuning.configuration.bermPocketReturn == 0.7)
        #expect(OnlineSeating.raceTuning(tuning, pilots: 2).bermPocketReturn == TrackTuningSnapshot.defaultBermPocketReturn)
        #expect(TrackTuningSnapshot(bermPocketReturn: -3).bermPocketReturn == 0)
        #expect(TrackTuningSnapshot(bermPocketReturn: .nan).bermPocketReturn == TrackTuningSnapshot.defaultBermPocketReturn)
        #expect(TrackTuningSnapshot(bermBowlReturn: 5).bermBowlReturn == 1)
        let store = TrackTuningStore(defaults: defaults)
        store.bermBowlCarve = 7
        store.bermPocketReturn = 0.4
        #expect(TrackTuningStore(defaults: defaults).snapshot.bermBowlCarve == 7)
        #expect(TrackTuningStore(defaults: defaults).snapshot.bermPocketReturn == 0.4)
        // Build 160's stored carve (30, under the old key) is not read back.
        let old = UserDefaults(suiteName: "BermCarveTests-old-\(UUID().uuidString)")!
        old.set(30.0, forKey: "warble.bermBowlCarve1")
        #expect(TrackTuningStore(defaults: old).snapshot.bermBowlCarve == TrackTuningSnapshot.defaultBermBowlCarve)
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
        var hurt: [Double] = []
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
            hurt.append(car.damage)
        }
        // Every tick the clock paid for was flown, none twice.
        pace.lostTicks = abs(Int(race.state.tick) - Int((gameTime / step).rounded(.down)))
        for k in 2 ..< shown.count {
            let d1 = shown[k - 1] - shown[k - 2], d2 = shown[k] - shown[k - 1]
            let length = max(simd_length(d1), simd_length(d2))
            guard length > 1e-6 else { continue }
            // A real hit (the hull took damage across these frames) can
            // throw the ship back; that is the flight, not the frame pacing.
            let hit = hurt[k] > hurt[k - 2]
            if simd_dot(d1, d2) < 0, !hit { pace.backwards += 1 }
            let jerk = simd_length(d2 - d1) / length
            if jerk > 0.25 { pace.hitches += 1; if inBerm[k] { pace.bermHitches += 1 } }
        }
        return pace
    }

    static let bermTracks = ["omega", "crossover", "lasso", TrackCatalog.defaultID]

    @Test("Solo draws every frame forward through berms at 120 and 60 Hz, no step dropped or doubled", arguments: [120.0, 60.0])
    func soloFramesStaySmooth(fps: Double) {
        var configuration = TrackTuningSnapshot.defaults.configuration
        configuration.bermFaceGrip = 0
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

/// Ian 2026-12-15 on build 160: "the speed changes are all fucking random...
/// the berm interaction is different and it sucks. it makes the jumps shit".
/// Build 160's carve turned the drop back down a bowl's face along the berm
/// with the speed kept, so every tick a ship sat high on the face the bowl's
/// push came out as forward speed: a coast into a berm left it anywhere from
/// -0.7 to +2.8 faster along the road (build 159: at most +0.8), depending
/// on the berm and how long the ship stayed up. And the halved rebound took
/// the pump out of the pockets that feed a jump: takeoff off a rhythm's lip
/// fell from 5.06 to 4.68 at a 3.5 entry.
@Suite("Predictable berms") struct PredictableBermTests {
    static func place(_ race: inout TrackEngine, track: TrackGeometry, position: SIMD2<Double>, velocity: SIMD2<Double>, near: Int) {
        let pl = track.placement(of: position, near: near)
        race.state.cars[0].position = position
        race.state.cars[0].velocity = velocity
        race.state.cars[0].heading = atan2(velocity.y, velocity.x)
        race.state.cars[0].sampleIndex = pl.sampleIndex
        race.state.cars[0].lastProgress = pl.progress
        race.state.cars[0].lapProgress = pl.progress
        race.state.cars[0].railOffset = pl.offset
        race.state.phase = .racing
    }

    static var tracks: [TrackGeometry] {
        TrackCatalog.onlineTracks.filter { t in t.samples.indices.contains { t.toss(at: $0) != nil } }
    }

    @Test("With the pump off a corner berm only ever moves a ship across the road, never along it, whatever the knobs", arguments: [0.0, 30.0, 60.0])
    func theBowlNeverTouchesSpeedAlongTheRoad(carve: Double) {
        var configuration = TrackTuningSnapshot.defaults.configuration
        configuration.bermFaceGrip = 0
        configuration.bermBowlCarve = carve
        // The pump (BermPumpWidthTests) is the one thing that may move
        // speed along the road, and it is off here.
        configuration.bermPump = 0
        let radius = configuration.shipRadius
        var checked = 0
        for track in Self.tracks.prefix(6) {
            for index in stride(from: 0, to: track.samples.count, by: 29) {
                for side in [RailSide.left, RailSide.right] {
                    let width = track.halfWidth(side, index: index)
                    let limit = width - radius
                    guard !TrackEngine.throwsAhead(side: side, index: index, track: track), let face = TrackEngine.bowlFace(side: side, index: index, width: width, limit: limit, track: track, configuration: configuration) else { continue }
                    let sample = track.samples[index]
                    for height in [0.2, 0.6, 0.95] {
                        for lateral in [-1.5, -0.3, 0.4, 1.5] {
                            let position = sample.point + sample.normal * (side.sign * (face.foot + height * face.depth))
                            let placement = track.placement(of: position, near: index)
                            var car = CarState(position: position, heading: atan2(sample.tangent.y, sample.tangent.x), sampleIndex: placement.sampleIndex)
                            car.velocity = sample.tangent * 3.5 + sample.normal * (side.sign * lateral)
                            car.sampleIndex = placement.sampleIndex
                            car.railOffset = placement.offset
                            let along = simd_dot(car.velocity, placement.tangent)
                            let w = track.halfWidth(side, index: placement.sampleIndex)
                            _ = TrackEngine.bowl(&car, side: side, placement: placement, width: w, limit: w - radius, track: track, configuration: configuration)
                            #expect(abs(simd_dot(car.velocity, placement.tangent) - along) < 1e-9, "\(track.blueprint.id) @\(index): along \(along) -> \(simd_dot(car.velocity, placement.tangent))")
                            checked += 1
                        }
                    }
                }
            }
        }
        #expect(checked > 100)
    }

    @Test("Coasting into a corner's berm never comes out much faster along the road")
    func coastingIntoABermIsPredictable() {
        var configuration = TrackTuningSnapshot.defaults.configuration
        configuration.bermFaceGrip = 0
        configuration.rivalCount = 0
        let radius = configuration.shipRadius
        var gains: [Double] = []
        for track in Self.tracks {
            for index in stride(from: 0, to: track.samples.count, by: 97) {
                for side in [RailSide.left, RailSide.right] {
                    let width = track.halfWidth(side, index: index)
                    guard !TrackEngine.throwsAhead(side: side, index: index, track: track), let face = TrackEngine.bowlFace(side: side, index: index, width: width, limit: width - radius, track: track, configuration: configuration) else { continue }
                    let sample = track.samples[index]
                    for speed in [2.5, 4.0] {
                        let a = 25.0 * .pi / 180
                        let direction = sample.tangent * cos(a) + sample.normal * (side.sign * sin(a))
                        var race = TrackEngine(track: track, configuration: configuration, laps: 3)
                        Self.place(&race, track: track, position: sample.point + sample.normal * (side.sign * (face.foot - 0.01)), velocity: direction * speed, near: index)
                        var entered = false
                        for _ in 0 ..< 480 {
                            race.step(input: PlayerInput(tick: 0, torque: 0, thrust: false))
                            let car = race.state.cars[0]
                            // A jump, the lip rail and a rut pay their own way (sim 132).
                            if car.wrecked || car.inRut || car.bermAirborne != nil || car.grind.active || car.landingSeconds > 0 { break }
                            let height = TrackEngine.bowlHeight(of: car, track: track, configuration: configuration)
                            if height > 0.02 { entered = true }
                            if entered, height <= 0 || side.sign * car.railOffset < face.foot - 0.02 {
                                gains.append(simd_dot(car.velocity, track.samples[car.sampleIndex].tangent) - speed * cos(a))
                                break
                            }
                        }
                    }
                }
            }
        }
        #expect(gains.count > 200)
        let mean = gains.reduce(0, +) / Double(max(1, gains.count))
        let spread = (gains.map { ($0 - mean) * ($0 - mean) }.reduce(0, +) / Double(max(1, gains.count))).squareRoot()
        // Build 160: up to +2.84, spread 0.52. Build 159: +0.80, 0.36.
        #expect((gains.max() ?? 0) < 1.0, "a coast came out \(gains.max() ?? 0) faster along the road")
        #expect(spread < 0.42, "forward speed out of a berm spread \(spread)")
    }

    /// Rides each rhythm's first pocket into its lip at 3.5 with the burn
    /// on and the nose on the road; the takeoff speed of every throw, by the
    /// engine's own leaving test (as tossFlight reads it).
    static func takeoffs(_ configuration: TrackConfiguration) -> [Double] {
        let radius = configuration.shipRadius
        var speeds: [Double] = []
        for track in tracks {
            let n = track.samples.count
            guard track.toss.count == n else { continue }
            for e in (0 ..< n) where track.toss[e] != nil && track.toss[(e + n - 1) % n] == nil {
                guard let toss = track.toss[e], !toss.ride else { continue }
                let start = track.sampleIndex(atArcLength: track.samples[e].arcLength - 0.3)
                let sample = track.samples[start]
                var race = TrackEngine(track: track, configuration: configuration, laps: 3)
                place(&race, track: track, position: sample.point + sample.normal * (toss.side.sign * (track.halfWidth(toss.side, index: start) - radius)), velocity: sample.tangent * 3.5, near: start)
                for _ in 0 ..< 720 {
                    let car = race.state.cars[0]
                    let at = track.placement(of: car.position, near: car.sampleIndex)
                    var off = car.heading - atan2(at.tangent.y, at.tangent.x)
                    off = atan2(sin(off), cos(off))
                    race.step(input: PlayerInput(tick: 0, torque: off < -0.02 ? 1 : off > 0.02 ? -1 : 0, thrust: true))
                    let now = race.state.cars[0]
                    if now.wrecked { break }
                    let was = track.placement(of: car.position, near: car.sampleIndex)
                    let here = track.placement(of: now.position, near: now.sampleIndex)
                    guard let t = track.toss(at: here.sampleIndex), !t.ride else { continue }
                    let before = track.halfWidth(t.side, index: car.sampleIndex) - t.side.sign * car.railOffset
                    let after = track.halfWidth(t.side, at: here, deformation: race.state.deformation) - t.side.sign * here.offset
                    if before < radius * 1.5, after >= radius * 1.5, t.side.sign * here.offset > 0,
                       -t.side.sign * simd_dot(now.velocity, here.normal) > 0.05 * now.speed {
                        speeds.append(now.speed)
                    }
                    _ = was
                }
            }
        }
        return speeds
    }

    @Test("Jump pocket rebound has teeth: build 159's full pump throws off the lip faster")
    func aPocketPumpsTheJump() {
        var half = TrackTuningSnapshot.defaults.configuration
        half.bermFaceGrip = 0
        half.rivalCount = 0
        #expect(half.bermPocketReturn == 0.5)
        var full = half
        full.bermPocketReturn = 1
        let pumped = Self.takeoffs(full), soft = Self.takeoffs(half)
        #expect(pumped.count > 20 && soft.count > 20, "\(pumped.count) / \(soft.count) throws")
        let pumpedMean = pumped.reduce(0, +) / Double(max(1, pumped.count))
        let softMean = soft.reduce(0, +) / Double(max(1, soft.count))
        #expect(pumpedMean > softMean * 1.03, "takeoff \(pumpedMean) pumped vs \(softMean) at build 160's 0.5")
    }

    @Test("A rhythm pocket's berm is the pocket whether or not its lip throws; a corner's is not")
    func pocketsAreFoundByTheirPins() {
        for track in Self.tracks.prefix(4) {
            for pocket in track.rhythmPockets {
                #expect(TrackEngine.throwsAhead(side: pocket.side, index: pocket.sampleIndex, track: track))
            }
        }
        let corner = BermCurveTests.corner()
        #expect(!corner.samples.indices.contains { TrackEngine.throwsAhead(side: .left, index: $0, track: corner) || TrackEngine.throwsAhead(side: .right, index: $0, track: corner) })
    }
}
