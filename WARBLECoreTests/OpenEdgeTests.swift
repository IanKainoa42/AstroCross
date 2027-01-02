import Foundation
import simd
import Testing
@testable import WARBLECore

struct OpenEdgeTests {
    /// A pilot parked on a bare straight edge and pushed square at it.
    private func shove(open: Bool, toucher: Bool = false) -> TrackEngine {
        var tuning = TrackTuningSnapshot.defaults
        tuning.trackID = "oval"
        tuning.rivalCount = 1
        tuning.openEdges = open ? true : nil
        var engine = TrackEngine(track: tuning.track, configuration: tuning.configuration, laps: 3, pilots: 1)
        engine.state.phase = .racing
        let track = engine.track
        let index = track.samples.indices.first { i in
            abs(track.curvature[i]) < 1e-6 && TrackEngine.edgeIsOpen(.left, at: i, track: track)
                && TrackEngine.edgeIsOpen(.left, at: (i + 12) % track.samples.count, track: track)
        }!
        let sample = track.samples[(index + 6) % track.samples.count]
        engine.state.cars[0].position = sample.point + sample.normal * (track.leftWidth[index] * 0.6)
        engine.state.cars[0].velocity = sample.normal * 1.0
        engine.state.cars[0].lapProgress = 0.5
        engine.state.cars[0].lastProgress = track.placement(of: engine.state.cars[0].position).progress
        if toucher { engine.touch(0, by: 1) }
        for _ in 0 ..< 240 where !engine.state.cars[0].wrecked { engine.step(inputs: [0: PlayerInput(tick: engine.state.tick, torque: 0, thrust: false)]) }
        return engine
    }

    @Test("An open edge's rim slows a ship drifting at it: a slow one stays on, a fast one still goes over")
    func theRimResists() {
        func drift(_ speed: Double, rim: Double) -> Bool {
            var tuning = TrackTuningSnapshot.defaults
            tuning.trackID = "oval"
            tuning.rivalCount = 1
            tuning.openEdges = true
            var configuration = tuning.configuration
            configuration.edgeRim = rim
            var engine = TrackEngine(track: tuning.track, configuration: configuration, laps: 3, pilots: 1)
            engine.state.phase = .racing
            let track = engine.track
            let index = track.samples.indices.first { i in
                abs(track.curvature[i]) < 1e-6 && TrackEngine.edgeIsOpen(.left, at: i, track: track)
                    && TrackEngine.edgeIsOpen(.left, at: (i + 12) % track.samples.count, track: track)
            }!
            let sample = track.samples[(index + 6) % track.samples.count]
            engine.state.cars[0].position = sample.point + sample.normal * (track.leftWidth[index] * 0.5)
            engine.state.cars[0].velocity = sample.normal * speed
            engine.state.cars[0].lapProgress = 0.5
            engine.state.cars[0].lastProgress = track.placement(of: engine.state.cars[0].position).progress
            for _ in 0 ..< 360 where !engine.state.cars[0].wrecked { engine.step(inputs: [0: PlayerInput(tick: engine.state.tick, torque: 0, thrust: false)]) }
            return engine.state.cars[0].wrecked
        }
        #expect(drift(0.25, rim: 0))
        #expect(!drift(0.25, rim: 1))
        #expect(drift(1.5, rim: 1))
    }

    @Test("Only berms, jumps, teeth and guard rails hold a ship in: no other wall on any track")
    func onlyBermsAndJumpsHold() {
        var decks = 0
        for track in TrackCatalog.all {
            for i in track.samples.indices {
                for side in RailSide.allCases {
                    let held = track.berm(side, at: i) >= 0.1 || track.jumpZone(side, at: i) != .clear
                        || (side == .left ? track.toothLeft : track.toothRight)[i] != 0
                        || (side == .left ? track.guardLeft : track.guardRight)[i]
                    #expect(TrackEngine.edgeIsOpen(side, at: i, track: track) == !held)
                    if !held, track.height[i] > 0 { decks += 1 }
                }
            }
        }
        #expect(decks > 100, "bridges have bare edges to fall off")
    }

    @MainActor @Test("Edge friction is a slider: gentler stock, clamped, saved, and the host's online")
    func edgeFrictionSlider() {
        #expect(TrackConfiguration().edgeRim == 0)
        #expect(TrackTuningSnapshot.defaults.configuration.edgeRim == 0.35)
        var tuning = TrackTuningSnapshot.defaults
        for (set, felt) in [(0.0, 0.0), (0.7, 0.7), (9, 1)] {
            tuning.edgeRim = set
            #expect(tuning.configuration.edgeRim == felt)
            #expect(OnlineSeating.locked(tuning).edgeRim == set)
        }
        let suite = "edge-friction-\(UUID().uuidString)", defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = TrackTuningStore(defaults: defaults)
        #expect(store.snapshot.edgeRim == nil)
        store.edgeRim = 0.1
        #expect(TrackTuningStore(defaults: defaults).snapshot.configuration.edgeRim == 0.1)
    }

