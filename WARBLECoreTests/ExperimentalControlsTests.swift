import XCTest
@testable import WARBLECore

final class ExperimentalControlsTests: XCTestCase {
    func testClassicPlusFlicksPresetBindings() {
        let layout = ExperimentalControlPreset.classicPlusFlicks.layout()
        XCTAssertEqual(layout.right[.flickUp], .gearUp)
        XCTAssertEqual(layout.right[.flickDown], .gearDown)
        XCTAssertTrue(layout.left.map.isEmpty)
        XCTAssertEqual(layout.right.map.count, 2)
    }

    func testLayoutRoundTripJSON() throws {
        let layout = ExperimentalControlPreset.classicPlusFlicks.layout()
        let data = try XCTUnwrap(ExperimentalControlStorage.encodeLayout(layout))
        let decoded = try XCTUnwrap(ExperimentalControlStorage.decodeLayout(from: data))
        XCTAssertEqual(decoded, layout)
    }

    func testMigratedLayoutUsesDefaultWhenDecodeFails() {
        let legacy = Data("{\"schemaVersion\":1}".utf8)
        let migrated = ExperimentalControlStorage.migratedLayoutData(existing: legacy)
        let decoded = ExperimentalControlStorage.decodeLayout(from: migrated)
        XCTAssertEqual(decoded?.right[.flickUp], .gearUp)
    }

    /// A v2 layout (weapons flicked on the gas pad, gears on the steer pad)
    /// moves its gears to the gas thumb and keeps the pilot's other choices.
    func testAnOlderLayoutShiftsOnTheGasPad() throws {
        var old = ExperimentalControlLayout(schemaVersion: 2)
        old.left[.flickUp] = .gearUp
        old.left[.flickDown] = .gearDown
        old.left[.doubleTap] = .fire
        old.right[.flickLeft] = .fire
        old.right[.flickRight] = .rope
        old.tuning.flickSpeedPointsPerSecond = 420
        let layout = try XCTUnwrap(ExperimentalControlStorage.decodeLayout(from: JSONEncoder().encode(old)))
        XCTAssertEqual(layout.left.map, ["doubleTap": .fire])
        XCTAssertEqual(layout.right.map, ["flickUp": .gearUp, "flickDown": .gearDown])
        XCTAssertEqual(layout.tuning.flickSpeedPointsPerSecond, 420)
    }

    /// Flies a thumb through (x, y) stops at 120 Hz without leaving the gas
    /// pad, `nil` standing still for a quarter second, and lists the shifts.
    private func shifts(_ stops: [(x: Double, y: Double, seconds: Double)]) -> [ExperimentalControlAction] {
        var rec = ExperimentalFlickRecognizer(), out: [ExperimentalControlAction] = []
        let bindings = ExperimentalControlPreset.classicPlusFlicks.layout().right
        var x = 60.0, y = 100.0, time = 1.0
        rec.began(x: x, y: y, time: time, doubleTapWindow: 0.32)
        for stop in stops {
            let steps = max(1, Int((stop.seconds * 120).rounded())), from = (x, y)
            for k in 1 ... steps {
                time += 1.0 / 120
                let share = Double(k) / Double(steps), nx = from.0 + (stop.x - from.0) * share, ny = from.1 + (stop.y - from.1) * share
                // A finger that does not move sends nothing.
                if nx == x, ny == y { continue }
                (x, y) = (nx, ny)
                rec.moved(x: x, y: y, time: time)
                out += rec.poll(bindings: bindings, tuning: .defaults, verticalOnly: false, time: time).map(\.action)
            }
        }
        return out
    }

    func testAHeldThumbShiftsAgainAndAgain() {
        // Up, back, up, back, up: three upshifts, and coming back is none.
        XCTAssertEqual(shifts([(60, 50, 0.05), (60, 100, 0.05), (60, 50, 0.05), (60, 100, 0.06), (60, 50, 0.05)]),
                       [.gearUp, .gearUp, .gearUp])
        // The same with a beat at the top of each stroke.
        XCTAssertEqual(shifts([(60, 50, 0.05), (60, 50, 0.25), (60, 100, 0.05), (60, 50, 0.05)]), [.gearUp, .gearUp])
        // Walking up the pad, resting between flicks.
        XCTAssertEqual(shifts([(60, 70, 0.04), (60, 70, 0.2), (60, 40, 0.04)]), [.gearUp, .gearUp])
    }

    func testUpThenPastTheStartIsADownshift() {
        XCTAssertEqual(shifts([(60, 60, 0.05), (60, 140, 0.08)]), [.gearUp, .gearDown])
        XCTAssertEqual(shifts([(60, 140, 0.05), (60, 100, 0.05), (60, 140, 0.05)]), [.gearDown, .gearDown])
    }

    func testAnArcShiftsButARollingThumbDoesNot() {
        // A thumb swings in an arc: up and well across.
        XCTAssertEqual(shifts([(85, 60, 0.05)]), [.gearUp])
        // Pressing harder, creeping, and wiping sideways are not shifts.
        XCTAssertEqual(shifts([(62, 92, 0.01), (60, 100, 0.01), (60, 60, 0.4), (120, 70, 0.05)]), [])
    }

    func testOneLongFlickIsOneShift() {
        XCTAssertEqual(shifts([(60, 70, 0.03), (60, 66, 0.03), (60, 20, 0.04)]), [.gearUp])
    }

