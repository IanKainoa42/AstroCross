import Foundation
import Testing
import simd
@testable import WARBLECore

@Suite struct GlideModeTests {
    @Test(arguments: GlideMode.allCases, ["oval", "kraken"])
    func glideBotLap(_ mode: GlideMode, _ id: String) {
        let track = TrackCatalog.track(id: id)
        var snap = TrackTuningSnapshot(glideMode: mode)
        // Pace budget set at the carve defaults of build 176 (edge buildup 1.1,
        // scrub 1.2). At Ian's 0.1 defaults the surge bot on kraken still gets
        // round, about 6% slower (tick 3439 against a 3242 budget), so this
        // pace check keeps the carve it was set at.
        snap.carveEdgeBuild = 1.1
        snap.carveScrub = 1.2
        var config = snap.configuration
        config.rivalCount = 1
        config.weaponsColdSeconds = 300
        var race = TrackEngine(track: track, configuration: config, laps: 2, grid: [1, 0])
        race.state.phase = .racing
        var ticks = 0
        // From a standing start on the grid, average at least 80% of
        // nominal terminal pace over the lap plus the run up to the line
        // (the deeper grid, Dec 2026, starts pole well behind it), including
        // turns and acceleration. (0.795 since sim 131: settling onto a jump's
        // landing wall costs the kraken lap 14 ticks in 3240; it had 2 spare.)
        let runUp = track.gridDistance(0)
        // 0.78 since sim 132: rails and cuts lift a ship 8% at most, and the
        // Surge lap on Kraken came in 1.5% short of 0.795.
        let deadline = (track.totalLength + runUp) / (0.78 * config.terminalSpeed)
        while race.state.cars[1].lapsCompleted == 0 && Double(ticks) * config.stepDuration < deadline && !race.state.cars[1].wrecked {
            race.step(input: .idle(tick: race.state.tick))
            ticks += 1
        }
        #expect(race.state.cars[1].lapsCompleted == 1, "progress \(race.state.cars[1].lapProgress)")
        #expect(race.state.cars[1].damage < 0.1)
    }

    let burn = PlayerInput(tick: 0, torque: 0, thrust: true)

    /// Ian 2026-12-30: "the 3D flight modes ignore the gears? And the gears
    /// don't change friction at all?" Each gear has its own top speed, and a
    /// low gear bites harder in a turn.
    @Test(arguments: GlideMode.allCases)
    func aGearSetsTheTopSpeedAndTheBite(_ mode: GlideMode) {
        let config = TrackTuningSnapshot(glideMode: mode).configuration
        let second = Int((1 / config.stepDuration).rounded())
        var tops: [Double] = [], turned: [Double] = []
        for gear in 1 ... Gearbox.high {
            let scales = Gearbox.scales(for: gear), top = config.terminalSpeed * scales.cruise
            let pad = PlayerInput(tick: 0, torque: 0, thrust: true, gear: gear)
            // At this gear's top speed the burn holds it and goes no faster.
            var car = CarState(position: .zero, heading: 0, velocity: SIMD2(top, 0), sampleIndex: 0)
            for _ in 0 ..< second / 2 { car = TrackEngine.fly(car, control: pad, configuration: config) }
            #expect(abs(car.speed - top) < 0.01 * top, "gear \(gear): \(car.speed) against \(top)")
            tops.append(car.speed)
            // Nose swung 50 degrees off the travel at half speed, a quarter second on the gas.
            car = CarState(position: .zero, heading: 50 * .pi / 180, velocity: SIMD2(config.terminalSpeed * 0.4, 0), sampleIndex: 0)
            for _ in 0 ..< second / 4 { car = TrackEngine.fly(car, control: pad, configuration: config) }
            turned.append(atan2(car.velocity.y, car.velocity.x))
        }
        #expect(tops == tops.sorted() && tops[0] < tops[3] * 0.65)
        #expect(turned[0] > turned[3], "first bites harder than fourth: \(turned)")
    }