    @Test("With the bumpers on, a bare edge holds a ship in")
    func bumpersHold() {
        #expect(!shove(open: false).state.cars[0].wrecked)
    }

    @Test("With the bumpers off, a ship pushed over a bare edge is out")
    func overTheEdge() {
        let engine = shove(open: true)
        #expect(engine.state.cars[0].wrecked)
        #expect(engine.kills.allSatisfy { $0 == 0 })
    }

    @Test("Whoever touched it last, inside three seconds, scores the kill and a series point")
    func killScores() {
        let engine = shove(open: true, toucher: true)
        #expect(engine.state.cars[0].wrecked)
        #expect(engine.kills[1] == 1)
        var series = GrandPrix(rounds: 3, cars: 2)
        series.record([1, 0], kills: engine.kills)
        #expect(series.points(of: 1) == GrandPrix.points(forPlace: 1, round: 1, of: 3) + 1)
    }

    @Test("Over the edge a ship drifts off at the rate it left with, and never stops")
    func driftsIntoTheVoid() {
        var engine = shove(open: true)
        let drift = engine.state.cars[0].adrift
        #expect(drift != nil && simd_length(drift ?? .zero) > 0.05)
        let from = engine.state.cars[0].position
        for _ in 0 ..< 120 { engine.step(inputs: [0: PlayerInput(tick: engine.state.tick, torque: 0, thrust: false)]) }
        #expect(engine.state.cars[0].position == from)
        for _ in 0 ..< 120 { engine.driftFallen(engine.configuration.stepDuration) }
        let moved = engine.state.cars[0].position - from
        #expect(simd_length(moved - (drift ?? .zero) * (120 * engine.configuration.stepDuration)) < 1e-6)
        #expect(engine.state.cars[0].adrift == drift)
    }

    @Test("Over the edge a ship keeps spinning and shrinks as it falls")
    func voidFallSpinsAndShrinks() {
        var engine = shove(open: true)
        engine.state.cars[0].spin = 3.2
        #expect(engine.state.cars[0].adrift != nil)
        let heading0 = engine.state.cars[0].heading
        for _ in 0 ..< 60 { engine.driftFallen(engine.configuration.stepDuration) }
        #expect(engine.state.cars[0].heading != heading0)
        #expect(VoidFall.scale(voidSeconds: engine.state.cars[0].voidSeconds) < 0.9)
    }
}

struct TrailBoostTests {
    /// How hard a bolt from car 1 spins car 0 when car 1 runs in `place`.
    private func spin(last: Bool) -> Double {
        var tuning = TrackTuningSnapshot.defaults
        tuning.trackID = "oval"
        tuning.rivalCount = 3
        var configuration = tuning.configuration
        configuration.aimLaser = false
        var engine = TrackEngine(track: tuning.track, configuration: configuration, laps: 3, pilots: 1)
        engine.state.phase = .racing
        for index in engine.state.cars.indices { engine.state.cars[index].lapProgress = index == 1 ? (last ? -1 : 9) : Double(index) }
        let target = engine.state.cars[0]
        engine.state.bolts = [Bolt(owner: 1, position: target.position - SIMD2(0.05, 0.004), velocity: SIMD2(3, 0), sampleIndex: target.sampleIndex, ticksLeft: 20)]
        for _ in 0 ..< 6 { engine.step(inputs: [0: PlayerInput(tick: engine.state.tick, torque: 0, thrust: false)]) }
        return abs(engine.state.cars[0].spin)
    }

    @Test("Last place's bolt lands harder than the leader's")
    func lastPlaceHitsHarder() {
        let lead = spin(last: false), trail = spin(last: true)
        #expect(lead > 0)
        #expect(trail > lead * 1.2)
    }

    @Test("Last place has more engine than the leader, by the handicap")
    func lastPlaceIsFaster() {
        var tuning = TrackTuningSnapshot.defaults
        tuning.trackID = "oval"
        tuning.rivalCount = 3
        var engine = TrackEngine(track: tuning.track, configuration: tuning.configuration, laps: 3, pilots: 1)
        engine.state.phase = .racing
        engine.step(inputs: [0: PlayerInput(tick: engine.state.tick, torque: 0, thrust: false)])
        let order = engine.state.standings
        #expect(engine.state.cars[order.first!].trail == 0)
        #expect(engine.state.cars[order.last!].trail == 1)
        let c = engine.configuration
        #expect(abs(c.power(of: engine.state.cars[order.last!]) / c.power(of: engine.state.cars[order.first!]) - 1.06) < 1e-9)
        #expect(TrackConfiguration().trailSpeed == 0)
    }
}

