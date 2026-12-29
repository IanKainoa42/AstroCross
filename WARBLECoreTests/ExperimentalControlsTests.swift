import XCTest
@testable import WARBLECore

final class ExperimentalControlsTests: XCTestCase {
    func testPresetRightHoldThrustFiresOnHoldDown() {
        let layout = ExperimentalControlPreset.rightHoldThrust.layout()
        var zone = ExperimentalZoneEngine()
        var tuning = layout.tuning
        tuning.stickRadiusPoints = 80
        zone.begin(x: 100, y: 100, time: 0)
        zone.move(x: 100, y: 170, time: 0.05)
        let out = zone.frame(bindings: layout.right, tuning: tuning, time: 0.05)
        XCTAssertTrue(out.thrustHeld)
    }

    func testLeftStickThrustWhenPushedUp() {
        let layout = ExperimentalControlPreset.leftStickThrust.layout()
        var zone = ExperimentalZoneEngine()
        zone.begin(x: 50, y: 200, time: 0)
        zone.move(x: 50, y: 110, time: 0.04)
        let out = zone.frame(bindings: layout.left, tuning: layout.tuning, time: 0.04)
        XCTAssertTrue(out.thrustHeld)
        XCTAssertGreaterThan(out.steerTorque, -0.01)
    }

    func testFlickUpFiresBoltBinding() {
        var bindings = ExperimentalZoneBindings()
        bindings[.flickUp] = .fire
        var zone = ExperimentalZoneEngine()
        var tuning = ExperimentalControlTuning.defaults
        tuning.flickSpeedPointsPerSecond = 200
        zone.begin(x: 0, y: 120, time: 0)
        zone.move(x: 0, y: 60, time: 0.02)
        zone.move(x: 0, y: 0, time: 0.04)
        let out = zone.frame(bindings: bindings, tuning: tuning, time: 0.04)
        XCTAssertTrue(out.firePulse)
    }

    func testSequenceDownUpTriggersSpecial() {
        var bindings = ExperimentalZoneBindings()
        bindings[.sequenceDownUp] = .special
        var zone = ExperimentalZoneEngine()
        zone.begin(x: 10, y: 10, time: 0)
        zone.move(x: 10, y: 90, time: 0.05)
        zone.move(x: 10, y: 5, time: 0.12)
        let out = zone.frame(bindings: bindings, tuning: .defaults, time: 0.12)
        XCTAssertTrue(out.specialPulse)
    }

    func testBindingConflictDetectsDuplicateThrust() {
        var layout = ExperimentalControlPreset.classicPads.layout()
        layout.right[.holdDown] = .thrust
        layout.right[.holdUp] = .thrust
        let conflicts = ExperimentalBindingValidator.conflicts(in: layout)
        XCTAssertFalse(conflicts.isEmpty)
        XCTAssertTrue(conflicts.contains { $0.action == .thrust })
    }

    func testMixerCombinesBothHalves() {
        var mixer = ExperimentalControlMixer()
        let layout = ExperimentalControlPreset.leftStickThrust.layout()
        mixer.left.begin(x: 50, y: 200, time: 0)
        mixer.left.move(x: 10, y: 110, time: 0.03)
        let out = mixer.frame(layout: layout, time: 0.03)
        XCTAssertGreaterThan(out.torque, 0.5)
        XCTAssertTrue(out.thrust)
    }

    func testLayoutRoundTripJSON() throws {
        let layout = ExperimentalControlPreset.classicPads.layout()
        let data = try XCTUnwrap(ExperimentalControlStorage.encodeLayout(layout))
        let decoded = try XCTUnwrap(ExperimentalControlStorage.decodeLayout(from: data))
        XCTAssertEqual(decoded, layout)
    }
}