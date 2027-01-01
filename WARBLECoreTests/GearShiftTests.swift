import Testing
import simd
@testable import WARBLECore

/// Ian 2027-01-01: "shifting perfectly should ... benefit you in some way",
/// and early or late only shows. Never a penalty.
@Suite("Gear shifts") struct GearShiftTests {
    private func pad(_ gear: Int) -> PlayerInput { PlayerInput(tick: 0, torque: 0, thrust: true, gear: gear) }

    /// On the gas from a standstill in first, shifting up once at `revs`
    /// (or that long after the limit), then half a second more.
    private func climb(_ mode: GlideMode, from gear: Int = 1, shiftAt revs: Double, hold: Double = 0) -> (grade: ShiftGrade, after: CarState, config: TrackConfiguration) {
        let config = TrackTuningSnapshot(glideMode: mode).configuration
        let start = gear == 1 ? 0 : config.terminalSpeed * Gearbox.scales(for: gear - 1).cruise * 0.95
        var car = CarState(position: .zero, heading: 0, velocity: SIMD2(start, 0), sampleIndex: 0)
        func reading() -> Double { Gearbox.rpm(speed: car.speed, terminalSpeed: config.terminalSpeed, gear: gear, thrusting: false) }
        var ticks = 0
        while ticks < 1200, reading() < revs { car = TrackEngine.fly(car, control: pad(gear), configuration: config); ticks += 1 }
        for _ in 0 ..< Int(hold / config.stepDuration) { car = TrackEngine.fly(car, control: pad(gear), configuration: config) }
        let grade = Gearbox.grade(car, to: gear + 1, terminalSpeed: config.terminalSpeed)
        for _ in 0 ..< 60 { car = TrackEngine.fly(car, control: pad(gear + 1), configuration: config) }
        return (grade, car, config)
    }

    @Test(arguments: GlideMode.allCases, [1, 2, 3]) func theRevsGradeTheShift(_ mode: GlideMode, _ gear: Int) {
        #expect(climb(mode, from: gear, shiftAt: 0.74).grade == .early)
        #expect(climb(mode, from: gear, shiftAt: 0.88).grade == .perfect)
        #expect(climb(mode, from: gear, shiftAt: Gearbox.redline, hold: 0.2).grade == .perfect)
        #expect(climb(mode, from: gear, shiftAt: Gearbox.redline, hold: 0.6).grade == .late)
    }

    /// From one speed, a graded perfect shift outruns an ungraded one, and
    /// neither passes the new gear's top.
    @Test(arguments: GlideMode.allCases) func aPerfectShiftPulls(_ mode: GlideMode) {
        let config = TrackTuningSnapshot(glideMode: mode).configuration
        func run(armed: Bool) -> CarState {
            var car = CarState(position: .zero, heading: 0, velocity: SIMD2(config.terminalSpeed * 0.64, 0), sampleIndex: 0)
            car.gear = 2
            car.shift.armed = armed
            for _ in 0 ..< 60 { car = TrackEngine.fly(car, control: pad(3), configuration: config) }
            return car
        }
        let perfect = run(armed: true), plain = run(armed: false)
        #expect(perfect.speed > plain.speed * 1.02, "\(perfect.speed) against \(plain.speed)")
        #expect(perfect.speed <= config.terminalSpeed * Gearbox.scales(for: 3).cruise * 1.001)
    }

    /// Rocking between two gears earns nothing after the first.
    @Test func rockingTheLeverEarnsNothing() {
        let config = TrackTuningSnapshot(glideMode: .surge).configuration
        var car = CarState(position: .zero, heading: 0, velocity: SIMD2(config.terminalSpeed * 0.45, 0), sampleIndex: 0)
        car.gear = 1
        car.shift.armed = true
        var paid = 0
        for tick in 0 ..< 600 {
            let was = car.shift.boostSeconds
            car = TrackEngine.fly(car, control: pad(tick / 20 % 2 == 0 ? 2 : 1), configuration: config)
            if car.shift.boostSeconds > was { paid += 1 }
        }
        #expect(paid == 1)
    }

    /// Direct drive, which bots and pilots without the gearbox fly, never
    /// grades or pays.
    @Test func directDriveIsUntouched() {
        let config = TrackTuningSnapshot(glideMode: .surge).configuration
        var car = CarState(position: .zero, heading: 0, velocity: .zero, sampleIndex: 0)
        for _ in 0 ..< 600 { car = TrackEngine.fly(car, control: pad(0), configuration: config) }
        #expect(car.shift == ShiftState())
    }
}
