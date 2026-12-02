import Foundation
import Testing
import simd
@testable import WARBLECore

/// The race clock: the whole field flies slow motion, and runs back up to
/// full speed on long straights. Physics per tick never changes, except that
/// steering is paid back part of what the clock takes.
@Suite("Slow motion")
struct SlowMotionTests {
    static func share(_ track: TrackGeometry, above strength: Double = 0.5) -> Double {
        var zone = 0.0
        for index in track.samples.indices where track.sprintZone[index] > strength { zone += track.segmentLength[index] }
        return zone / track.totalLength
    }

    static func meanSprint(_ track: TrackGeometry) -> Double {
        var weighted = 0.0
        for index in track.samples.indices { weighted += track.sprintZone[index] * track.segmentLength[index] }
        return weighted / track.totalLength
    }

    static func deepSprint(_ track: TrackGeometry) -> Int? {
        track.samples.indices.first { index in
            (-40 ... 40).allSatisfy {
                track.sprintZone[(index + $0 + track.samples.count) % track.samples.count] > 0.85
            }
        }
    }

    static func partialSprint(_ track: TrackGeometry) -> Int? {
        track.samples.indices.first { track.sprintZone[$0] > 0.15 && track.sprintZone[$0] < 0.7 }
    }

    /// The first built-in track with a sprint straight long enough to park in.
    static let sprintTrack: TrackGeometry = {
        for blueprint in TrackCatalog.builtInBlueprints {
            let track = TrackGeometry(blueprint: blueprint)
            if deepSprint(track) != nil { return track }
        }
        fatalError("no built-in track has a sprint straight")
    }()

    /// An engine on the default tuning, already racing, every ship parked.
    static func racing(pilots: Int = 1, configuration: TrackConfiguration? = nil) -> TrackEngine {
        var config = configuration ?? TrackTuningSnapshot.defaults.configuration
        config.rivalCount = 3
        var engine = TrackEngine(track: sprintTrack, configuration: config, laps: 3, pilots: pilots)
        engine.state.phase = .racing
        return engine
    }

    static func park(_ engine: inout TrackEngine, car: Int, at index: Int) {
        engine.state.cars[car].position = engine.track.samples[index].point
        engine.state.cars[car].velocity = .zero
        engine.state.cars[car].sampleIndex = index
    }

    static func zoneSample(_ track: TrackGeometry) -> Int { deepSprint(track)! }

    static func openSample(_ track: TrackGeometry) -> Int {
        track.samples.indices.first { index in
            (-200 ... 200).allSatisfy { track.sprintZone[(index + $0 + track.samples.count) % track.samples.count] < 0.05 }
        }!
    }

    static func flyIdle(_ engine: inout TrackEngine, ticks: Int, pin: [(car: Int, sample: Int)]) {
        for _ in 0 ..< ticks {
            for p in pin { park(&engine, car: p.car, at: p.sample) }
            engine.step(inputs: [0: .idle(tick: engine.state.tick), 1: .idle(tick: engine.state.tick)])
        }
    }

    @Test("Long straights are sprints, and most of every lap stays slow motion")
    func sprintsAreStraights() {
        var sprinted = 0
        for blueprint in TrackCatalog.builtInBlueprints {
            let track = TrackGeometry(blueprint: blueprint)
            let mean = Self.meanSprint(track)
            if mean > 0.05 { sprinted += 1 }
            #expect(mean < 0.55, "\(blueprint.id) reads mostly slow motion: \(mean)")
            #expect(Self.share(track, above: 0.85) < 0.52, "\(blueprint.id) full sprint road: \(Self.share(track, above: 0.85))")
            for index in track.samples.indices where track.sprintZone[index] > 0.5 {
                #expect(!track.inHairpin[index], "\(blueprint.id) sprints through a hairpin")
                #expect(abs(track.curvature[index]) < 0.6, "\(blueprint.id) sprints through a tight corner")
            }
            if let partial = Self.partialSprint(track) {
                #expect(track.sprintZone[partial] < 0.75, "\(blueprint.id) has no partial sprint straights")
            }
        }
        #expect(sprinted >= TrackCatalog.builtInBlueprints.count / 2)
    }

