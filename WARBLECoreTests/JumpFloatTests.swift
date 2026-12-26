import Foundation
import Testing
import simd
@testable import WARBLECore

/// A hop off a berm's lip floats (Ian 2026-12-26: "it should nt pop it
/// should float like someone snowboard racing down a hill").
@Suite struct JumpFloatTests {
    private struct Hop { var jolt = 0.0, hang = 0.0, apex = 0.0, overhang = 0.0 }

    /// Bots round Koru; every hop they finish.
    private static func hops(_ mode: GlideMode?, float: Double? = nil) -> [Hop] {
        var configuration = TrackTuningSnapshot(glideMode: mode, jumpFloat: float).configuration
        configuration.rivalCount = 5
        configuration.weaponsColdSeconds = 300
        var race = TrackEngine(track: TrackCatalog.track(id: "koru"), configuration: configuration, laps: 3)
        race.state.phase = .racing
        var open: [Int: Hop] = [:], done: [Hop] = []
        for _ in 0 ..< 120 * 25 {
            let before = race.state.cars
            race.step(input: .idle(tick: race.state.tick))
            for (i, car) in race.state.cars.enumerated() where i > 0 {
                let was = before[i].bermAirborne
                guard let air = car.bermAirborne ?? was else { continue }
                var hop = was == nil ? Hop() : open[i] ?? Hop()
                if was == nil { hop.jolt = simd_length(car.velocity - before[i].velocity) }
                hop.hang += configuration.stepDuration
                hop.apex = max(hop.apex, air.height / configuration.shipRadius)
                let limit = race.track.halfWidth(air.side, index: car.sampleIndex) - configuration.shipRadius
                hop.overhang = max(hop.overhang, (car.railOffset * air.side.sign - limit) / configuration.shipRadius)
                if car.bermAirborne == nil { done.append(hop); open[i] = nil } else { open[i] = hop }
            }
        }
        return done
    }

    @Test(arguments: [GlideMode?.none, .float]) func aHopLeavesTheLipWithoutAJolt(_ mode: GlideMode?) {
        let hops = Self.hops(mode)
        #expect(hops.count >= 3)
        for hop in hops {
            #expect(hop.jolt < 0.15, "the lip changed the ship's speed by \(hop.jolt) in one tick")
            #expect(hop.overhang < TrackEngine.airOverhang + 0.3)
            #expect(hop.apex <= TrackEngine.bermLipAirCap + 1e-6)
        }
    }

    @Test func jumpFloatStretchesTheHangNotTheHeight() throws {
        let quick = try #require(Self.hops(.float, float: 1).first), stock = try #require(Self.hops(.float).first)
        #expect(stock.hang > 1.7 * quick.hang)
        #expect(abs(stock.apex - quick.apex) < 0.3)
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
