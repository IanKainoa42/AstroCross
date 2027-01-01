import Foundation
import simd

extension TrackEngine {
    // MARK: Pace ships

    public static func pace(forCar index: Int, base: Double) -> Double {
        base
    }

    /// One lane per car, so a full grid does not stack into one line. The
    /// table has to cover the whole field -- it wraps, and two ships sharing
    /// a lane is two ships shouldering each other all race.
    public static func laneBias(forCar index: Int) -> Double {
        [0, 0, 0.5, -0.5, 0.25, -0.25, 0.7, -0.7][index % 8]
    }

    /// The line a pace ship flies, as a pure function of the track and the
    /// ship on it. Planned in acceleration space: ask for a velocity -- down
    /// the road, at whatever the corners ahead allow, toward its lane --
    /// subtract the velocity it has, and point the nose at the difference.
    public static func paceCommand(
        track: TrackGeometry,
        car: CarState,
        configuration: TrackConfiguration,
        pace: Double,
        laneBias: Double = 0,
        traffic: [CarState] = [],
        tick: UInt64,
        targetOffset: Double? = nil
    ) -> PlayerInput {
        if let aboard = aboard(car, track: track) {
            let others = traffic.map { other in
                var other = other
                other.sampleIndex = aboard.fork.roadIndex.indices.contains(other.sampleIndex) ? aboard.fork.roadIndex[other.sampleIndex] : 0
                return other
            }
            return paceCommand(track: aboard.road, car: aboard.car, configuration: configuration, pace: pace, laneBias: laneBias,
                               traffic: others, tick: tick, targetOffset: targetOffset)
        }
        let placement = track.placement(of: car.position, near: car.sampleIndex, forkBranch: car.forkBranch)
        let count = track.samples.count
        let power = configuration.power(of: car)
        // A damaged ship plans on the engine it has, or it takes corners it
        // can no longer hold and wrecks itself further.
        let glide = configuration.glideEnabled
        let thrust = configuration.availableThrust(at: car.speed) * power
        let terminal = configuration.glideEnabled ? configuration.terminalSpeed * power
            : configuration.cruiseSpeed * power + thrust / configuration.dragRate
        // Flat out from a pace a little over one: nothing but drag holds a
        // ship back on a straight, so a pace ship that lifts short of
        // terminal is just slow.
        let topSpeed = min(configuration.paceTopSpeed * pace, terminal)
        // Cornering is rate-limited, not force-limited: the path swings after
        // the nose at up to `driftGrip * driftRate`, plus what a sideways burn
        // adds, with no v-squared anywhere. The old square-root law braked
        // to 1.1 for bends the ship could hold at 1.9.
        // In glide the sideways burn grows with speed. Solve bend * v²
        // against start thrust plus the gain at v, up to terminal speed.
        let turnRate = glide
            ? (configuration.glideThrustGain ?? 0) * power / configuration.terminalSpeed
            : configuration.driftGrip * configuration.driftRate * configuration.grip(damage: car.damage)
        let startThrust = configuration.thrustAcceleration * power
        let margin = turnShare * pace
        let shedding = max(0.2, configuration.carveScrub * 0.7)

        // How fast it may go here: for every bend ahead, the speed it could
        // hold there plus what it could shed on the way.
        var wanted = topSpeed
        var index = placement.sampleIndex
        var ahead = 0.0
        while ahead < brakingHorizon {
            let bend = abs(track.curvature[index])
            if bend > 1e-6 {
                let corner = min(topSpeed, (margin * turnRate + ((margin * turnRate) * (margin * turnRate) + 4 * bend * margin * startThrust).squareRoot()) / (2 * bend))
                wanted = min(wanted, (corner * corner + 2 * shedding * ahead).squareRoot())
            }
            ahead += track.segmentLength[index]
            index = (index + 1) % count
        }
        wanted = max(wanted, topSpeed * 0.25)

        // Aim down the road, but not so far that the chord across the
        // sharpest bend ahead cuts more than a third of the narrowest lane.
        var lookahead = 0.10 + 0.28 * (wanted / max(topSpeed, 1e-6))
        // Without drift grip, aim further down the road. Chasing a point
        // just ahead makes a gliding ship burn across the track repeatedly.
        if glide { lookahead += 0.60 * min(car.speed, terminal) }
        var sharpest = 0.0
        var narrowest = track.minimumHalfWidth(at: placement.sampleIndex)
        index = placement.sampleIndex
        ahead = 0
        while ahead < lookahead {
            sharpest = max(sharpest, abs(track.curvature[index]))
            narrowest = min(narrowest, track.minimumHalfWidth(at: index))
            ahead += track.segmentLength[index]
            index = (index + 1) % count
        }
        if sharpest > 1e-6 {
            lookahead = max(0.08, min(lookahead, (8 * (narrowest / 3) / sharpest).squareRoot()))
        }
        let targetIndex = track.index(from: placement.sampleIndex, advancing: lookahead)
        let targetSample = track.routeSample(
            atArcLength: placement.progress * track.totalLength + lookahead,
            forkBranch: car.forkBranch
        )
        let room = max(0, track.minimumHalfWidth(at: targetIndex) - configuration.shipRadius - 0.02)

        // The line: cut to the inside of the bends ahead, the harder the
        // faster the pace. Hugging the inside is the shortest way round, and
        // it is what a pilot who beats the field does. Measured against the
        // narrowest road on the way to the aim point, not just at it -- on
        // omega's tight esses, cutting to the aim point's width put ships
        // into the inside rail. Clean to 0.8 across the catalogue; wrecking
        // on omega by 0.9.
        var turning = 0.0
        index = placement.sampleIndex
        ahead = 0
        while ahead < apexWindow {
            turning += track.curvature[index] * track.segmentLength[index]
            ahead += track.segmentLength[index]
            index = (index + 1) % count
        }
        let inside = max(-1, min(1, turning / apexFullTurn))
        let apex = min(glide ? 0.35 : apexMost, max(0, (pace - 0.85) * 1.2))
        let apexRoom = max(0, min(track.minimumHalfWidth(at: targetIndex), narrowest) - configuration.shipRadius - 0.02)
        var aim = targetOffset.map { max(-1, min(1, $0)) * room }
            ?? (laneBias * (1 - apex) * room + inside * apex * apexRoom)

        // Traffic: go round on the side with more road, or queue where there
        // is no road to go round on.
        let singleFile = track.minimumHalfWidth(at: targetIndex) < 0.105
        for other in traffic where track.sameLevel(car.sampleIndex, other.sampleIndex) {
            let gap = other.position - car.position
            let along = simd_dot(gap, placement.tangent)
            guard along > 0, along < 0.4 else { continue }
            let across = simd_dot(gap, placement.normal)
            guard abs(across) < configuration.shipRadius * 2.6 else { continue }
            if singleFile {
                if along < 0.22 {
                    wanted = min(wanted, simd_length(other.velocity) + 0.05)
                }
            } else {
                let otherOffset = placement.offset + across
                let dodge = configuration.shipRadius * 2.4
                aim = otherOffset < 0 ? max(aim, otherOffset + dodge) : min(aim, otherOffset - dodge)
            }
        }
        // Islands: steer round on the side with more road, from well
        // before one until its tail is past.
        let here = track.samples[placement.sampleIndex].arcLength
        // Stalled nose-on to one, the aim point down the road is behind it:
        // slide off it sideways first, or a ship pushes at it for good.
        var sidestep: Double?
        for block in track.blocks where track.sameLevel(car.sampleIndex, block.sampleIndex) {
            var gap = track.samples[block.sampleIndex].arcLength - here
            gap -= track.totalLength * (gap / track.totalLength).rounded(.down)
            if gap > track.totalLength / 2 { gap -= track.totalLength }
            guard gap < block.reach + islandLookahead, gap > -block.reach else { continue }
            let clear = block.radius + configuration.shipRadius + islandMargin
            let low = block.offset - clear
            let high = block.offset + clear
            if aim > low, aim < high { aim = room - high >= low + room ? high : low }
            if gap > 0, car.speed < terminal * 0.15, placement.offset > low, placement.offset < high,
               simd_distance(block.closest(to: car.position), car.position) < clear + configuration.shipRadius {
                sidestep = aim >= high ? 1 : -1
            }
        }
        aim = max(-room, min(room, aim))
        let target = targetSample.point + targetSample.normal * aim

        var toward = target - car.position
        let reach = simd_length(toward)
        toward = reach > 1e-9 ? toward / reach : placement.tangent
        if glide {
            // Carry momentum down the road through a jump. Chasing the
            // widening lane too far sideways leaves a gliding bot pointed
            // into the closing wall when the pocket narrows again.
            let jump = track.jumpZone(.left, at: targetIndex) != .clear || track.jumpZone(.right, at: targetIndex) != .clear
            let lead = jump ? 0.5 : 0.35
            toward = simd_normalize(toward * (1 - lead) + targetSample.tangent * lead)
        }
        if let sidestep { toward = placement.normal * sidestep }
        let nose = SIMD2(cos(car.heading), sin(car.heading))
        // Under the speed it wants, ask for more than that. Asking for
        // exactly `wanted` leaves only the sideways correction in the burn as
        // the ship gets there, so the nose swung across the road and the
        // thrust went into it.
        let flat = wanted >= terminal * 0.999
        let speed = simd_length(car.velocity)
        var burn = (toward * (flat || speed < wanted ? wanted * underAsk : wanted) - car.velocity) * velocityGain
        if simd_length(burn) < 1e-9 { burn = nose }

        let overspeed = !flat && speed > wanted * 1.08 && configuration.carveScrub > 0 && speed > 0.1
        var wantHeading = atan2(burn.y, burn.x)
        if overspeed {
            // Shed speed the same way a pilot does: turn the hull sideways
            // across travel (into the turn) to carve off excess speed.
            let travelDir = car.velocity / speed
            let perpLeft = SIMD2(-travelDir.y, travelDir.x)
            let carveSide: Double = simd_dot(toward, perpLeft) >= 0 ? 1 : -1
            let carveDir = perpLeft * carveSide
            // Carve at 60 degrees across travel rather than a full 90-degree
            // hockey stop, so a pace ship checks speed without stalling.
            let carveAngle = 60.0 * .pi / 180
            let dir = travelDir * cos(carveAngle) + carveDir * sin(carveAngle)
            wantHeading = atan2(dir.y, dir.x)
        }
        if car.jumpAir != nil {
            // A thrown ship is a projectile: no burn or carve moves it, so
            // the only use of the air is to point the nose where it will
            // want to go when it lands.
            wantHeading = atan2(toward.y, toward.x)
        }
        var headingError = wantHeading - car.heading
        headingError = atan2(sin(headingError), cos(headingError))
        let perTick = configuration.torqueRate * configuration.turnBoost
            * configuration.steering(damage: car.damage) * configuration.stepDuration
        let torque = max(-1, min(1, headingError / max(perTick, 1e-9)))

        // Burn whenever it is under the speed it wants. The deadband alone
        // cut the engine ~0.29 short of `wanted`, so a pace ship never
        // reached its own top speed.
        let push = simd_dot(nose, burn)
        let lit = !overspeed && abs(headingError) < 1.0 && (push > thrust * thrustDeadband || speed < wanted * 0.98 || flat)

        return PlayerInput(tick: tick, torque: torque, thrust: lit, fire: false, tractor: false)
    }

    /// How far ahead of an island a pace ship starts steering round it, and
    /// how much room it leaves it.
    static let islandLookahead = 1.2
    static let islandMargin = 0.03

    /// Share of the path's turn rate a pace-one ship plans a corner on.
    private static let turnShare = 0.67
    private static let underAsk = 1.5
    /// Road looked down for the bends to cut, and the turn over it that
    /// counts as a whole bend.
    private static let apexWindow = 0.6
    private static let apexFullTurn = 0.4
    private static let apexMost = 0.8
    private static let brakingHorizon = 0.9
    private static let velocityGain = 3.2
    private static let thrustDeadband = 0.34
}