    func testVerticalFlickFiresGearNotHorizontalSteer() {
        var rec = ExperimentalFlickRecognizer()
        var bindings = ExperimentalZoneBindings()
        bindings[.flickUp] = .gearUp
        var tuning = ExperimentalControlTuning.defaults
        tuning.flickSpeedPointsPerSecond = 400
        rec.began(x: 80, y: 120, time: 0, doubleTapWindow: 0.32)
        rec.moved(x: 200, y: 120, time: 0.02)
        let pulses = rec.poll(bindings: bindings, tuning: tuning, verticalOnly: true, time: 0.02)
        XCTAssertTrue(pulses.isEmpty)
        rec.moved(x: 200, y: 10, time: 0.04)
        let up = rec.poll(bindings: bindings, tuning: tuning, verticalOnly: true, time: 0.04)
        XCTAssertEqual(up.first?.action, .gearUp)
    }

    func testFlickRearmsDuringHold() {
        var rec = ExperimentalFlickRecognizer()
        var bindings = ExperimentalZoneBindings()
        bindings[.flickLeft] = .fire
        var tuning = ExperimentalControlTuning.defaults
        tuning.flickSpeedPointsPerSecond = 350
        tuning.flickRearmFraction = 0.30
        rec.began(x: 100, y: 100, time: 0, doubleTapWindow: 0.32)
        rec.moved(x: 10, y: 100, time: 0.02)
        let first = rec.poll(bindings: bindings, tuning: tuning, verticalOnly: false, time: 0.02)
        XCTAssertEqual(first.count, 1)
        rec.moved(x: 12, y: 100, time: 0.08)
        XCTAssertTrue(rec.poll(bindings: bindings, tuning: tuning, verticalOnly: false, time: 0.08).isEmpty)
        rec.moved(x: -60, y: 100, time: 0.14)
        let second = rec.poll(bindings: bindings, tuning: tuning, verticalOnly: false, time: 0.14)
        XCTAssertEqual(second.first?.action, .fire)
    }

    func testDoubleTapHistoryCanCrossTouchRecognizerInstances() {
        var first = ExperimentalFlickRecognizer()
        first.began(x: 40, y: 40, time: 0, doubleTapWindow: 0.32)
        first.ended(time: 0.1)

        var second = ExperimentalFlickRecognizer()
        var bindings = ExperimentalZoneBindings()
        bindings[.doubleTap] = .special
        second.began(
            x: 40,
            y: 40,
            time: 0.2,
            doubleTapWindow: 0.32,
            previousTapEndedAt: 0.1
        )

        XCTAssertEqual(second.poll(bindings: bindings, tuning: .defaults, verticalOnly: false, time: 0.2).first?.action, .special)
    }

    func testFullCircleBeforeQuarter() {
        var rec = ExperimentalFlickRecognizer()
        var bindings = ExperimentalZoneBindings()
        bindings[.fullCircle] = .special
        bindings[.quarterCircleForward] = .fire
        var tuning = ExperimentalControlTuning.defaults
        tuning.circleAngleTolerance = 0.8
        rec.began(x: 60, y: 60, time: 0, doubleTapWindow: 0.32)
        var t = 0.01
        let count = 36
        for i in 0 ..< count {
            let angle = Double(i) / Double(count) * 2 * .pi
            rec.moved(x: 60 + cos(angle) * 40, y: 60 + sin(angle) * 40, time: t)
            t += 0.02
        }
        let pulses = rec.poll(bindings: bindings, tuning: tuning, verticalOnly: false, time: t)
        XCTAssertEqual(pulses.first?.slot, .fullCircle)
    }

    func testBindingConflictDetectsDuplicateFire() {
        var layout = ExperimentalControlPreset.classicPlusFlicks.layout()
        layout.right[.flickLeft] = .fire
        layout.right[.flickRight] = .fire
        let conflicts = ExperimentalBindingValidator.conflicts(in: layout)
        XCTAssertTrue(conflicts.contains { $0.action == .fire && $0.zone == .right })
    }

    func testFirstShiftCountsFromThird() {
        XCTAssertEqual(Gearbox.shifted(0, by: 1), 4)
        XCTAssertEqual(Gearbox.shifted(0, by: -1), 2)
        XCTAssertEqual(Gearbox.shifted(4, by: 1), 4)
        XCTAssertEqual(Gearbox.shifted(1, by: -1), 1)
    }

    func testGearKeysShiftAndNeverStealAFlightKey() {
        let m = KeyboardControlMapping.self
        XCTAssertEqual(m.gearStep(forKeyCode: m.stockGearUp, up: m.stockGearUp, down: m.stockGearDown), 1)
        XCTAssertEqual(m.gearStep(forKeyCode: m.stockGearDown, up: m.stockGearUp, down: m.stockGearDown), -1)
        XCTAssertNil(m.gearStep(forKeyCode: 4, up: 4, down: 7))
        XCTAssertNil(m.gearStep(forKeyCode: 0, up: 0, down: 0))
        for key in m.gearKeys {
            XCTAssertNil(m.action(forKeyCode: key.code))
            XCTAssertNil(m.command(forKeyCode: key.code))
        }
    }

    /// The pads under the pause menu re-saved the layout whenever its bytes
    /// differed from a fresh encode, so the bytes must not move.
    func testSavedLayoutBytesSettle() {
        for preset in ExperimentalControlPreset.allCases {
            var data = ExperimentalControlStorage.encodeLayout(preset.layout())!
            for _ in 0..<6 {
                let next = ExperimentalControlStorage.migratedLayoutData(existing: data)
                XCTAssertEqual(next, data)
                data = next
            }
        }
    }
}
