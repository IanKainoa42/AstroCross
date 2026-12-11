import Foundation
import Testing
@testable import WARBLECore

/// The 2026-12-10 defaults (pulled from Ian's iPhone) reach players who
/// already have the app, without undoing a setting they chose.
@MainActor @Suite struct DefaultsMigrationTests {
    private func fresh() -> UserDefaults {
        let name = "DefaultsMigrationTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    @Test func theNewDefaultsAreIansPhone() {
        let d = TrackTuningSnapshot.defaults
        // The berm/rail Race Tuning values are berm-bowls-ruts' (builds 151-153),
        // not the iPhone's old-physics ones: those keys were re-versioned for the
        // bowl physics and the iPhone numbers were tuned against the old berm.
        #expect(d.bermGrab == 0.2)
        #expect(d.bermHold == 0.1)
        #expect(d.insideBermDrive == 0.2)
        #expect(d.insideBermHold == 7.0)
        #expect(d.insideBermSteer == 2.5)
        #expect(d.railHold == 0.2)
        #expect(d.railScrape == 0.5)
        #expect(d.onlineFrameRate == 120)
        #expect(PreferenceDefaults.engineVolume == 0.1)
        #expect(PreferenceDefaults.sfxVolume == 0.3)
        #expect(PreferenceDefaults.uiVolume == 0.75)
        #expect(PreferenceDefaults.glanceHaptics == 1.6)
        #expect(PreferenceDefaults.cameraFollowSpeed == 12)
        #expect(PreferenceDefaults.mapCoverage(isPhone: true) == 0.37)
        #expect(PreferenceDefaults.mapCoverage(isPhone: false) == 0.5)
    }

    @Test func aSavedOldDefaultIsDroppedSoTheNewOneShowsThrough() {
        let defaults = fresh()
        defaults.set(0.2, forKey: "warble.bermGrab4")
        defaults.set(0.8, forKey: "warble.bermHold3")
        defaults.set(60, forKey: "warble.onlineFrameRate1")
        defaults.set(0.35, forKey: "engineVolume2")
        defaults.set(0.15, forKey: "engineVolume2.other")
        defaults.set(0.2, forKey: "ianMazeCoverage3")

        let cleared = DefaultsMigration.run(defaults: defaults, isPhone: true)

        #expect(Set(cleared) == ["warble.bermGrab4", "warble.bermHold3", "warble.onlineFrameRate1", "engineVolume2", "ianMazeCoverage3"])
        let store = TrackTuningStore(defaults: defaults)
        #expect(store.bermGrab == 0.2)
        #expect(store.bermHold == 0.1)
        #expect(store.onlineFrameRate == 120)
        #expect(defaults.object(forKey: "engineVolume2") == nil)
        #expect(defaults.double(forKey: "engineVolume2.other") == 0.15)
    }

    @Test func aValueSomeoneChoseIsKept() {
        let defaults = fresh()
        defaults.set(0.55, forKey: "warble.bermGrab4")
        defaults.set(120, forKey: "warble.onlineFrameRate1")
        defaults.set(0.9, forKey: "sfxVolume2")
        defaults.set(0.2, forKey: "ianMazeCoverage3")

        let cleared = DefaultsMigration.run(defaults: defaults, isPhone: false)

        // 0.2 is not an iPad's old default (0.5), so someone picked it.
        #expect(cleared.isEmpty)
        #expect(defaults.double(forKey: "warble.bermGrab4") == 0.55)
        #expect(defaults.integer(forKey: "warble.onlineFrameRate1") == 120)
        #expect(defaults.double(forKey: "sfxVolume2") == 0.9)
        #expect(defaults.double(forKey: "ianMazeCoverage3") == 0.2)
    }

    @Test func itRunsOnce() {
        let defaults = fresh()
        #expect(DefaultsMigration.run(defaults: defaults, isPhone: true).isEmpty)
        // An old default saved after the hand-over is the player's choice now.
        defaults.set(0.2, forKey: "warble.bermGrab4")
        #expect(DefaultsMigration.run(defaults: defaults, isPhone: true).isEmpty)
        #expect(defaults.double(forKey: "warble.bermGrab4") == 0.2)
    }

    @Test func aFreshInstallGetsTheNewDefaultsWithNoWrites() {
        let defaults = fresh()
        let store = TrackTuningStore(defaults: defaults)
        #expect(store.railScrape == 0.5)
        #expect(store.insideBermSteer == 2.5)
    }
}
