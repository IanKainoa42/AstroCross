import Foundation
import Testing
import simd
@testable import WARBLECore

/// Ian 2026-12-12: "the bowl shape... should be more exponential... the slope
/// needs to be able to go higher... it should be hard to get to the rail on a
/// really wide, really steep slope... there's no squish to it." The bowl's push
/// grows as height^bermBowlCurve, is sized for bermBowlSpeed (ships race at
/// 4-5, not terminal speed 0.5), and its top is soft (bermSquish).
@Suite("Berm curve and squish") struct BermCurveTests {
    /// A left-hand lab with a wide road and a corner (piece 5) with a berm on
    /// its outside (right) rail.
    static func corner(halfWidth: Double = 0.6, radius: Double = 1.5, slope: Double? = 2, bowl: Double? = 1) -> TrackGeometry {
        TrackGeometry(blueprint: TrackBlueprint(
            id: "bermcurve", name: "Berm curve", blurb: "",
            pieces: [
                .flex(halfWidth),
                .left(radius, 90, halfWidth),
                .flex(halfWidth),
                .left(radius, 90, halfWidth),
                .straight(5.0, halfWidth),
                .left(radius, 90, halfWidth),
                .straight(5.0, halfWidth),
                .left(radius, 90, halfWidth),
            ],
            berms: [.init(side: .right, from: .init(piece: 4, along: 0.5), to: .init(piece: 6, along: 0.5), slope: slope, bowl: bowl)]
        ))
    }

    static func configuration(_ tweak: (inout TrackConfiguration) -> Void = { _ in }) -> TrackConfiguration {
        var configuration = TrackTuningSnapshot.defaults.configuration
        configuration.bermFaceGrip = 0
        configuration.rivalCount = 0
        tweak(&configuration)
        return configuration
    }

    /// The old bowl: an even parabola sized off terminal speed, hard face.
    static func oldBowl(_ c: inout TrackConfiguration) {
        c.bermBowlCurve = 1
        c.bermBowlSpeed = 0
        c.bermSquish = 0
    }

    /// Coast (no burn, no steer) on the centreline into the corner at speed:
    /// the road bends away and the ship runs up the outside berm.
    static func coast(_ track: TrackGeometry, speed: Double, configuration: TrackConfiguration) -> (railTicks: Int, peak: Double) {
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
        var rail = 0, peak = 0.0
        let end = track.pieceSpans[5].upperBound
        for tick in 0 ..< 1200 {
            race.step(input: PlayerInput(tick: UInt64(tick), torque: 0, thrust: false))
            let car = race.state.player
            if car.railContact { rail += 1 }
            peak = max(peak, TrackEngine.bowlHeight(of: car, track: track, configuration: configuration))
            if track.samples[car.sampleIndex].arcLength > end { break }
        }
        return (rail, peak)
    }

    @Test("Full speed into a wide, steep berm is turned back before the rail")
    func fullSpeedHoldsOffTheRail() {
        let track = Self.corner()
        for speed in [4.5, 5.5] {
            let run = Self.coast(track, speed: speed, configuration: Self.configuration())
            #expect(run.railTicks == 0, "at \(speed) the ship reached the rail (\(run.railTicks) ticks)")
            #expect(run.peak < 0.99, "at \(speed) the ship topped the bowl (peak \(run.peak))")
        }
        // The old bowl let the same ship ride the rail.
        let old = Self.coast(track, speed: 4.5, configuration: Self.configuration(Self.oldBowl))
        #expect(old.railTicks > 10, "the old bowl should have let 4.5 reach the rail, got \(old.railTicks)")
    }

    @Test("Way over the berm's speed still reaches the rail")
    func overspeedReachesTheRail() {
        let run = Self.coast(Self.corner(), speed: 9, configuration: Self.configuration())
        #expect(run.railTicks > 0, "an overspeed entry must still be able to top the bowl")
        #expect(run.peak >= 0.99)
    }

    /// The push down the face after one tick, for a ship sitting still at
    /// a height on the straight's berm.
    static func push(at height: Double, configuration: TrackConfiguration, track: TrackGeometry = RailFeelTests.lab([RailFeelTests.straightBerm])) -> Double {
        let span = track.pieceSpans[RailFeelTests.straight]
        let index = track.sampleIndex(atArcLength: (span.lowerBound + span.upperBound) / 2)
        let sample = track.samples[index]
        let width = track.halfWidth(.right, index: index)
        let limit = width - configuration.shipRadius
        let face = TrackEngine.bowlFace(side: .right, index: index, width: width, limit: limit, track: track, configuration: configuration)!
        var race = TrackEngine(track: track, configuration: configuration, laps: 3)
        let position = sample.point - sample.normal * (face.foot + height * face.depth)
        let placement = track.placement(of: position, near: index)
        race.state.cars[0].position = position
        race.state.cars[0].velocity = .zero
        race.state.cars[0].heading = atan2(sample.tangent.y, sample.tangent.x)
        race.state.cars[0].sampleIndex = placement.sampleIndex
        race.state.cars[0].lastProgress = placement.progress
        race.state.cars[0].lapProgress = placement.progress
        race.state.cars[0].railOffset = placement.offset
        race.state.phase = .racing
        race.step(input: PlayerInput(tick: 0, torque: 0, thrust: false))
        return simd_dot(race.state.player.velocity, sample.normal)
    }

