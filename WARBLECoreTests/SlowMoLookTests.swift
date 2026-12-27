import Foundation
import Testing
@testable import WARBLECore

@Suite struct SlowMoLookTests {
    @Test func depthFollowsTheClockAcrossItsWholeRange() {
        #expect(SlowMoLook.depth(timeScale: TrackEngine.fullClock) == 0)
        #expect(SlowMoLook.depth(timeScale: 1.4) == 0)
        #expect(abs(SlowMoLook.depth(timeScale: (TrackEngine.fullClock + TrackEngine.cornerClock) / 2) - 0.5) < 1e-9)
        #expect(SlowMoLook.depth(timeScale: TrackEngine.cornerClock) == 1)
        #expect(SlowMoLook.depth(timeScale: 0.1) == 1)
        #expect(SlowMoLook.depth(timeScale: .nan) == 0)
        // The effects' depth is full from 70%; this one still tells 0.7 from 0.55.
        #expect(SlowMoLook.depth(timeScale: 0.7) < SlowMoLook.depth(timeScale: 0.55))
    }

    @Test func gradeGrowsWithDepthAndIsUnmistakableWhenDeep() {
        let look = SlowMoLook()
        var last = -1.0
        for step in 0 ... 20 {
            let grade = look.grade(depth: Double(step) / 20)
            #expect(grade.tintAlpha >= last)
            last = grade.tintAlpha
        }
        #expect(look.grade(depth: 0) == SlowMoLook.Grade(tintAlpha: 0, vignetteAlpha: 0))
        let shallow = look.grade(depth: 0.2)
        let deep = look.grade(depth: 1)
        #expect(shallow.tintAlpha > 0 && shallow.tintAlpha < 0.05)
        #expect(deep.tintAlpha >= 0.25)
        #expect(deep.vignetteAlpha > shallow.vignetteAlpha)
    }

    @Test func intensityScalesAndZeroTurnsItOff() {
        let off = SlowMoLook(intensity: 0)
        #expect(off.grade(depth: 1) == SlowMoLook.Grade(tintAlpha: 0, vignetteAlpha: 0))
        let normal = SlowMoLook(intensity: 1).grade(depth: 1)
        let strong = SlowMoLook(intensity: 2).grade(depth: 1)
        #expect(strong.tintAlpha > normal.tintAlpha)
        #expect(strong.tintAlpha <= 0.75)
        #expect(SlowMoLook(intensity: 99).intensity == SlowMoLook.intensityRange.upperBound)
        #expect(SlowMoLook(intensity: -3).intensity == 0)
        #expect(SlowMoLook(intensity: .nan).intensity == SlowMoLook.defaultIntensity)
        #expect(SlowMoLook().grade(depth: .nan) == SlowMoLook.Grade(tintAlpha: 0, vignetteAlpha: 0))
    }

    @Test func easingApproachesWithoutOvershoot() {
        var value = 0.0
        for _ in 0 ..< 60 {
            let next = SlowMoLook.eased(current: value, toward: 1, dt: 1.0 / 60)
            #expect(next >= value && next <= 1)
            value = next
        }
        #expect(value > 0.99)
        #expect(SlowMoLook.eased(current: 0, toward: 1, dt: 5) <= 1)
        #expect(SlowMoLook.eased(current: 0.4, toward: 0.4, dt: 0.016) == 0.4)
    }

    @Test func loadsSavedLookAndFallsBackToDefaults() throws {
        let suite = "SlowMoLookTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(SlowMoLook.load(from: defaults) == SlowMoLook())
        defaults.set(0.5, forKey: SlowMoLook.intensityKey)
        defaults.set(SlowMoLook.Hue.amber.rawValue, forKey: SlowMoLook.hueKey)
        #expect(SlowMoLook.load(from: defaults) == SlowMoLook(intensity: 0.5, hue: .amber))
        defaults.set(42, forKey: SlowMoLook.hueKey)
        #expect(SlowMoLook.load(from: defaults).hue == SlowMoLook.defaultHue)
    }
}
