import XCTest
@testable import WARBLECore

final class ExperimentalControlsTests: XCTestCase {
    func testClassicPlusFlicksPresetBindings() {
        let layout = ExperimentalControlPreset.classicPlusFlicks.layout()
        XCTAssertEqual(layout.left[.flickUp], .gearUp)
        XCTAssertEqual(layout.left[.flickDown], .gearDown)
        XCTAssertEqual(layout.right[.flickLeft], .fire)
        XCTAssertEqual(layout.right[.flickRight], .rope)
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
        XCTAssertEqual(decoded?.left[.flickUp], .gearUp)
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
        layout.right[.flickUp] = .fire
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
