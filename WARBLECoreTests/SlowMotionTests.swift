import Foundation
import Testing
import simd
@testable import WARBLECore

/// The race clock follows the road: the sharpest bend is half speed, the
/// straightest road is full speed, and every bend in between sits on that
/// line. Physics per tick never changes, except that steering is paid back
/// part of what the clock takes.
@Suite("Slow motion")
struct SlowMotionTests {
    static func deepSprint(_ track: TrackGeometry) -> Int? {
        track.samples.indices.max { track.sprintZone[$0] < track.sprintZone[$1] }
    }

    static func partialSprint(_ track: TrackGeometry) -> Int? {
        track.samples.indices.first { track.sprintZone[$0] > 0.2 && track.sprintZone[$0] < 0.8 }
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
        // Skipping the countdown: a race already under way flies at its clock.
        engine.state.timeScale = config.baseSpeed
        return engine
    }

    static func park(_ engine: inout TrackEngine, car: Int, at index: Int) {
        engine.state.cars[car].position = engine.track.samples[index].point
        engine.state.cars[car].velocity = .zero
        engine.state.cars[car].sampleIndex = index
    }

    static func zoneSample(_ track: TrackGeometry) -> Int { deepSprint(track)! }

    static func openSample(_ track: TrackGeometry) -> Int {
        track.samples.indices.min { track.sprintZone[$0] < track.sprintZone[$1] }!
    }

    static func flyIdle(_ engine: inout TrackEngine, ticks: Int, pin: [(car: Int, sample: Int)]) {
        for _ in 0 ..< ticks {
            for p in pin { park(&engine, car: p.car, at: p.sample) }
            engine.step(inputs: [0: .idle(tick: engine.state.tick), 1: .idle(tick: engine.state.tick)])
        }
    }

    @Test("The sharpest bend is the slow end and the straightest road is full speed")
    func theRoadIsASpectrum() {
        for blueprint in TrackCatalog.builtInBlueprints {
            let track = TrackGeometry(blueprint: blueprint)
            let zone = track.sprintZone
            #expect(abs((zone.min() ?? 1) - 0) < 1e-9, "\(blueprint.id) sharp end")
            #expect(abs((zone.max() ?? 0) - 1) < 1e-9, "\(blueprint.id) straight end")
            let mids = zone.filter { $0 > 0.15 && $0 < 0.85 }.count
            #expect(mids > 8, "\(blueprint.id) has no road between the ends")
            if track.inHairpin.contains(true) {
                let hairpin = track.samples.indices.filter { track.inHairpin[$0] }.map { zone[$0] }.min() ?? 1
                let straight = zone.max() ?? 0
                #expect(hairpin < straight, "\(blueprint.id) hairpin is not slower than its straight")
                // The square-root contrast lifts every bend off the floor so mild
                // turns read apart from tight ones (Ian 2026-12-03); a hairpin
                // still sits in the slow half.
                #expect(hairpin < 0.5, "\(blueprint.id) hairpin sits at \(hairpin)")
            }
        }
    }