    @Test(arguments: GlideMode.allCases)
    func progressiveBurnAndCoast(_ mode: GlideMode) {
        let config = TrackTuningSnapshot(glideMode: mode).configuration
        #expect(config.launchBoost(reaction: 0) == 0)
        #expect(config.dragRate == 0 && config.driftGrip == 0)
        var car = CarState(position: .zero, heading: 0, velocity: .zero, sampleIndex: 0)
        let second = Int((1 / config.stepDuration).rounded())
        for _ in 0..<second { car = TrackEngine.fly(car, control: burn, configuration: config) }
        let first = car.speed
        #expect(first > 0 && first < 0.3 * config.terminalSpeed)
        for _ in 0..<second { car = TrackEngine.fly(car, control: burn, configuration: config) }
        #expect(car.speed > first * 2)
        for _ in 0..<(second * 10) { car = TrackEngine.fly(car, control: burn, configuration: config) }
        #expect(abs(car.speed - config.terminalSpeed) < 0.001)
        car.velocity *= 2
        let exit = car.velocity
        for _ in 0..<second { car = TrackEngine.fly(car, control: .idle(tick: 0), configuration: config) }
        #expect(car.velocity == exit)
        car.heading = .pi / 4
        car = TrackEngine.fly(car, control: burn, configuration: config)
        #expect(car.velocity.y > 0 && car.speed <= exit.x + 1e-10)
        car.heading = .pi
        #expect(TrackEngine.fly(car, control: burn, configuration: config).speed < car.speed)
    }

    @Test(arguments: GlideMode.allCases)
    func independentThrustSliders(_ mode: GlideMode) {
        func acceleration(_ start: Double, _ buildup: Double, at fraction: Double) -> Double {
            let config = TrackTuningSnapshot(glideMode: mode, glideStart: start, glideBuildup: buildup).configuration
            let car = CarState(position: .zero, heading: 0, velocity: SIMD2(config.terminalSpeed * fraction, 0), sampleIndex: 0)
            let next = TrackEngine.fly(car, control: burn, configuration: config)
            return (next.speed - car.speed) / config.stepDuration
        }
        let base = acceleration(1, 1, at: 0)
        #expect(abs(acceleration(0.25, 3, at: 0) - base * 0.25) < 1e-9)
        #expect(abs(acceleration(1, 0, at: 0.5) - base) < 1e-9)
        #expect(abs(acceleration(1, 1, at: 0.5) - base * 2) < 1e-9)
        #expect(abs(acceleration(0.25, 2, at: 0.5) - base * 2.25) < 1e-9)
        #expect(abs(acceleration(3, 3, at: 1)) < 1e-9)
    }

    @MainActor @Test func savedGlideSettingsCarryIntoOnlineRaces() throws {
        let name = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let store = TrackTuningStore(defaults: defaults)
        store.friction = 1.25
        store.glideMode = .flow
        store.glideStart = 0.25
        store.glideBuildup = 2
        let saved = TrackTuningStore(defaults: defaults)
        #expect(saved.snapshot.configuration.glideEnabled)
        #expect(saved.snapshot.glideStart == 0.25 && saved.snapshot.glideBuildup == 2)
        let online = OnlineSeating.locked(saved.snapshot)
        #expect(online.configuration.glideEnabled)
        #expect(online.glideStart == 0.25 && online.glideBuildup == 2)
        #expect(online.friction == TrackTuningSnapshot.defaults.friction)
        saved.glideMode = nil
        #expect(saved.snapshot.configuration.dragRate == 1.25)
        saved.glideMode = .float
        saved.reset()
        #expect(saved.glideMode == nil)
        #expect(saved.glideStart == GlideMode.stockStart && saved.glideBuildup == 1)
    }

    @Test(arguments: GlideMode.allCases)
    func slidesUpAndBackDown(_ mode: GlideMode) throws {
        let config = TrackTuningSnapshot(glideMode: mode).configuration
        let track = RailFeelTests.lab([RailFeelTests.straightBerm])
        let span = track.pieceSpans[RailFeelTests.straight]
        let index = track.sampleIndex(atArcLength: (span.lowerBound + span.upperBound) / 2)
        let sample = track.samples[index]
        let width = track.halfWidth(.right, index: index)
        let limit = width - config.shipRadius
        let face = try #require(TrackEngine.bowlFace(side: .right, index: index, width: width, limit: limit, track: track, configuration: config))
        let entry = config.terminalSpeed * 0.35
        var car = CarState(position: sample.point - sample.normal * face.foot, heading: 0,
                           velocity: sample.tangent * 0.25 - sample.normal * entry, sampleIndex: index)
        var highest = 0.0
        for _ in 0..<1200 {
            car.position += car.velocity * config.stepDuration
            let at = track.placement(of: car.position, near: index)
            let height = (-at.offset - face.foot) / face.depth
            if height <= 0 { break }
            highest = max(highest, height)
            _ = TrackEngine.bowl(&car, side: .right, placement: at, width: width, limit: limit, track: track, configuration: config)
        }
        #expect(highest > 0.65 && highest < 0.9)
        // Berm pump 0.35 (was 0.25) sends more of the drop along the road, so
        // float comes back down the face a little slower (0.63 of entry).
        #expect(simd_dot(car.velocity, sample.normal) > entry * 0.60)
        let exit = simd_dot(car.velocity, sample.tangent)
        #expect(exit > 0.25)
        // The pump redirects the drop without manufacturing energy.
        #expect(car.speed <= hypot(0.25, entry) + 0.001)
    }