    @Test("The default race flies at 70%, and an engine built bare at full speed")
    func baseClock() {
        #expect(Self.racing().state.timeScale == 0.7)
        #expect(TrackEngine(track: Self.sprintTrack).state.timeScale == 1)
        var config = TrackTuningSnapshot.defaults.configuration
        #expect(config.sprintStraights)
        config.sprintStraights = false
        var engine = Self.racing(configuration: config)
        let zone = Self.zoneSample(engine.track)
        Self.flyIdle(&engine, ticks: 120, pin: [(0, zone)])
        #expect(engine.state.timeScale == 0.7)
        // 120 ticks at 70% take 1/0.7 of their game time in real seconds.
        let real = engine.state.realSeconds(stepDuration: config.stepDuration)
        #expect(abs(real - Double(engine.state.tick) * config.stepDuration / 0.7) < 1e-9)
    }

    @Test("A pilot on a sprint straight eases the clock up to full, and back down")
    func sprintEase() {
        var engine = Self.racing()
        let config = engine.configuration
        let zone = Self.zoneSample(engine.track)
        let open = Self.openSample(engine.track)
        var last = engine.state.timeScale
        let upTicks = Int((config.sprintUpSeconds / config.stepDuration).rounded(.up)) + 1
        for _ in 0 ..< upTicks {
            Self.flyIdle(&engine, ticks: 1, pin: [(0, zone)])
            #expect(engine.state.timeScale >= last)
            last = engine.state.timeScale
        }
        #expect(abs(engine.state.timeScale - config.sprintSpeed) < 1e-9)
        #expect(config.sprintSpeed == 1)
        let downTicks = Int((config.sprintDownSeconds / config.stepDuration).rounded(.up)) + 1
        for _ in 0 ..< downTicks {
            Self.flyIdle(&engine, ticks: 1, pin: [(0, open)])
            #expect(engine.state.timeScale <= last)
            last = engine.state.timeScale
        }
        #expect(abs(engine.state.timeScale - config.baseSpeed) < 1e-9)
    }

    @Test("A bot on a sprint straight never speeds the clock up")
    func botsDoNotTrigger() {
        var engine = Self.racing()
        let zone = Self.zoneSample(engine.track)
        let open = Self.openSample(engine.track)
        Self.flyIdle(&engine, ticks: 60, pin: [(0, open), (1, zone), (2, zone)])
        #expect(engine.state.timeScale == engine.configuration.baseSpeed)
    }

    @Test("Online, the clock sprints only with every pilot on sprint road")
    func onlineNeedsEveryPilot() {
        var engine = Self.racing(pilots: 2)
        let zone = Self.zoneSample(engine.track)
        let open = Self.openSample(engine.track)
        Self.flyIdle(&engine, ticks: 90, pin: [(0, zone), (1, open), (2, zone), (3, zone)])
        #expect(engine.state.timeScale == engine.configuration.baseSpeed)
        Self.flyIdle(&engine, ticks: 90, pin: [(0, zone), (1, zone), (2, open), (3, open)])
        #expect(abs(engine.state.timeScale - engine.configuration.sprintSpeed) < 1e-9)
        // A wrecked pilot no longer holds the field in slow motion.
        Self.flyIdle(&engine, ticks: 90, pin: [(0, open), (1, zone)])
        #expect(abs(engine.state.timeScale - engine.configuration.baseSpeed) < 1e-9)
        engine.state.cars[0].wrecked = true
        Self.flyIdle(&engine, ticks: 90, pin: [(0, open), (1, zone)])
        #expect(abs(engine.state.timeScale - engine.configuration.sprintSpeed) < 1e-9)
    }

    @Test("A short straight or sweeper eases the clock partway up")
    func partialSprintClock() {
        var engine = Self.racing(pilots: 1)
        guard let partial = Self.partialSprint(engine.track) else { return }
        let strength = engine.track.sprintZone[partial]
        let target = engine.configuration.baseSpeed
            + (engine.configuration.sprintSpeed - engine.configuration.baseSpeed) * strength
        Self.flyIdle(&engine, ticks: 120, pin: [(0, partial)])
        #expect(abs(engine.state.timeScale - target) < 0.05, "got \(engine.state.timeScale) want ~\(target)")
    }

