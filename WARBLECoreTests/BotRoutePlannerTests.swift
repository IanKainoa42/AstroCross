import Testing
import simd
@testable import WARBLECore

struct BotRoutePlannerTests {
    @Test func candidatesAreBoundedAndFiniteOnCatalogue() {
        for id in ["oval", "bristler", "crossover"] {
            var config = TrackTuningSnapshot.defaults.configuration; config.rivalCount = 1
            var engine = TrackEngine(track: TrackGeometry(blueprint: TrackCatalog.blueprint(id: id)!), configuration: config)
            CloseRacingFixtures.place(&engine, car: 0, arc: 0, speed: 0)
            for arc in stride(from: 1.0, to: engine.track.totalLength, by: 2.0) {
                CloseRacingFixtures.place(&engine, car: 1, arc: arc, speed: 1)
                let candidates = BotRoutePlanner.candidates(CloseRacingFixtures.context(engine))
                #expect(candidates.count <= 8)
                let route = BotRoutePlanner.choose(candidates, preferences: BotPreferences(seed: 2))
                #expect(route == nil || route!.utility.isFinite)
            }
        }
    }
    @Test func blockedRoadOffersPassingLines() {
        var engine = CloseRacingFixtures.engine()
        // Authored at collision radius 0.048; since 2026-12-21 the default ship is 1.3x that,
        // and at 1.3 the planner still offers both passes but scores holding the line higher.
        engine.configuration.shipRadius = TrackConfiguration.unitShipRadius
        CloseRacingFixtures.place(&engine, car: 1, arc: CloseRacingFixtures.straight, speed: 1)
        CloseRacingFixtures.place(&engine, car: 0, arc: CloseRacingFixtures.straight + 0.2, speed: 0.2)
        let candidates = BotRoutePlanner.candidates(CloseRacingFixtures.context(engine))
        let choice = BotRoutePlanner.choose(candidates, preferences: BotPreferences(seed: 1))
        #expect(choice?.maneuver == .passLeft || choice?.maneuver == .passRight)
    }
    @Test func everyPreferenceCanSelectEveryAvailableRoute() {
        // Preferences are a tie-breaker, never an ability lock.
        for seed in 0..<11 {
            for maneuver in BotManeuver.allCases {
                let only = BotRoute(maneuver: maneuver, normalizedOffset: 0, anchor: nil, utility: 1)
                #expect(BotRoutePlanner.choose([only], preferences: BotPreferences(seed: seed))?.maneuver == maneuver)
            }
        }
    }
}