    @Test("The rendered grade matches a coasting ship’s acceleration")
    func renderedBowlGrade() throws {
        // Isolate the bowl from the automatic centre rut on legacy tracks.
        var blueprint = RailFeelTests.lab([RailFeelTests.straightBerm]).blueprint
        blueprint.insideBerms = []
        let track = TrackGeometry(blueprint: blueprint)
        let span = track.pieceSpans[RailFeelTests.straight]
        let index = track.sampleIndex(atArcLength: (span.lowerBound + span.upperBound) / 2)
        for mode in [nil, GlideMode.float, .flow, .surge] {
            var config = TrackTuningSnapshot(glideMode: mode).configuration
            config.bermSquish = 0
            config.bermBowlCarve = 0
            config.bermPump = 0
            config.rivalCount = 0
            let profile = try #require(TrackEngine.bowlProfile(side: .right, index: index, track: track, configuration: config))
            for h in [0.25, 0.5, 0.9] {
                let delta = 0.00001
                let grade = (profile.climbWork(at: h + delta) - profile.climbWork(at: h - delta)) / (2 * delta * profile.depth)
                let measured = Self.push(at: h, configuration: config, track: track) / config.stepDuration
                #expect(abs(grade - measured) < 0.00001)
            }
        }
    }

    @Test("A flat berm disappears and steeper or narrower glide bowls read stronger")
    func renderedBowlSettings() throws {
        var config = TrackTuningSnapshot(glideMode: .flow).configuration
        func profile(slope: Double, width: Double) -> TrackEngine.BowlProfile? {
            var berm = RailFeelTests.straightBerm
            berm.slope = slope
            berm.bowl = width
            let track = RailFeelTests.lab([berm])
            let index = track.sampleIndex(atArcLength: track.pieceSpans[RailFeelTests.straight].lowerBound + 2)
            return TrackEngine.bowlProfile(side: .right, index: index, track: track, configuration: config)
        }
        #expect(profile(slope: 0, width: 1) == nil)
        let gentle = try #require(profile(slope: 0.5, width: 1))
        let steep = try #require(profile(slope: 2, width: 1))
        let narrow = try #require(profile(slope: 2, width: 0.5))
        #expect(abs(steep.climbWork(at: 0.7) - 4 * gentle.climbWork(at: 0.7)) < 1e-9)
        #expect(abs(narrow.lipPull - 2 * steep.lipPull) < 1e-9)
        #expect(abs(steep.climbWork(at: 1) - narrow.climbWork(at: 1)) < 1e-9)
        config.bermBowlCurve = 6
        let late = try #require(profile(slope: 2, width: 1))
        #expect(late.climbWork(at: 0.5) < steep.climbWork(at: 0.5))
        #expect(late.lipPull > steep.lipPull)
    }

    @Test("Opposing wide faces meet where the ship switches sides")
    func renderedBowlOverlap() throws {
        var left = RailFeelTests.straightBerm
        left.side = .left
        left.bowl = 1.8
        var right = RailFeelTests.straightBerm
        right.bowl = 1.25
        let track = RailFeelTests.lab([left, right])
        let index = track.sampleIndex(atArcLength: track.pieceSpans[RailFeelTests.straight].lowerBound + 2)
        let config = Self.configuration()
        let a = try #require(TrackEngine.bowlProfile(side: .left, index: index, track: track, configuration: config))
        let b = try #require(TrackEngine.bowlProfile(side: .right, index: index, track: track, configuration: config))
        #expect(abs(a.visibleFoot + b.visibleFoot) < 1e-9)
        for side in RailSide.allCases {
            let ride = TrackEngine.ridingBowl(offset: a.visibleFoot + side.sign * 0.001, index: index, track: track,
                                              configuration: config, width: { track.halfWidth($0, index: index) })
            #expect(ride?.side == side)
        }
    }

    @Test("The push back grows faster than the climb: gentle low, a wall near the rail")
    func pushGrowsSuperLinearly() {
        let config = Self.configuration { $0.bermSquish = 0 }
        let quarter = Self.push(at: 0.25, configuration: config)
        let half = Self.push(at: 0.5, configuration: config)
        let high = Self.push(at: 0.95, configuration: config)
        #expect(quarter > 0 && half > 0 && high > 0, "the face must push back toward the road")
        // Linear (the old bowl) doubles with height; the curve does far more.
        #expect(half / quarter > 3, "half/quarter = \(half / quarter)")
        #expect(high / half > 3, "high/half = \(high / half)")
        let old = Self.configuration(Self.oldBowl)
        let oldRatio = Self.push(at: 0.5, configuration: old) / Self.push(at: 0.25, configuration: old)
        #expect(abs(oldRatio - 2) < 0.2, "curve 1 is the old even parabola (ratio \(oldRatio))")
        // Gentler than the old bowl low down? No: sized for real speeds, it is
        // still stronger everywhere, but the most of it sits near the rail.
        #expect(high > Self.push(at: 0.95, configuration: old) * 3)
    }

