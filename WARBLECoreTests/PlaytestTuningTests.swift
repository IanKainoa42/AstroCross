import Foundation
import Testing
import simd
@testable import WARBLECore

/// Ian 2026-12-21 playtest pass: two-lap races, a real 1.3 ship size, longer
/// hulls (Nova reads nose-first), a 180 degree counter-turn.
struct PlaytestTuningTests {
    @Test("Ship size is the collision size: 1.3 by default, and it follows the dial")
    func shipSizeIsPhysical() {
        let stock = TrackTuningSnapshot.defaults
        #expect(stock.shipScale == 1.3)
        #expect(abs(stock.configuration.shipRadius - TrackConfiguration.unitShipRadius * 1.3) < 1e-12)
        var bigger = stock
        bigger.shipScale = 1.6
        #expect(abs(bigger.configuration.shipRadius - TrackConfiguration.unitShipRadius * 1.6) < 1e-12)
        var wild = stock
        wild.shipScale = 9
        #expect(wild.configuration.shipRadius == TrackConfiguration.unitShipRadius * TrackTuningSnapshot.shipScaleRange.upperBound)
        wild.shipScale = .nan
        #expect(wild.configuration.shipRadius == stock.configuration.shipRadius)
    }

    @Test("Online races fly the stock 1.3 ship whatever size the host picked")
    func onlineShipSizeIsLocked() {
        var host = TrackTuningSnapshot.defaults
        host.shipScale = 1.9
        let race = OnlineSeating.raceTuning(host, pilots: 2)
        #expect(race.shipScale == TrackTuningSnapshot.defaultShipScale)
        #expect(race.configuration.shipRadius == TrackTuningSnapshot.defaults.configuration.shipRadius)
    }

    @Test("A saved ship size outside the dial's range is pulled back into it")
    @MainActor
    func savedShipSizeIsClamped() throws {
        let suite = "warble.tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(4.2, forKey: "warble.shipScale5")
        #expect(TrackTuningStore(defaults: defaults).shipScale == TrackTuningSnapshot.shipScaleRange.upperBound)
        defaults.removeObject(forKey: "warble.shipScale5")
        // The old cosmetic value (and the old auto-laps pick) no longer apply.
        defaults.set(1.85, forKey: "warble.shipScale4")
        defaults.set(0, forKey: "warble.laps3")
        let store = TrackTuningStore(defaults: defaults)
        #expect(store.shipScale == 1.3)
        #expect(store.laps == TrackTuningSnapshot.autoLaps)
    }

    @Test("New races are on Auto; auto runs two to seven")
    func lapDefaults() {
        #expect(TrackTuningSnapshot.defaults.laps == TrackTuningSnapshot.autoLaps)
        #expect(TrackTuningSnapshot.defaults.racedLaps == TrackCatalog.laps(forLength: TrackTuningSnapshot.defaults.track.totalLength))
        #expect(TrackCatalog.laps(forLength: 10_000) == 2)
        #expect(TrackCatalog.laps(forLength: 0.5) == 7)
        #expect(TrackCatalog.laps(forLength: 0) == 2)
    }

    @Test("The counter-turn charges after half a turn")
    func counterTurnIsAHalfTurn() {
        #expect(TrackConfiguration().counterTurnRadians == .pi)
        #expect(TrackTuningSnapshot.defaults.configuration.counterTurnRadians == .pi)
    }

    @Test("Every hull is longer nose to tail than it is wide")
    func hullsReadLong() {
        for hull in Hull.allCases {
            let points = hull.spec.outline.silhouette
            let length = points.map(\.y).max()! - points.map(\.y).min()!
            let width = points.map(\.x).max()! - points.map(\.x).min()!
            #expect(length > width * 1.1, "\(hull) is \(length) long and \(width) wide")
        }
    }

    @Test("Nova points one way: one long nose spike, swept arms, a notched tail")
    func novaIsDirectional() {
        let points = Hull.comet.spec.outline.silhouette
        let ys = points.map(\.y).sorted(by: >)
        // The nose stands well clear of everything else on the hull.
        #expect(ys[0] - ys[1] >= 15)
        let length = ys.first! - ys.last!
        let width = points.map(\.x).max()! - points.map(\.x).min()!
        #expect(length >= width * 1.6)
        // The widest points (the arms) sit behind the middle of the hull.
        let widest = points.max { abs($0.x) < abs($1.x) }!
        #expect(widest.y < (ys.first! + ys.last!) / 2)
        #expect(Hull.comet.spec.outline.fitsEnvelope)
    }
}
