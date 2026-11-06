import simd
@testable import WARBLECore

enum CloseRacingFixtures {
    static let oval = TrackGeometry(blueprint: TrackCatalog.templates.first { $0.id == "oval" }!)
    static func engine(rivals: Int = 1, pilots: Int = 1) -> TrackEngine {
        var config = TrackTuningSnapshot.defaults.configuration
        config.rivalCount = rivals
        // Fixture speeds were authored at the 1.35 / 5.0 / 0.4 handling.
        config.terminalSpeed = 1.35
        config.torqueRate = 5.0
        config.dragRate = 0.4
        return TrackEngine(track: oval, configuration: config, pilots: pilots)
    }
    static func place(_ engine: inout TrackEngine, car: Int, arc: Double, offset: Double = 0, speed: Double = 1, heading: Double? = nil) {
        let i = engine.track.sampleIndex(atArcLength: arc)
        let s = engine.track.samples[i]
        engine.state.cars[car] = CarState(position: s.point + s.normal * offset,
            heading: heading ?? atan2(s.tangent.y,s.tangent.x), velocity: s.tangent * speed,
            sampleIndex: i, lapProgress: arc / engine.track.totalLength, lastProgress: s.arcLength / engine.track.totalLength)
        engine.state.phase = .racing
    }
    static var straight: Double { let span = oval.pieceSpans[4]; return (span.lowerBound + span.upperBound) / 2 }
    static func context(_ engine: TrackEngine, car: Int = 1, cooldown: Int = 0) -> BotContext {
        BotContext(track: engine.track, configuration: engine.configuration, state: engine.state,
            carIndex: car, weaponCooldownTicks: cooldown)
    }
}