    /// A ship on the straight's berm foot driving across into the face.
    static func stuff(configuration: TrackConfiguration, ticks: Int = 120) -> (peak: Double, squish: Double, rebound: Double, speedIn: Double, speedOut: Double, rail: Int) {
        let track = RailFeelTests.lab([RailFeelTests.straightBerm])
        let span = track.pieceSpans[RailFeelTests.straight]
        let index = track.sampleIndex(atArcLength: span.lowerBound + 0.3)
        let sample = track.samples[index]
        let width = track.halfWidth(.right, index: index)
        let limit = width - configuration.shipRadius
        let face = TrackEngine.bowlFace(side: .right, index: index, width: width, limit: limit, track: track, configuration: configuration)!
        var race = TrackEngine(track: track, configuration: configuration, laps: 3)
        let position = sample.point - sample.normal * face.foot
        let placement = track.placement(of: position, near: index)
        race.state.cars[0].position = position
        race.state.cars[0].velocity = sample.tangent * 3.5 - sample.normal * 2.4
        race.state.cars[0].heading = atan2(sample.tangent.y, sample.tangent.x)
        race.state.cars[0].sampleIndex = placement.sampleIndex
        race.state.cars[0].lastProgress = placement.progress
        race.state.cars[0].lapProgress = placement.progress
        race.state.cars[0].railOffset = placement.offset
        race.state.phase = .racing
        race.state.timeScale = 1
        let speedIn = race.state.player.speed
        var peak = 0.0, squish = 0.0, rail = 0, rebound = 0.0
        for tick in 0 ..< ticks {
            race.step(input: PlayerInput(tick: UInt64(tick), torque: 0, thrust: false))
            let car = race.state.player
            peak = max(peak, TrackEngine.bowlHeight(of: car, track: track, configuration: configuration))
            squish = max(squish, TrackEngine.bowlSquish(of: car, track: track, configuration: configuration))
            // Only the berm's own (right) rail.
            if car.railContact, car.railOffset < 0 { rail += 1 }
            let here = track.placement(of: car.position, near: car.sampleIndex)
            if here.offset < 0 { rebound = max(rebound, simd_dot(car.velocity, here.normal)) }
        }
        return (peak, squish, rebound, speedIn, race.state.player.speed, rail)
    }

    @Test("Squish: loading into the top compresses (speed toward the rail soaks, the hull squashes), then lets go along the berm")
    func squishCompressesAndRebounds() {
        let soft = Self.stuff(configuration: Self.configuration { $0.bermSquish = 1 })
        let hard = Self.stuff(configuration: Self.configuration { $0.bermSquish = 0 })
        // Compression: the soft top soaks the climb, so it rides lower, and the hull squashes.
        #expect(soft.peak < hard.peak - 0.02, "soft peak \(soft.peak) vs hard \(hard.peak)")
        #expect(soft.squish > 0.3, "the hull must visibly squash (\(soft.squish))")
        #expect(hard.squish == 0)
        // Release: it comes back down off the face soft (rebound 0.5, drop soak 20), never
        // flung back across the road (build 159 sprang it out at 1+, Ian
        // 2026-12-14: "the turns... are real weird"; see BermCarveTests).
        #expect(soft.rebound < 0.8, "the ship was flung back toward the road (inward \(soft.rebound))")
        #expect(soft.rail == 0)
        // The release redirects; it never adds speed.
        #expect(soft.speedOut <= soft.speedIn + 1e-6, "squish added speed: \(soft.speedIn) -> \(soft.speedOut)")
    }

    @Test("The bowl knobs reach the engine, clamped, and a bad value falls back to the default")
    func tuningIsHonored() {
        var tuning = TrackTuningSnapshot.defaults
        #expect(tuning.configuration.bermBowlCurve == TrackTuningSnapshot.defaultBermBowlCurve)
        #expect(tuning.configuration.bermBowlSpeed == TrackTuningSnapshot.defaultBermBowlSpeed)
        #expect(tuning.configuration.bermSquish == TrackTuningSnapshot.defaultBermSquish)
        tuning.bermBowlCurve = 2
        tuning.bermBowlSpeed = 2
        tuning.bermSquish = 0.25
        #expect(tuning.configuration.bermBowlCurve == 2)
        #expect(tuning.configuration.bermBowlSpeed == 2)
        #expect(tuning.configuration.bermSquish == 0.25)
        let wild = TrackTuningSnapshot(bermBowlCurve: 99, bermBowlSpeed: -1, bermSquish: .nan)
        #expect(wild.bermBowlCurve == TrackTuningSnapshot.bermBowlCurveRange.upperBound)
        #expect(wild.bermBowlSpeed == TrackTuningSnapshot.bermBowlSpeedRange.lowerBound)
        #expect(wild.bermSquish == TrackTuningSnapshot.defaultBermSquish)
    }
}
