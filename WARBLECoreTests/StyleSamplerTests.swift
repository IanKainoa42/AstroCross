import Foundation
import Testing
@testable import WARBLECore

@Suite("Style Sampler")
struct StyleSamplerTests {
    @Test("The sampler track closes and carries one of every feature")
    func oneOfEverything() {
        let blueprint = TrackCatalog.samplerBlueprint
        #expect(TrackGeometry.validate(blueprint: blueprint) == nil)
        let track = TrackCatalog.samplerTrack
        #expect(track.inHairpin.contains(true))
        #expect(track.insideLanes.count >= 3, "lanes \(track.insideLanes.count)")
        #expect(!track.blocks.isEmpty)
        #expect(!track.pads.isEmpty)
        #expect(track.bermLeft.contains { $0 > 0.5 } || track.bermRight.contains { $0 > 0.5 })
        #expect(blueprint.pieces.contains { $0.raised })
    }

    @Test("The sampler is never listed, raced or voted on")
    func hidden() {
        #expect(!TrackCatalog.contains(TrackCatalog.samplerBlueprint.id))
        #expect(!TrackCatalog.onlineTracks.contains { $0.id == TrackCatalog.samplerBlueprint.id })
    }

    @Test("With no pilots every ship is a bot, car 0 included, and it gets round")
    func allBots() {
        var engine = TrackEngine(track: TrackCatalog.samplerTrack, laps: 999, pilots: 0)
        for _ in 0 ..< 120 * 40 { engine.step(inputs: [:]) }
        #expect(engine.state.cars[0].lapProgress > 1, "car 0 at \(engine.state.cars[0].lapProgress)")
    }
}