    @Test("Slow motion takes less of the turn: at 70% a ship turns at 90% of its real-time rate")
    func turnBoost() {
        var config = TrackTuningSnapshot.defaults.configuration
        #expect(config.baseSpeed == 0.7)
        let realRate = config.turnBoost * 0.7
        #expect(abs(realRate - pow(0.7, 0.3)) < 1e-12)
        #expect(realRate > 0.89 && realRate < 0.91)
        config.baseSpeed = 1
        #expect(config.turnBoost == 1)
        config.baseSpeed = .nan
        #expect(config.turnBoost == 1)
    }

    /// The live clock (sprints) never reaches a tick of flight, steering
    /// included, or a guest a ping behind would fly off the host's line.
    @Test("The live clock never touches the physics")
    func physicsIgnoresTheClock() {
        var slow = TrackTuningSnapshot.defaults.configuration
        slow.rivalCount = 3
        slow.sprintStraights = false
        var fast = slow
        fast.sprintStraights = true
        var a = TrackEngine(track: Self.sprintTrack, configuration: slow, laps: 2, pilots: 1)
        var b = TrackEngine(track: Self.sprintTrack, configuration: fast, laps: 2, pilots: 1)
        for tick in 0 ..< 2400 {
            var pad = PlayerInput.idle(tick: UInt64(tick))
            pad.thrust = true
            pad.torque = tick % 240 < 40 ? 1 : 0
            a.step(inputs: [0: pad])
            b.step(inputs: [0: pad])
        }
        #expect(a.state.cars == b.state.cars)
        #expect(a.state.timeScale != b.state.timeScale || a.state.slowSeconds != b.state.slowSeconds)
    }

    @Test("In slow motion a held steer turns the nose further each tick")
    func slowClockTurnsHarder() {
        var config = TrackTuningSnapshot.defaults.configuration
        config.rivalCount = 0
        config.sprintStraights = false
        var full = config
        full.baseSpeed = 1
        func turned(_ c: TrackConfiguration) -> Double {
            var engine = TrackEngine(track: Self.sprintTrack, configuration: c, laps: 1, pilots: 1)
            engine.state.phase = .racing
            let start = engine.state.cars[0].heading
            for tick in 0 ..< 10 {
                var pad = PlayerInput.idle(tick: UInt64(tick))
                pad.torque = 1
                engine.step(inputs: [0: pad])
            }
            return abs(engine.state.cars[0].heading - start)
        }
        let ratio = turned(config) / turned(full)
        #expect(abs(ratio - config.turnBoost) < 0.05, "ratio \(ratio)")
    }

    @Test("Snapshots and deltas carry the clock")
    func wireCarriesTheClock() throws {
        var engine = Self.racing()
        let zone = Self.zoneSample(engine.track)
        Self.flyIdle(&engine, ticks: 10, pin: [(0, zone)])
        let base = RaceSnapshot(engine.state)
        Self.flyIdle(&engine, ticks: 4, pin: [(0, zone)])
        let next = RaceSnapshot(engine.state)
        #expect(Double(next.timeScale) == Double(Float(engine.state.timeScale)))
        #expect(next.slowSeconds == Double(Float(engine.state.slowSeconds)))
        let rebuilt = next.state(deformation: engine.state.deformation, rutMap: engine.state.rutMap)
        #expect(abs(rebuilt.timeScale - engine.state.timeScale) < 1e-6)
        let delta = try #require(SnapshotDelta(from: next, base: base))
        let data = try #require(CompactWire.encodeSnapshotDelta(delta))
        var at = 0
        let decoded = try CompactWire.decodeSnapshotDelta(data, at: &at)
        #expect(decoded == delta)
        let applied = try #require(decoded.applied(to: base))
        #expect(applied.timeScale == next.timeScale && applied.slowSeconds == next.slowSeconds)
        let plist = try PropertyListDecoder().decode(RaceSnapshot.self, from: PropertyListEncoder().encode(next))
        #expect(plist == next)
    }
}
