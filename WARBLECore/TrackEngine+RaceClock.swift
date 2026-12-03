import Foundation
import simd

extension TrackEngine {
    /// Books this tick's real seconds at the clock it flew at, then eases the
    /// clock toward `timeScaleTarget`. Deterministic from the state, so a
    /// guest reads the same clock off the snapshot.
    mutating func advanceClock() {
        let dt = configuration.stepDuration
        let scale = max(0.05, state.timeScale)
        state.slowSeconds += dt * (1 / scale - 1)
        state.timeScale = Self.eased(state.timeScale, toward: timeScaleTarget, configuration: configuration)
    }

    /// Half speed: the clock on this track's sharpest bend.
    public static let cornerClock = 0.5

    /// One tick of the clock's ease: a plain exponential follow with a
    /// `clockEaseSeconds` time constant, so the clock never starts or stops
    /// changing with a jolt -- not at a bend, and not online when another
    /// pilot's road takes over the clock or a pilot drops out.
    static func eased(_ scale: Double, toward target: Double, configuration: TrackConfiguration) -> Double {
        let follow = 1 - exp(-configuration.stepDuration / max(configuration.stepDuration, configuration.clockEaseSeconds))
        return scale + (target - scale) * follow
    }

    /// The clock this tick eases toward. Straightness of the road under every
    /// pilot still racing (bots never count): 1 is full speed, 0 is half
    /// speed. The pilot in the tighter bend sets the pace, so nobody's
    /// corner is sped up alone.
    public var timeScaleTarget: Double {
        Self.timeScaleTarget(state: state, track: track, configuration: configuration, pilots: humanSeats)
    }

    public static func timeScaleTarget(state: TrackState, track: TrackGeometry, configuration: TrackConfiguration, pilots: Int) -> Double {
        guard configuration.sprintStraights, state.phase == .racing else { return configuration.baseSpeed }
        var share = 1.0
        var racing = false
        for index in 0 ..< min(pilots, state.cars.count) {
            let car = state.cars[index]
            guard !car.wrecked, car.finishSeconds == nil else { continue }
            racing = true
            let strength: Double
            if track.sprintZone.indices.contains(car.sampleIndex) {
                strength = track.sprintZone[car.sampleIndex]
            } else {
                strength = 0
            }
            share = min(share, strength)
        }
        guard racing else { return configuration.baseSpeed }
        let span = configuration.sprintSpeed - Self.cornerClock
        return Self.cornerClock + span * share
    }
}
