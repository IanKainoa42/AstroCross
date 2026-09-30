import Testing
import simd
@testable import WARBLECore

struct BotDriverTests {
    @Test func allRivalsStartEqual() {
        for index in 1...TrackEngine.maximumRivals {
            #expect(TrackEngine.pace(forCar: index, base: 3) == 3)
        }
    }
    @Test func preferencesPermitEveryTechnique() {
        for seed in 0..<11 {
            for maneuver in BotManeuver.allCases {
                #expect(BotPreferences(seed: seed).weight(for: maneuver) > 0)
            }
        }
    }
    @Test func unsafeRouteCannotWin() {
        let routes = [BotRoute(maneuver: .bermLeft, normalizedOffset: 0.8, anchor: nil, utility: -.infinity),
                      BotRoute(maneuver: .passRight, normalizedOffset: -0.5, anchor: nil, utility: 1)]
        #expect(BotRoutePlanner.choose(routes, preferences: BotPreferences(seed: 2))?.maneuver == .passRight)
    }
    @Test func catchUpIsBoundedAndDelayed() {
        #expect(BotCatchUp.request(gapSeconds: nil, secondsSinceImpact: 10) == 0)
        #expect(BotCatchUp.request(gapSeconds: 1.9, secondsSinceImpact: 10) == 0)
        #expect(BotCatchUp.request(gapSeconds: 8, secondsSinceImpact: 1) == 0)
        #expect(BotCatchUp.request(gapSeconds: 8, secondsSinceImpact: 10) == 0.03)
        #expect(BotCatchUp.request(gapSeconds: .nan, secondsSinceImpact: 10) == 0)
        #expect(abs(BotCatchUp.request(gapSeconds: 3.5, secondsSinceImpact: 10) - 0.015) < 1e-9)
    }
}
