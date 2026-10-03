import Foundation
import Testing
import simd
@testable import WARBLECore

@Suite("Scenery")
struct SceneryTests {
    @Test("An undressed track picks the same scenery every time it is solved")
    func generatedIsStable() {
        for blueprint in TrackCatalog.builtInBlueprints {
            let a = TrackGeometry(blueprint: blueprint).scenery
            let b = TrackGeometry(blueprint: blueprint).scenery
            #expect(a == b, "\(blueprint.id) drew different scenery twice")
            #expect(!a.landmarks.isEmpty, "\(blueprint.id) has an empty sky")
        }
    }

    @Test("Generated landmarks keep off the road")
    func generatedClearsRoad() {
        // Only generated skies: a sky painted in the builder is where Ian put it.
        let painted = Set(TrackCatalog.builtInBlueprints.filter { $0.scenery != nil }.map(\.id))
        for track in TrackCatalog.onlineTracks where !painted.contains(track.id) {
            for landmark in track.scenery.landmarks where landmark.kind != .nebula {
                let nearest = track.samples.map { simd_distance($0.point, landmark.position) }.min() ?? .infinity
                #expect(nearest > landmark.size, "\(track.id): \(landmark.kind) sits under the road")
            }
        }
    }

    @Test("The built-ins do not all share one sky")
    func builtInsVary() {
        let themes = Set(TrackCatalog.onlineTracks.map(\.scenery.theme))
        #expect(themes.count >= 3)
    }

    @Test("Painted scenery round-trips, and an old track reads back undressed")
    func codable() throws {
        var blueprint = TrackCatalog.builtInBlueprints[0]
        #expect(blueprint.scenery == nil)
        let bare = try JSONEncoder().encode(blueprint)
        #expect(!String(decoding: bare, as: UTF8.self).contains("scenery"))
        blueprint.scenery = Scenery(theme: .solar, landmarks: [.init(kind: .ringed, x: 1, y: -2, hue: 0.1, turn: 0.4)])
        let decoded = try JSONDecoder().decode(TrackBlueprint.self, from: JSONEncoder().encode(blueprint))
        #expect(decoded.scenery == blueprint.scenery)
        #expect(TrackGeometry(blueprint: decoded).scenery.theme == .solar)
    }

    @Test("An empty painted sky stays empty")
    func emptyIsBare() {
        var blueprint = TrackCatalog.builtInBlueprints[0]
        blueprint.scenery = Scenery(theme: .void)
        #expect(TrackGeometry(blueprint: blueprint).scenery.landmarks.isEmpty)
    }
}
