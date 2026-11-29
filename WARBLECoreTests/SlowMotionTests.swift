import Foundation
import Testing
import simd
@testable import WARBLECore

/// The race clock: the whole field flies slow motion, and dips into bullet
/// time through tight corners. Physics per tick never changes.
@Suite("Slow motion")
struct SlowMotionTests {
    static func share(_ track: TrackGeometry) -> Double {
        var zone = 0.0
        for index in track.samples.indices where track.bulletZone[index] { zone += track.segmentLength[index] }
        return zone / track.totalLength
    }

    static var koru: TrackGeometry {
        TrackGeometry(blueprint: TrackCatalog.builtInBlueprints.first { $0.id == "koru" }!)
    }

    /// An engine on the default tuning, already racing, every ship parked.
    static func racing(pilots: Int = 1, configuration: TrackConfiguration? = nil) -> TrackEngine {
        var config = configuration ?? TrackTuningSnapshot.defaults.configuration
        config.rivalCount = 3
        var engine = TrackEngine(track: koru, configuration: config, laps: 3, pilots: pilots)
        engine.state.phase = .racing
        return engine
    }

    static func park(_ engine: inout TrackEngine, car: Int, at index: Int) {
        engine.state.cars[car].position = engine.track.samples[index].point
        engine.state.cars[car].velocity = .zero
        engine.state.cars[car].sampleIndex = index
    }

    static func zoneSample(_ track: TrackGeometry) -> Int {
        // Deep in a zone: a sample whose neighbours either side are zone too.
        track.samples.indices.first { index in
            (-40 ... 40).allSatisfy { track.bulletZone[(index + $0 + track.samples.count) % track.samples.count] }
        }!
    }

    static func openSample(_ track: TrackGeometry) -> Int {
        track.samples.indices.first { index in
            (-200 ... 200).allSatisfy { !track.bulletZone[(index + $0 + track.samples.count) % track.samples.count] }
        }!
    }

    static func flyIdle(_ engine: inout TrackEngine, ticks: Int, pin: [(car: Int, sample: Int)]) {
        for _ in 0 ..< ticks {
            for p in pin { park(&engine, car: p.car, at: p.sample) }
            engine.step(inputs: [0: .idle(tick: engine.state.tick), 1: .idle(tick: engine.state.tick)])
        }
    }

    @Test("Tight tracks have bullet-time corners, and they are a minority of every lap")
    func zonesCoverCorners() {
        var zoned = 0
        for blueprint in TrackCatalog.builtInBlueprints {
            let track = TrackGeometry(blueprint: blueprint)
            let share = Self.share(track)
            if share > 0 { zoned += 1 }
            #expect(share < 0.4, "\(blueprint.id) is mostly bullet time: \(share)")
            if track.curvature.map(abs).max()! > 0.6 {
                #expect(share > 0.03, "\(blueprint.id) has tight corners but no bullet zone")
            }
        }
        #expect(zoned >= TrackCatalog.builtInBlueprints.count * 3 / 4)
    }

    @Test("A hairpin bowl is always bullet time")
    func hairpinsAreZones() {
        let track = Self.koru
        #expect(track.inHairpin.contains(true))
        for index in track.samples.indices where track.inHairpin[index] { #expect(track.bulletZone[index]) }
    }

    @Test("The default race flies at 70%, and an engine built bare at full speed")
    func baseClock() {
        #expect(Self.racing().state.timeScale == 0.7)
        #expect(TrackEngine(track: Self.koru).state.timeScale == 1)
        var config = TrackTuningSnapshot.defaults.configuration
        #expect(config.bulletTime)
        config.bulletTime = false
        var engine = Self.racing(configuration: config)
        let zone = Self.zoneSample(engine.track)
        Self.flyIdle(&engine, ticks: 120, pin: [(0, zone)])
        #expect(engine.state.timeScale == 0.7)
        // 120 ticks at 70% take 1/0.7 of their game time in real seconds.
        let real = engine.state.realSeconds(stepDuration: config.stepDuration)
        #expect(abs(real - Double(engine.state.tick) * config.stepDuration / 0.7) < 1e-9)
    }

    @Test("A pilot in a bullet zone eases the clock down, and out again")
    func bulletEase() {
        var engine = Self.racing()
        let config = engine.configuration
        let zone = Self.zoneSample(engine.track)
        let open = Self.openSample(engine.track)
        var last = engine.state.timeScale
        let inTicks = Int((config.bulletInSeconds / config.stepDuration).rounded(.up)) + 1
        for _ in 0 ..< inTicks {
            Self.flyIdle(&engine, ticks: 1, pin: [(0, zone)])
            #expect(engine.state.timeScale <= last)
            last = engine.state.timeScale
        }
        #expect(abs(engine.state.timeScale - config.bulletSpeed) < 1e-9)
        #expect(abs(config.bulletSpeed - 0.7 * TrackConfiguration.bulletShare) < 1e-9)
        let outTicks = Int((config.bulletOutSeconds / config.stepDuration).rounded(.up)) + 1
        for _ in 0 ..< outTicks {
            Self.flyIdle(&engine, ticks: 1, pin: [(0, open)])
            #expect(engine.state.timeScale >= last)
            last = engine.state.timeScale
        }
        #expect(engine.state.timeScale == config.baseSpeed)
    }

    @Test("A bot in a bullet zone never slows the clock")
    func botsDoNotTrigger() {
        var engine = Self.racing()
        let zone = Self.zoneSample(engine.track)
        let open = Self.openSample(engine.track)
        Self.flyIdle(&engine, ticks: 60, pin: [(0, open), (1, zone), (2, zone)])
        #expect(engine.state.timeScale == engine.configuration.baseSpeed)
    }

    @Test("Online, a corner only goes bullet time with a rival close")
    func onlineNeedsARival() {
        var engine = Self.racing(pilots: 2)
        let zone = Self.zoneSample(engine.track)
        let open = Self.openSample(engine.track)
        // Everyone else parked far down the road.
        Self.flyIdle(&engine, ticks: 60, pin: [(0, zone), (1, open), (2, open), (3, open)])
        #expect(engine.state.timeScale == engine.configuration.baseSpeed)
        Self.flyIdle(&engine, ticks: 60, pin: [(0, zone), (1, zone), (2, open), (3, open)])
        #expect(engine.state.timeScale == engine.configuration.bulletSpeed)
    }

    @Test("The clock never touches the physics: the same pads fly the same race at any speed")
    func physicsIgnoresTheClock() {
        var slow = TrackTuningSnapshot.defaults.configuration
        slow.rivalCount = 3
        var fast = slow
        fast.baseSpeed = 1
        fast.bulletSpeed = 1 * TrackConfiguration.bulletShare
        var a = TrackEngine(track: Self.koru, configuration: slow, laps: 2, pilots: 1)
        var b = TrackEngine(track: Self.koru, configuration: fast, laps: 2, pilots: 1)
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