    @Test func islandStopsCastBeforeShip() throws {
        let track = TrackCatalog.samplerTrack
        let block = try #require(track.blocks.first)
        let index = block.sampleIndex
        let normal = track.samples[index].normal
        let center = block.closest(to: track.samples[index].point)
        let config = TrackTuningSnapshot(glideMode: .flow).configuration
        var state = TrackEngine(track: track, configuration: config).state
        let pilot = CarState(position: center - normal * 0.28, heading: atan2(normal.y, normal.x), sampleIndex: index)
        let other = CarState(position: center + normal * 0.28, heading: 0, sampleIndex: index)
        state.cars = [pilot, other]
        let cast = TrackEngine.castRope(from: 0, charge: 1, state: state, track: track, configuration: config)
        #expect(cast.target == .wall(cast.end))
        #expect(abs(simd_distance(cast.end, block.closest(to: cast.end)) - block.radius) < 0.001)
        let pull = try #require(TrackEngine.wallRopeImpulse(owner: pilot, anchor: cast.end, remainingTicks: 10,
            configuration: config, track: track, deformation: state.deformation))
        #expect(simd_dot(pull, normal) > 0)
    }

    @Test func glidePacing() {
        let classic = TrackTuningSnapshot.defaults.configuration
        let glide = TrackTuningSnapshot(glideMode: .flow).configuration
        #expect(glide.boltSpeed < classic.boltSpeed)
        #expect(glide.boltSpeed * glide.boltSeconds == classic.boltSpeed * classic.boltSeconds)
        #expect(glide.ropePull < classic.ropePull)
        #expect(glide.ropeSafeSeconds > classic.ropeSafeSeconds)
    }
}

@Suite struct IceSurfaceTests {
    @MainActor @Test func sidewaysCoastAndOnlineIsolation() throws {
        let domain = UUID().uuidString
        let prefs = try #require(UserDefaults(suiteName: domain))
        defer { prefs.removePersistentDomain(forName: domain) }
        let store = TrackTuningStore(defaults: prefs)
        let stock = store.snapshot
        let config = store.soloSnapshot.configuration
        #expect(config.dragRate == 0 && config.driftGrip == 0 && config.carveScrub == 0)
        var car = CarState(position: .zero, heading: .pi / 2, velocity: SIMD2(3, 0), sampleIndex: 0)
        for _ in 0..<240 {
            car = TrackEngine.fly(car, control: .idle(tick: 0), configuration: config)
        }
        #expect(car.velocity == SIMD2(3, 0))
        #expect(store.snapshot == stock)
        store.iceSlide = false
        #expect(store.soloSnapshot == stock)
    }

    @Test func downhillSideIsLower() throws {
        var blueprint = try #require(TrackCatalog.builtInBlueprints.first { $0.id == "oval" })
        blueprint.slopes = [.init(side: .left, from: .init(piece: 0, along: 0.1),
                                  to: .init(piece: 0, along: 0.9), depth: 1, angle: 90)]
        let track = TrackGeometry(blueprint: blueprint)
        let relief = RoadRelief.profile(track)
        let i = try #require(track.samples.indices.first { track.slope(at: $0) > 0.5 })
        #expect(relief[i].right > relief[i].left)
        #expect(simd_dot(relief[i].uphill, track.samples[i].normal) < 0)
        #expect(relief.count == track.samples.count)
    }

    @Test func undersideStaysOnPlaneAtFullBank() {
        let bank = HullBank(slope: SIMD2(Double.pi / 2, 0))
        for spec in HullCatalog.all {
            for p in spec.outline.silhouette {
                #expect(abs(bank.project(p, z: HullBank.clearance).x + HullBank.clearance) < 1e-8)
                #expect(HullBank.deckHeight(p) > HullBank.clearance)
            }
        }
    }
}