struct StunAnchorTests {
    private func rearEnd(stunned: Bool) -> (ahead: Double, behind: Double) {
        let c = TrackTuningSnapshot.defaults.configuration
        var ahead = CarState(position: SIMD2(c.shipRadius * 1.9, 0), heading: 0, velocity: SIMD2(1, 0), sampleIndex: 0)
        var behind = CarState(position: .zero, heading: 0, velocity: SIMD2(3, 0), sampleIndex: 0)
        if stunned { ahead.stunSeconds = 0.5 }
        TrackEngine.shipContactPush(&behind, &ahead, normal: SIMD2(1, 0), relativeVelocity: ahead.velocity - behind.velocity, closing: 2, configuration: c)
        return (ahead.velocity.x, behind.velocity.x)
    }

    @Test("A ship run into from behind is pushed on; a stunned one is not, and the rammer pays")
    func aStunnedShipIsNotTowed() {
        let plain = rearEnd(stunned: false), shot = rearEnd(stunned: true)
        #expect(plain.ahead > 1.05)
        #expect(abs(shot.ahead - 1) < 1e-9)
        #expect(shot.behind < plain.behind)
    }
}

struct BlockAndSlingTests {
    private func spin(burning: Bool, fromBehind: Bool) -> Double {
        var tuning = TrackTuningSnapshot.defaults
        tuning.trackID = "oval"
        tuning.rivalCount = 1
        var configuration = tuning.configuration
        configuration.aimLaser = false
        configuration.trailBoost = 0
        var engine = TrackEngine(track: tuning.track, configuration: configuration, laps: 3, pilots: 2)
        engine.state.phase = .racing
        let target = engine.state.cars[0]
        let nose = SIMD2(cos(target.heading), sin(target.heading)), side = SIMD2(-nose.y, nose.x)
        let way = fromBehind ? nose : side
        engine.state.bolts = [Bolt(owner: 1, position: target.position - way * 0.05 + SIMD2(-way.y, way.x) * 0.004, velocity: way * 3, sampleIndex: target.sampleIndex, ticksLeft: 20)]
        for _ in 0 ..< 4 { engine.step(inputs: [0: PlayerInput(tick: engine.state.tick, torque: 0, thrust: burning), 1: .idle(tick: engine.state.tick)]) }
        return abs(engine.state.cars[0].spin)
    }

    @Test("A bolt up the tail of a burning ship lands soft; coasting or side-on it lands whole")
    func blockingPays() {
        let guarded = spin(burning: true, fromBehind: true)
        #expect(guarded > 0)
        #expect(guarded < spin(burning: false, fromBehind: true) * 0.5)
        #expect(guarded < spin(burning: true, fromBehind: false) * 0.5)
    }

    @Test("Letting a held ship go at the end of the safe time slings the holder at it; early drops, late backlashes")
    func theLassoIsAPass() {
        let c = TrackTuningSnapshot.defaults.configuration
        let owner = CarState(position: .zero, heading: 0, velocity: SIMD2(2, 0), sampleIndex: 0)
        let cars = [owner, CarState(position: SIMD2(1, 0), heading: 0, velocity: SIMD2(2, 0), sampleIndex: 0)]
        func release(after seconds: Double) -> CarState {
            let total = TrackEngine.ropeTicks(c, target: .car(1))
            let rope = Rope(owner: 0, target: .car(1), ticksLeft: total - Int((seconds / c.stepDuration).rounded()))
            return TrackEngine.ropeRelease(owner, rope: rope, cars: cars, configuration: c)
        }
        #expect(release(after: 0.05).velocity == owner.velocity)
        #expect(abs(release(after: c.ropeSafeSeconds - 0.05).velocity.x - (2 + c.ropeSling)) < 1e-9)
        let late = release(after: c.shipRopeSeconds - 0.02)
        #expect(late.velocity.x < 2 && late.stunSeconds > 0)
    }
}

struct IslandGapTests {
    @Test("No island leaves a gap to an edge that a hull cannot get through (Bristler pinned ships in one)")
    func everyGapFitsAHull() {
        let radius = TrackTuningSnapshot.defaults.configuration.shipRadius
        for entry in TrackCatalog.all {
            let track = TrackCatalog.track(id: entry.id)
            for (number, block) in track.blocks.enumerated() {
                let n = track.samples.count
                let per = track.totalLength / Double(n)
                let span = Int(block.reach / per)
                var least = (left: Double.infinity, right: Double.infinity)
                for d in -span ... span {
                    let k = ((block.sampleIndex + d) % n + n) % n
                    least.left = min(least.left, track.leftWidth[k] - (block.offset + block.radius))
                    least.right = min(least.right, track.rightWidth[k] + (block.offset - block.radius))
                }
                for gap in [least.left, least.right] {
                    #expect(gap <= 0 || gap >= radius * 2.2, "\(entry.id) island \(number): gap \(gap), offset \(block.offset), radius \(block.radius), hull \(radius)")
                }
            }
        }
    }
}
