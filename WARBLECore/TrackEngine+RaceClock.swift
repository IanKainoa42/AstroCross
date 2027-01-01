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

    /// The whole race runs a quarter slower since b198 (Ian 2026-12-26: "the
    /// overall speed needs to go down like 25% globally"): the clock on an
    /// open straight, and on this track's sharpest bend (half of that).
    public static let fullClock = 0.75
    public static let cornerClock = 0.375

    /// Full speed: the clock for the whole countdown (staging, the three
    /// reds and the random hold). Ian 2026-12-06: the lights felt like slow
    /// motion because the grid sat at `baseSpeed` (0.7) -- a 5.75-7.25 game
    /// second start took 8.2-10.4 real seconds. The slow clock now starts
    /// at the green and eases in over `clockEaseSeconds`.
    public static let countdownClock = 1.0

    /// One tick of the clock's ease: a plain exponential follow with a
    /// `clockEaseSeconds` time constant, so the clock never starts or stops
    /// changing with a jolt -- not at a bend, and not online when another
    /// pilot's road takes over the clock or a pilot drops out.
    static func eased(_ scale: Double, toward target: Double, configuration: TrackConfiguration) -> Double {
        let follow = 1 - exp(-configuration.stepDuration / max(configuration.stepDuration, configuration.clockEaseSeconds))
        return scale + (target - scale) * follow
    }

    /// The clock this tick eases toward: the road under the live humans, and
    /// nothing else (Ian 2026-12-06: "the track is the ground truth for the
    /// clock"). Straightness of the road under each pilot still racing
    /// (bots never count): 1 is full speed, 0 is half speed. The clock is
    /// the AVERAGE of those pilots' roads, so one rival in a hairpin takes
    /// the field only part of the way down, where the tightest bend alone
    /// used to set it for everybody. Each pilot's own slow motion is felt on
    /// their own board (`LocalClock`).
    public var timeScaleTarget: Double {
        Self.timeScaleTarget(state: state, track: track, configuration: configuration, pilots: humanSeats, leads: pilotLeads)
    }

    /// Longest a pilot's position is carried forward for lag, real seconds.
    public static let maximumPilotLead = 0.25

    /// Straightness (0...1) under a pilot, `lead` real seconds ahead of the
    /// host's copy of the ship: a guest's ship is that far further along on
    /// their own screen, so a bend the guest is already in is counted, not
    /// one they left a ping ago. Zero lead is the sample under the ship.
    static func roadStrength(car: CarState, track: TrackGeometry, state: TrackState, lead: Double) -> Double {
        var sample = car.sampleIndex
        let ahead = min(max(0, lead.isFinite ? lead : 0), maximumPilotLead) * max(0.05, state.timeScale)
        if ahead > 0, car.velocity.x.isFinite, car.velocity.y.isFinite, simd_length_squared(car.velocity) > 1e-12 {
            let moved = car.position + car.velocity * ahead
            sample = track.placement(of: moved, near: car.sampleIndex, forkBranch: car.forkBranch).sampleIndex
        }
        if car.forkBranch > 0, let fork = track.forks.first, let road = fork.road, fork.roadIndex.indices.contains(sample) { return road.sprintZone[fork.roadIndex[sample]] }
        return track.sprintZone.indices.contains(sample) ? track.sprintZone[sample] : 0
    }

    /// - leads: real seconds of network lag per human seat (nil or short is
    ///   zero), host-side only; the clock rides the snapshot, so a guest
    ///   never needs them.
    public static func timeScaleTarget(
        state: TrackState, track: TrackGeometry, configuration: TrackConfiguration, pilots: Int, leads: [Double] = []
    ) -> Double {
        if state.phase == .countdown { return Self.countdownClock }
        guard configuration.sprintStraights, state.phase == .racing else { return configuration.baseSpeed }
        var total = 0.0
        var racing = 0
        for index in 0 ..< min(pilots, state.cars.count) {
            let car = state.cars[index]
            guard !car.wrecked, car.finishSeconds == nil else { continue }
            racing += 1
            total += roadStrength(car: car, track: track, state: state, lead: leads.indices.contains(index) ? leads[index] : 0)
        }
        guard racing > 0 else { return configuration.baseSpeed }
        let span = configuration.sprintSpeed - Self.cornerClock
        return Self.cornerClock + span * (total / Double(racing))
    }
}

/// How slow a pilot's own screen feels: the same road-to-clock map as the
/// shared clock, read off the pilot's OWN ship alone and eased on the same
/// `clockEaseSeconds`, so it never pops. Purely client-side -- it drives the
/// ghosts, vignette, pitch, filter and lean-in and never touches the sim, so a
/// rival in a hairpin no longer pulls your cockpit into slow motion.
public struct LocalClock: Equatable, Sendable {
    public private(set) var scale = 1.0

    public init(scale: Double = 1) { self.scale = scale }

    /// Where the pilot's own road says the clock sits: full speed through
    /// the lights, `baseSpeed` once nothing of theirs is racing (wrecked,
    /// finished, spectating), otherwise the same line as the shared clock
    /// with only their ship in the mean.
    public static func target(
        car: CarState?, state: TrackState, track: TrackGeometry, configuration: TrackConfiguration
    ) -> Double {
        if state.phase == .countdown { return TrackEngine.countdownClock }
        guard configuration.sprintStraights, state.phase == .racing,
              let car, !car.wrecked, car.finishSeconds == nil
        else { return state.timeScale.isFinite && state.timeScale > 0 ? state.timeScale : 1 }
        let strength = TrackEngine.roadStrength(car: car, track: track, state: state, lead: 0)
        return TrackEngine.cornerClock + (configuration.sprintSpeed - TrackEngine.cornerClock) * strength
    }

    /// One frame of `dt` real seconds toward `target`, the shared clock's
    /// exponential follow (`clockEaseSeconds`) in frame time.
    public mutating func advance(toward target: Double, dt: Double, configuration: TrackConfiguration) {
        guard target.isFinite, dt.isFinite, dt > 0 else { return }
        let follow = 1 - exp(-dt / max(0.001, configuration.clockEaseSeconds))
        scale += (target - scale) * follow
    }

    public mutating func reset() { scale = 1 }
}
