import Foundation
import Testing
@testable import WARBLECore

@Suite struct GlideModeTests {
    let burn = PlayerInput(tick: 0, torque: 0, thrust: true)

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

    @MainActor @Test func soloOnly() throws {
        let name = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let store = TrackTuningStore(defaults: defaults)
        store.friction = 1.25
        store.glideMode = .flow
        let saved = TrackTuningStore(defaults: defaults)
        #expect(saved.snapshot.configuration.glideEnabled)
        #expect(!OnlineSeating.locked(saved.snapshot).configuration.glideEnabled)
        saved.glideMode = nil
        #expect(saved.snapshot.configuration.dragRate == 1.25)
        saved.glideMode = .float
        saved.reset()
        #expect(saved.glideMode == nil)
    }
}