    @Test("The countdown runs at full speed on the slow default tuning, hold and all")
    func theCountdownIsNotTimeScaled() {
        var config = TrackTuningSnapshot.defaults.configuration
        #expect(config.baseSpeed == 0.7 && config.sprintStraights, "the default race is slow motion")
        config.rivalCount = 3
        let hold = 1.25
        var engine = TrackEngine(track: Self.sprintTrack, configuration: config, laps: 3, pilots: 1, startHold: hold)
        let step = config.stepDuration
        let lightsOutAt = config.stagingSeconds + config.countdownSeconds + hold
        #expect(engine.state.timeScale == 1)
        #expect(TrackEngine.countdownClock == 1)

        // The host's frame loop: `elapsed * timeScale` into the accumulator,
        // one 60 Hz frame at a time. Real seconds until the green.
        var accumulator = 0.0
        var real = 0.0
        var greenAt: Double?
        var lightsLit: [Double] = []
        var shown = 0
        let frame = 1.0 / 60
        while real < 20, greenAt == nil {
            real += frame
            accumulator += frame * engine.state.timeScale
            while accumulator >= step, greenAt == nil {
                accumulator -= step
                engine.step(inputs: [0: .idle(tick: engine.state.tick)])
                if engine.state.phase == .countdown {
                    #expect(engine.state.timeScale == 1, "tick \(engine.state.tick) clock \(engine.state.timeScale)")
                    #expect(engine.state.slowSeconds == 0)
                    let lights = TrackEngine.redLights(tick: engine.state.tick, configuration: config)
                    if lights > shown { shown = lights; lightsLit.append(real) }
                } else {
                    greenAt = real
                }
            }
        }
        let green = try! #require(greenAt)
        // Real seconds equal game seconds, to a frame or two.
        #expect(abs(green - lightsOutAt) < 3 * frame, "green after \(green) s, want \(lightsOutAt)")
        // At the old 0.7 clock this took lightsOutAt / 0.7 = 8.9 s.
        #expect(green < lightsOutAt / 0.7 - 2)
        #expect(lightsLit.count == 3)
        for (offset, at) in lightsLit.enumerated() {
            let want = config.stagingSeconds + Double(offset) * config.countdownSeconds / 3
            #expect(abs(at - want) < 3 * frame, "red \(offset + 1) at \(at) s, want \(want)")
        }
        // Real time and game time still agree at the green; the slow clock
        // starts there and eases in, never snapping.
        #expect(abs(engine.state.realSeconds(stepDuration: step) - Double(engine.state.tick) * step) < 1e-9)
        var last = engine.state.timeScale
        var low = last
        for _ in 0 ..< Int(3 / step) {
            engine.step(inputs: [0: .idle(tick: engine.state.tick)])
            #expect(abs(engine.state.timeScale - last) < 0.01, "the clock jumped")
            last = engine.state.timeScale
            low = min(low, last)
        }
        #expect(low < 0.9, "slow motion starts after the green")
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

    @Test("A pilot on the straight eases the clock up to full, and a bend brings it down to half")
    func sprintEase() {
        var engine = Self.racing()
        let config = engine.configuration
        let zone = Self.zoneSample(engine.track)
        let open = Self.openSample(engine.track)
        var last = engine.state.timeScale
        let settle = Int((6 * config.clockEaseSeconds / config.stepDuration).rounded(.up))
        for _ in 0 ..< settle {
            Self.flyIdle(&engine, ticks: 1, pin: [(0, zone)])
            #expect(engine.state.timeScale >= last)
            last = engine.state.timeScale
        }
        #expect(abs(engine.state.timeScale - config.sprintSpeed) < 0.01)
        #expect(config.sprintSpeed == TrackEngine.fullClock)
        for _ in 0 ..< settle {
            Self.flyIdle(&engine, ticks: 1, pin: [(0, open)])
            #expect(engine.state.timeScale <= last)
            last = engine.state.timeScale
        }
        #expect(abs(engine.state.timeScale - TrackEngine.cornerClock) < 0.01)
    }

    @Test("Flown round any lap the clock fades, never jumps, and rarely tops out")
    func theClockFadesRoundTheLap() {
        let config = TrackTuningSnapshot.defaults.configuration
        let dt = config.stepDuration
        for blueprint in TrackCatalog.builtInBlueprints {
            let track = TrackGeometry(blueprint: blueprint)
            let zone = track.sprintZone
            var scale = config.baseSpeed
            var fastest = 0.0
            var ticks = 0
            var topped = 0
            // Two laps at a racing 1.5 units a game second; the second counts.
            for lap in 0 ..< 2 {
                var at = 0.0
                var index = 0
                while index < zone.count - 1 {
                    at += 1.5 * dt
                    while index < zone.count - 1, track.samples[index + 1].arcLength <= at { index += 1 }
                    let target = TrackEngine.cornerClock + (config.sprintSpeed - TrackEngine.cornerClock) * zone[index]
                    let next = TrackEngine.eased(scale, toward: target, configuration: config)
                    if lap == 1 {
                        fastest = max(fastest, abs(next - scale) / (dt / scale))
                        ticks += 1
                        if next >= 0.98 { topped += 1 }
                    }
                    scale = next
                }
            }
            // The whole half-to-full swing takes well over a second.
            #expect(fastest < 0.4, "\(blueprint.id) clock moves \(fastest)/s")
            #expect(Double(topped) / Double(ticks) < 0.2, "\(blueprint.id) at full speed \(Double(topped) / Double(ticks)) of the lap")
        }
    }

    @Test("A bot on a sprint straight never speeds the clock up")
    func botsDoNotTrigger() {
        var engine = Self.racing()
        let zone = Self.zoneSample(engine.track)
        let open = Self.openSample(engine.track)
        Self.flyIdle(&engine, ticks: 600, pin: [(0, open), (1, zone), (2, zone)])
        #expect(abs(engine.state.timeScale - TrackEngine.cornerClock) < 0.01)
    }

    @Test("Online, the average of every pilot's road sets the clock")
    func onlineAveragesEveryPilot() {
        var engine = Self.racing(pilots: 2)
        let zone = Self.zoneSample(engine.track)
        let open = Self.openSample(engine.track)
        let mean = (TrackEngine.cornerClock + engine.configuration.sprintSpeed) / 2
        // One in a bend and one on a straight: halfway, not the bend's half speed.
        Self.flyIdle(&engine, ticks: 600, pin: [(0, zone), (1, open), (2, zone), (3, zone)])
        #expect(abs(engine.state.timeScale - mean) < 0.01)
        Self.flyIdle(&engine, ticks: 600, pin: [(0, open), (1, zone), (2, open), (3, open)])
        #expect(abs(engine.state.timeScale - mean) < 0.01)
        Self.flyIdle(&engine, ticks: 600, pin: [(0, zone), (1, zone), (2, open), (3, open)])
        #expect(abs(engine.state.timeScale - engine.configuration.sprintSpeed) < 0.01)
        Self.flyIdle(&engine, ticks: 600, pin: [(0, open), (1, open), (2, zone), (3, zone)])
        #expect(abs(engine.state.timeScale - TrackEngine.cornerClock) < 0.01)
        // A wrecked pilot no longer counts toward the field's clock.
        Self.flyIdle(&engine, ticks: 600, pin: [(0, open), (1, zone)])
        #expect(abs(engine.state.timeScale - mean) < 0.01)
        engine.state.cars[0].wrecked = true
        Self.flyIdle(&engine, ticks: 600, pin: [(0, open), (1, zone)])
        #expect(abs(engine.state.timeScale - engine.configuration.sprintSpeed) < 0.01)
    }

    @Test("A short straight or sweeper eases the clock partway up")
    func partialSprintClock() {
        var engine = Self.racing(pilots: 1)
        guard let partial = Self.partialSprint(engine.track) else { return }
        let strength = engine.track.sprintZone[partial]
        let target = TrackEngine.cornerClock
            + (engine.configuration.sprintSpeed - TrackEngine.cornerClock) * strength
        Self.flyIdle(&engine, ticks: 600, pin: [(0, partial)])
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
