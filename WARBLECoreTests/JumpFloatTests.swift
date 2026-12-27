import Foundation
import Testing
import simd
@testable import WARBLECore

/// A jump off a berm runs up an invisible extension of its face and back (Ian
/// 2026-12-26), as far as its speed at the lip carries it and no other way.
@Suite struct JumpFloatTests {
    private struct Hop { var hang = 0.0, apex = 0.0, off = 0.0, jolt = 0.0, landed = CarState(position: .zero, heading: 0, sampleIndex: 0) }

    /// One jump, `speed` ship radii a second up the face at the lip, the nose
    /// turned `aim` from straight along the road (positive is back in).
    private static func hop(_ speed: Double, along: Double = 1, aim: Double = 0, float: Double? = nil, thrust: Bool = false,
                            on track: TrackGeometry = BermRig.track, at start: Int = BermRig.start, side: RailSide = .right) -> Hop? {
        var configuration = TrackTuningSnapshot(glideMode: .float, jumpFloat: float).configuration
        configuration.rivalCount = 0
        var race = TrackEngine(track: track, configuration: configuration, laps: 3)
        let sample = track.samples[start], radius = configuration.shipRadius
        let limit = track.halfWidth(side, index: start) - radius
        race.state.cars[0].position = sample.point + sample.normal * (side.sign * (limit - 0.001))
        race.state.cars[0].velocity = sample.tangent * along + sample.normal * (side.sign * speed * radius)
        race.state.cars[0].heading = atan2(sample.tangent.y, sample.tangent.x) - side.sign * aim
        race.state.cars[0].sampleIndex = start
        race.state.cars[0].lapProgress = 0.1
        race.state.phase = .racing
        var hop = Hop(), flown = false
        for _ in 0 ..< 600 {
            let before = race.state.cars[0]
            race.step(input: PlayerInput(tick: race.state.tick, torque: 0, thrust: thrust))
            let car = race.state.cars[0]
            if let air = car.bermAirborne {
                if !flown { hop.jolt = simd_length(car.velocity - before.velocity) }
                flown = true
                hop.hang += configuration.stepDuration
                hop.apex = max(hop.apex, air.height / radius)
                let edge = track.halfWidth(side, index: car.sampleIndex) - radius
                hop.off = max(hop.off, abs(car.railOffset * side.sign - edge - air.height / TrackEngine.lipRise) / radius)
            } else if flown { hop.landed = car; return hop }
        }
        return nil
    }

    @Test func heightAndTimeComeFromTheSpeedAtTheLip() throws {
        let slow = try #require(Self.hop(7)), fast = try #require(Self.hop(14)), mid = try #require(Self.hop(10))
        #expect(abs(fast.apex / slow.apex - 4) < 0.4, "\(slow.apex) then \(fast.apex)")
        #expect(abs(fast.hang / slow.hang - 2) < 0.2)
        // Neither the speed along the road nor the engine has a say.
        let quick = try #require(Self.hop(10, along: 1.6)), burning = try #require(Self.hop(10, aim: -0.8, thrust: true))
        #expect(abs(quick.apex - mid.apex) < 0.1 && abs(burning.apex - mid.apex) < 0.1)
        // Under the floor (6) a climb is not a jump: it takes the lip rail.
        #expect(Self.hop(1.5) == nil && Self.hop(5) == nil, "a slow climb takes the lip rail")
    }

    @Test func theFlightRunsStraightOnFromTheLipAndBackToIt() throws {
        let bermed = TrackCatalog.track(id: "koru")
        let corner = try #require(bermed.samples.indices.first { i in
            RailSide.allCases.contains { bermed.berm($0, at: i) > 0.95 && -bermed.curvature[i] * $0.sign > 0.2
                && bermed.berm($0, at: (i + 30) % bermed.samples.count) > 0.95 }
        })
        let side: RailSide = bermed.curvature[corner] < 0 ? .left : .right
        for hop in [try #require(Self.hop(9)), try #require(Self.hop(6, on: bermed, at: corner, side: side))] {
            #expect(hop.off < 0.25, "it strayed \(hop.off) radii off the lip's line")
            #expect(hop.jolt < 0.06, "the lip changed the ship's speed by \(hop.jolt)")
        }
    }

    @Test func landingGivesTheTakeoffSpeedBackAlongTheNose() throws {
        let radius = TrackTuningSnapshot(glideMode: .float).configuration.shipRadius
        func along(_ hop: Hop) -> Double { simd_dot(hop.landed.velocity, BermRig.track.samples[BermRig.start].tangent) }
        func inward(_ hop: Hop) -> Double { simd_dot(hop.landed.velocity, BermRig.track.samples[BermRig.start].normal) }
        // Slow along the road, so the landing stays under its ceiling.
        let onward = try #require(Self.hop(8, along: 0.6)), angled = try #require(Self.hop(8, along: 0.6, aim: .pi / 4)), square = try #require(Self.hop(8, along: 0.6, aim: .pi / 2))
        let took = 8 * radius
        #expect(abs(along(onward) - 0.6 - took) < 0.08, "\(along(onward))")
        #expect(abs(inward(angled) - took * 0.707) < 0.08 && abs(along(angled) - 0.6 - took * 0.707) < 0.08, "\(inward(angled)) \(along(angled)) \(took)")
        #expect(abs(inward(square) - took) < 0.08 && abs(along(square) - 0.6) < 0.08, "\(inward(square)) \(along(square))")
        // Aimed off the outside, it is never carried over the back.
        #expect(inward(try #require(Self.hop(8, aim: -1))) > -1e-6)
    }

    @Test func jumpFloatStretchesTheHang() throws {
        let quick = try #require(Self.hop(8, float: 1)), stock = try #require(Self.hop(8))
        #expect(abs(stock.hang / quick.hang - 1.4) < 0.15, "\(stock.hang) \(quick.hang)")
    }

    @Test func aShipTurnsALittleLooserInTheAir() {
        let configuration = TrackTuningSnapshot.defaults.configuration
        let ground = CarState(position: .zero, heading: 0, velocity: SIMD2(1, 0), sampleIndex: 0)
        var air = ground
        air.bermAirborne = BermAirborne(side: .left, height: 0.05, verticalSpeed: 0.1, faceIndex: 0)
        let steer = PlayerInput(tick: 0, torque: 1, thrust: false)
        let turned = TrackEngine.fly(air, control: steer, configuration: configuration).heading
            / TrackEngine.fly(ground, control: steer, configuration: configuration).heading
        #expect(abs(turned - TrackTuningSnapshot.defaultAirTurn) < 1e-6)
    }

    @Test func onlineFliesTheStockJump() {
        let host = TrackTuningSnapshot(jumpFloat: 3, airTurn: 2)
        let race = OnlineSeating.raceTuning(host, pilots: 2)
        #expect(race.jumpFloat == nil && race.airTurn == nil)
    }

    @MainActor @Test func the3DViewStartsOnFloatAndKeepsItsOwnPick() throws {
        let name = "JumpFloatTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let store = TrackTuningStore(defaults: defaults)
        #expect(store.glideMode == nil)
        store.use(view3D: true)
        #expect(store.glideMode == .float)
        store.glideMode = nil
        store.jumpFloat = 1.5
        store.use(view3D: false)
        store.glideMode = .surge
        defaults.set(true, forKey: "warble.view3D")
        let reopened = TrackTuningStore(defaults: defaults)
        #expect(reopened.glideMode == nil, "Classic picked for 3D stays Classic")
        #expect(reopened.snapshot.jumpFloat == 1.5)
        reopened.use(view3D: false)
        #expect(reopened.glideMode == .surge)
    }
}
