import Foundation
import simd

public enum RacePhase: String, Codable, Equatable, Sendable {
    case countdown
    case racing
    /// The pilot has taken the flag. The field keeps flying -- the pilot's
    /// ship on autopilot -- so the results sit over a live track.
    case finished
}

/// One ship. No gravity and no grip: a velocity vector turned by torque and
/// pushed along the nose, with a soft ceiling on speed and nothing else
/// slowing it down.
public struct CarState: Equatable, Sendable {
    public var position: SIMD2<Double>
    public var heading: Double
    public var velocity: SIMD2<Double>
    public var thrusting = false
    public var retroing = false
    /// Radians per second a bump bolt left the hull turning at. Bleeds off
    /// on its own; the pilot's torque flies on top of it.
    public var spin = 0.0
    /// Zero for a fresh hull, one for a wreck. Only ever goes up: a derby
    /// hit stays with the ship until the flag.
    public var damage = 0.0
    /// The segment of centreline the ship was last over.
    public var sampleIndex: Int
    /// Signed distance off the centreline, positive left.
    public var railOffset = 0.0
    /// Laps flown as a real number, negative on the grid.
    public var lapProgress: Double
    public var lastProgress: Double
    public var lapsCompleted = 0
    public var lapClock = 0.0
    public var bestLapSeconds: Double?
    public var finishSeconds: Double?
    /// Pressed against a rail this tick.
    public var railContact = false
    /// Ticks before a grind along the same rail can report another strike.
    public var strikeCooldown = 0
    /// In a gravity rut groove.
    public var inRut = false
    /// High-speed rut entry/exit instability: wobble, loss of grip, and snap.
    public var rutWobbleTicks = 0
    public var rutWobbleIntensity = 0.0
    public var rutWobbleSign = 1.0
    public var ropeCharge = 0.0
    /// Blown up in a head-on crash (Crash Out). A wreck never moves, steers
    /// or fires again; it is ranked by how far it got.
    public var wrecked = false

    public init(
        position: SIMD2<Double>,
        heading: Double,
        velocity: SIMD2<Double> = .zero,
        sampleIndex: Int,
        lapProgress: Double = 0,
        lastProgress: Double = 0
    ) {
        self.position = position
        self.heading = heading
        self.velocity = velocity
        self.sampleIndex = sampleIndex
        self.lapProgress = lapProgress
        self.lastProgress = lastProgress
    }

    public var speed: Double { simd_length(velocity) }
}

public struct TrackState: Equatable, Sendable {
    public var tick: UInt64 = 0
    /// Index zero is the pilot.
    public var cars: [CarState]
    public var phase: RacePhase = .countdown
    public var elapsed = 0.0
    public var lapsToWin: Int
    /// Every dent in every rail, kept for the whole race.
    public var deformation: RailDeformation
    /// Dynamic gravity ruts cut into the tarmac by ships across laps.
    public var rutMap: TrackRutMap
    /// Car indices in the order they took the flag.
    public var finishOrder: [Int] = []
    /// Bit per pair of ships, set while that pair is touching.
    public var touchingPairs: UInt64 = 0
    /// Bump bolts in flight.
    public var bolts: [Bolt] = []
    /// Gravity ropes holding.
    public var ropes: [Rope] = []

    public init(cars: [CarState], lapsToWin: Int, deformation: RailDeformation, rutMap: TrackRutMap? = nil) {
        self.cars = cars
        self.lapsToWin = lapsToWin
        self.deformation = deformation
        self.rutMap = rutMap ?? TrackRutMap(sampleCount: deformation.left.count)
    }

    public var player: CarState { cars[0] }

    /// Car indices in race order: finishers first, then by distance flown.
    public var standings: [Int] {
        let running = cars.indices
            .filter { !finishOrder.contains($0) }
            .sorted { a, b in
                cars[a].lapProgress != cars[b].lapProgress
                    ? cars[a].lapProgress > cars[b].lapProgress
                    : a < b
            }
        return finishOrder + running
    }

    /// One-based position.
    public func place(of car: Int) -> Int {
        (standings.firstIndex(of: car) ?? 0) + 1
    }
}

/// A bump bolt in flight: a slug with mass, thrown off a ship's nose.
public struct Bolt: Codable, Equatable, Sendable {
    public var owner: Int
    public var position: SIMD2<Double>
    public var velocity: SIMD2<Double>
    public var sampleIndex: Int
    public var ticksLeft: Int

    public init(owner: Int, position: SIMD2<Double>, velocity: SIMD2<Double>, sampleIndex: Int, ticksLeft: Int) {
        self.owner = owner
        self.position = position
        self.velocity = velocity
        self.sampleIndex = sampleIndex
        self.ticksLeft = ticksLeft
    }
}

/// The target of a gravity rope, either another ship or a fixed point on the track wall.
public enum RopeTarget: Codable, Equatable, Sendable {
    case car(Int)
    case wall(SIMD2<Double>)

    var isCar: Bool {
        if case .car = self { return true }
        return false
    }

    func mapped(_ f: (Int) -> Int) -> RopeTarget {
        switch self {
        case .car(let c): return .car(f(c))
        case .wall(let p): return .wall(p)
        }
    }
}

/// A gravity rope that caught: `owner` is hauling on `target`.
public struct Rope: Codable, Equatable, Sendable {
    public var owner: Int
    public var target: RopeTarget
    public var ticksLeft: Int

    public init(owner: Int, target: RopeTarget, ticksLeft: Int) {
        self.owner = owner
        self.target = target
        self.ticksLeft = ticksLeft
    }
}

public enum TrackEvent: Codable, Equatable, Sendable {
    /// `severity` is 0 for a kiss off a kicker and 1 for nose-first at speed.
    /// `angle` is the sine of the incidence off the rail's tangent: 0 is a
    /// ship running parallel, 1 is one driving square into it. It cannot be
    /// recovered from `severity` -- the head-on term inside it saturates
    /// around 58 degrees -- so it rides along.
    case railStrike(car: Int, position: SIMD2<Double>, severity: Double, angle: Double, impactSpeed: Double)
    case shipContact(first: Int, second: Int, position: SIMD2<Double>, severity: Double)
    case lapCompleted(car: Int, lap: Int, seconds: Double)
    case carFinished(car: Int, place: Int)
    case boltFired(car: Int, position: SIMD2<Double>)
    case boltHit(car: Int, target: Int, position: SIMD2<Double>)
    /// A rope cast from `from` to `to`; `target` is nil for a miss.
    case ropeCast(car: Int, target: RopeTarget?, from: SIMD2<Double>, to: SIMD2<Double>)
    case ropeSnapped(car: Int, target: RopeTarget)
    /// Crash Out: a hit too hard -- a rail or another ship -- blew this ship up.
    case carWrecked(car: Int, position: SIMD2<Double>, velocity: SIMD2<Double>, place: Int)
    /// Crash Out: how close one hit came to blowing the ship up, as a share
    /// of the limit. One and over is a wreck.
    case impact(car: Int, share: Double)
    /// The pilot took the flag.
    case raceFinished(place: Int)
    /// How a ship left the line when the lights went green, and its
    /// reaction in seconds (0 for a jump start).
    case launch(car: Int, grade: LaunchGrade, reaction: Double)
    /// A jump-started engine caught again.
    case relit(car: Int)
}

/// A ship's start. The lights hold on red for a random beat, so a launch
/// is a reaction, never a count. The boost is paid by the millisecond
/// (`TrackConfiguration.launchBoost(reaction:)`); the grade is only its
/// name: inside `launchPerfectSeconds` perfect, inside `launchGoodSeconds`
/// good, later than that late, and on the gas before the green a jump
/// start that floods the engine.
public enum LaunchGrade: String, Codable, Equatable, Sendable {
    case perfect
    case good
    case late
    case jumped
}

public struct TrackConfiguration: Equatable, Sendable {
    public var stepDuration = 1.0 / 120.0
    public var thrustAcceleration = 2.75
    /// Radians per second at full lock.
    public var torqueRate = 5.5
    public var retroAcceleration = 1.8
    /// A laser bolt's impact transfer as a share of a ship's velocity.
    /// Its effect is deliberately stronger than the firing recoil: a bolt
    /// should create a passing/elimination opportunity, not stop its owner.
    /// 0.44, not 0.55: a bolt in the tail used to fling its target into
    /// the lead (Ian, 2026-10-07, "about 20% too strong").
    public var boltMass = 0.44
    /// How fast a laser bolt leaves the nose, over the shooter's own speed.
    public var boltSpeed = 7.5
    /// A laser has no kick: firing must not cost the attacker their line.
    public var boltRecoil = 0.0
    public var boltRadius = 0.025
    public var boltSeconds = 0.45
    /// Radians per second a square-on bolt leaves its target spinning at.
    /// It bleeds off at `spinDecay`, so the nose ends about
    /// `boltSpin / spinDecay` radians off line.
    public var boltSpin = 14.0
    public var spinDecay = 6.0
    /// Speed a ship gives up to switch the tractor beam on, catch or not.
    public var ropeRecoil = 0.15
    public var ropeRange = 2.2
    /// How far off the nose line a hull's middle may be and still be
    /// caught close in, as a share of its radius. Further out the beam's
    /// cone (`beamHalfAngle`) takes over.
    /// 1.2, down from the lasso's 2.4 (2026-10-17): the beam sweeps while
    /// held, so it no longer has to be forgiving on a single tap.
    public var ropeCatch = 1.2
    /// Half-angle of the tractor beam's cone, in radians: 6 degrees,
    /// narrower than AstroSpike's 23 (Ian, 2026-10-17: "super narrow").
    public var beamHalfAngle = 6.0 * Double.pi / 180
    /// Kept for existing tuning snapshots; tap casts now use full reach.
    public var ropeChargeSeconds = 0.35
    /// How long a bot holds its beam on. A pilot's holds as long as the pad.
    public var ropeSeconds = 1.25
    /// Acceleration along a holding rope: the target's loss is the owner's
    /// gain, tick for tick.
    public var ropePull = 1.6
    /// A wall anchor gives the owner this many times `ropePull`: nothing on
    /// the other end gives, so it whips a ship round a corner.
    public var ropeWallPull = 2.0
    /// Acceleration on a gravity slope painted at 100%, the way it tips.
    /// About half a full burn: a pilot can fight it, but not for free.
    /// Painted up to `slopeMaxDepth` (300%) it outpulls the gas, and pins
    /// ships to a rail.
    public var slopePull = 1.4
    /// Seconds both weapon pads stay dead after a bolt or a cast. 0.65,
    /// not 0.5 (Ian, 2026-10-07: "a little longer"); a solo slider.
    public var refireSeconds = 0.65
    /// Where an undamaged ship at full burn settles. Below `cruiseSpeed`
    /// nothing slows a ship at all; above it drag grows with the excess.
    public var terminalSpeed = 1.75
    public var dragRate = 5.0
    public var shipRadius = 0.048
    /// The three red lights come on across this many seconds, one a
    /// second; then they hold for the engine's random `startHold` and go
    /// green.
    public var countdownSeconds = 3.0
    /// Dark lights on the grid before the first red: the track finishes
    /// painting in and the field sits waiting (Ian, 2026-10-10: the race
    /// went before the whole track had loaded).
    public var stagingSeconds = 2.5
    /// Seconds after the green before a bolt or rope can be thrown. The
    /// back of the grid used to empty its bolts into the tails in front
    /// of it before anyone had moved; this lets the field string out first.
    public var weaponsColdSeconds = 3.0
    /// On the gas this soon after the green: called a perfect launch.
    public var launchPerfectSeconds = 0.15
    /// On the gas this soon after the green: called a good launch.
    public var launchGoodSeconds = 0.3
    /// Speed handed along the nose to a reaction of zero. It falls away on
    /// the square of the reaction and is gone at `launchWindowSeconds`, so
    /// every millisecond off the green costs more than the one after it:
    /// 0.1 s against 0.3 s comes out about 0.47 s apart a second and a half
    /// in -- the 0.2 s reaction gap, amplified 2.3x.
    public var launchBoostMax = 2.0
    public var launchWindowSeconds = 0.6
    /// A jump start floods the engine: no burn for at least this long...
    public var jumpStartStallSeconds = 1.0
    /// ...and then only once the pilot has pumped the gas this many times
    /// (presses, not a hold), the pod-racer restart.
    public var relightPumps = 3
    /// A flooded engine catches on its own after this long regardless, so
    /// a pilot who never pumps (or an auto-thrust pad) is never left dead.
    public var relightAutoSeconds = 2.5
    /// Bounce off a rail taken at a shallow angle. Low, so a glance settles
    /// the ship onto the rail to ride it; a kicker's ramp throws it back off
    /// on its own (`kickerBounce`).
    public var glanceRestitution = 0.03
    /// Bounce off a rail taken nose first. Lively: a square hit is thrown
    public var headOnRestitution = 0.3
    public var kickerBounce = 0.9
    public var kickerLaunch = 0.25
    public var kickerDrive = 0.08
    public var bermGrab = 1.0
    public var bermDrive = 0.12
    public var bermHold = 1.5
    public var railHold = 1.9
    public var railScrape = 0.2
    public var bermSpeedCap = 0.2
    public var rutWearRate = 0.006
    public var rutGrip = 0.45
    public var rutDrive = 0.12
    public var rutHalfWidth = 0.09
    public var railAlignRate = 5.0
    public var headOnSpeedKept = 0.7
    /// Degrees off the rail that still count as a pure glance: the ship
    /// settles on and keeps its speed. Head-on builds over the next 35
    /// degrees. Was about 20 (sine 0.35) until build 45.
    public var glanceAngle = 35.0

    /// How head-on a hit is, 0 to 1, from the sine of its incidence.
    func headOn(_ sine: Double) -> Double {
        let start = sin(max(0, min(85, glanceAngle)) * .pi / 180)
        let end = sin(min(89, max(0, glanceAngle) + 35) * .pi / 180)
        return TrackGeometry.smoothstep(start, max(end, start + 0.01), sine)
    }
    public var toothShove = 0.9
    public var bendPerHit = 0.03
    /// Arc length a dent spreads over either side of the strike. 0.12 (two
    /// and a half hulls) read as sharp little nicks; a dent is now a wider,
    /// rounder bowl (Ian, 2026-10-17). Not wider still: a guest riding a
    /// rail a bot dented a round trip ago corrects by the dent's width
    /// (0.28 fails `thePredictedShipIsWhereTheHostPutsIt` at a 20-tick lag).
    public var bendRadius = 0.24
    public var bendCap = TrackGeometry.bendCap
    public var damagePerHit = 0.25
    public var powerAtWreck = 0.6
    public var driftGrip = 0.40
    public var driftRate = 10.0
    public var tailSlip = 0.40
    public var noseSlip = 0.05
    public var shipRestitution = 0.6
    public var paceTopSpeed = 1.6
    // Past about 1.1 a pace ship is flat out everywhere on the catalogue;
    // more pace cuts harder to the inside of the bends (`paceCommand`). At
    // 1.35 a lone pace ship beats an always-gas ship steering down the middle
    // by 10-17% on every track; in build 32 it lost to one by 17-27%,
    // and it was a pilot holding the gas who never lost. A four-ship field
    // at 1.35 takes omega's two laps in about 62s, not 94s, with no strikes.
    var botCatchUpEnabled = true
    public var rivalPace = 1.35
    public var rivalCount = 3
    /// Crash Out: any hit too hard blows the ship up.
    public var crashOutEnabled = false
    /// Closing speed along the line between two hulls that wrecks both,
    /// whichever way they were going.
    public var crashOutClosingSpeed = 1.5
    /// Speed straight into a rail that wrecks a ship. Measured over a full
    /// bot field, rail hits run about 0.7 typical, 1.3 at the 90th
    /// percentile, 2.1 at worst: 1.5 is a real slam, not a corner clipped.
    public var crashOutWallSpeed = 1.5
    /// A hull worn to 100% blows up, Crash Out or not.
    public var wreckAtFullDamage = false

    public init() {}

    /// Speed a launch this many seconds after the green is paid.
    public func launchBoost(reaction: Double) -> Double {
        let left = max(0, 1 - reaction / launchWindowSeconds)
        return launchBoostMax * left * left
    }

    public var cruiseSpeed: Double {
        if dragRate < 2.0 {
            return max(0.2, terminalSpeed - 0.02 * dragRate)
        } else {
            return max(0.2, terminalSpeed - thrustAcceleration / dragRate)
        }
    }

    public func power(damage: Double) -> Double {
        1 - min(1, max(0, damage)) * (1 - powerAtWreck)
    }
}

public struct TrackEngine: Sendable {
    public let track: TrackGeometry
    public internal(set) var configuration: TrackConfiguration
    public internal(set) var state: TrackState
    public private(set) var lastEvents: [TrackEvent] = []
    private var countdownRemaining: Double
    struct Trigger: Equatable, Sendable {
        var fireHeld = false
        var ropeHeld = false
        /// The beam is on: switched on by a hold while live, off with the pad.
        var beaming = false
        /// This hold has had its wall whip: the rail is not grabbed again
        /// until the pad comes up.
        var wallSpent = false
        var cooldown = 0
    }
    private var triggers: [Trigger] = []
    private var botDrivers: [BotDriver] = []
    private var humanSeats = 1
    /// Seconds the lights stay on red after the third one, rolled by whoever
    /// builds the host's engine. A guest never steps an engine, so it only
    /// ever sees the green arrive in a snapshot.
    public let startHold: Double
    /// Racing ticks left before weapons are live; set at the green.
    private var weaponsColdTicks = 0
    private struct Launch: Sendable {
        /// A jump start: the engine is flooded until it relights.
        var flooded = false
        /// Pumps of the gas since the jump; the gas as it stood last tick.
        var pumps = 0
        var gasWasOn = true
        /// A pilot who was off the gas at the green and has not pressed yet.
        var watching = false
        /// A rival's reaction: no burn before this many seconds of racing.
        var holdUntil = 0.0
    }
    /// One per car from the green on; empty on the grid, and in a race a
    /// test dropped straight into `.racing`.
    private var launches: [Launch] = []

    public static let maximumRivals = 10
    static let damageThreshold = 0.35
    /// Harder hits cost more than their speed alone: 1 at a unit closing
    /// speed, three quarters at half of it, capped at double.
    static func impactWeight(_ closing: Double) -> Double { min(2, 0.5 + 0.5 * closing) }
    /// Smallest dent worth pressing into a rail. A shallow berm ride must
    /// still leave a mark (`BermTests`), so this stays low; `bendRadius`
    /// is what keeps a light touch from reading as a nick.
    static let dentFloor = 0.0002
    static let bendThreshold = 0.1
    static let headOnDamageLow = 0.75
    static let headOnDamageHigh = 0.95
    static let strikeThreshold = 0.12
    static let contactDamageThreshold = 0.45

    /// - grid: car indices pole first (`StartingGrid.order`). Nil, or one
    ///   that does not seat this field, is the default grid.
    /// - startHold: seconds the red lights hold before the green.
    public init(
        track: TrackGeometry,
        configuration: TrackConfiguration = TrackConfiguration(),
        laps: Int = 3,
        pilots: Int = 1,
        grid: [Int]? = nil,
        startHold: Double = 0
    ) {
        self.track = track
        self.configuration = configuration
        self.startHold = max(0, startHold)
        countdownRemaining = configuration.stagingSeconds + configuration.countdownSeconds + max(0, startHold)
        let field = Self.field(for: configuration)
        let people = max(1, min(field, pilots))
        // `pilots: 0` is a field of bots alone (the Style Sampler's loop).
        humanSeats = max(0, min(field, pilots))
        botDrivers = (0..<field).map { BotDriver(seed: $0) }
        let order = grid.flatMap { StartingGrid.seats($0, field: field) ? $0 : nil }
            ?? StartingGrid.order(field: field, pilots: people)
        var cars: [CarState] = []
        for index in 0 ..< field {
            let slot = order.firstIndex(of: index) ?? index
            let grid = track.gridSlot(slot, shipRadius: configuration.shipRadius)
            let placement = track.placement(of: grid.position, near: grid.sampleIndex)
            let progress = placement.progress
            cars.append(CarState(
                position: grid.position,
                heading: grid.heading,
                sampleIndex: placement.sampleIndex,
                lapProgress: progress > 0.5 ? progress - 1 : progress,
                lastProgress: progress
            ))
        }
        state = TrackState(
            cars: cars,
            lapsToWin: max(1, laps),
            deformation: RailDeformation(sampleCount: track.samples.count),
            rutMap: TrackRutMap(sampleCount: track.samples.count)
        )
    }

    /// Speed a full toss adds as it throws a ship off the lip (10%),
    /// scaled by the toss's strength.
    public static let tossBoost = 0.1

    /// The unit heading a toss throws a ship travelling `travel` off its
    /// lip: turned `strength` of the way to the lip's pitch off the road
    /// (`tangent`, `normal` there). Nil for a ship going backwards. Shared
    /// with the track builder's toss guideline, so the map shows the throw
    /// the race makes.
    public static func tossHeading(_ toss: TrackGeometry.Toss, travel velocity: SIMD2<Double>, tangent: SIMD2<Double>, normal: SIMD2<Double>) -> SIMD2<Double>? {
        guard simd_dot(velocity, tangent) > 0 else { return nil }
        let desired = tangent * cos(toss.pitch) - normal * (toss.side.sign * sin(toss.pitch))
        let travel = atan2(velocity.y, velocity.x)
        var turn = atan2(desired.y, desired.x) - travel
        turn = atan2(sin(turn), cos(turn))
        let thrown = travel + turn * toss.strength
        return SIMD2(cos(thrown), sin(thrown))
    }

    /// One toss as the engine flies it: where the ship is thrown, the unit
    /// heading it leaves on, and the coasting path from there to the far rail.
    public struct TossFlight: Sendable {
        public var toss: TrackGeometry.Toss
        public var launch: SIMD2<Double>
        public var heading: SIMD2<Double>
        public var path: [SIMD2<Double>]
        /// Where the path meets the far rail; nil if it never did.
        public var landing: SIMD2<Double>?
    }

    /// Flies the throw off `pin`'s lip toward `next` through a real
    /// `TrackEngine`, so the track builder's guideline can only show what
    /// the race does: a ship rides `pin.side`'s rail into the pocket
    /// at cruise speed with its nose on the road, hits the exit ramp, is
    /// thrown by `settle` itself, then coasts (zero drag off the gas) until
    /// it meets the far rail. Nil if the ramp never throws it.
    public static func tossFlight(
        on track: TrackGeometry,
        from pin: TrackGeometry.RhythmPocket,
        to next: TrackGeometry.RhythmPocket,
        configuration base: TrackConfiguration = TrackConfiguration()
    ) -> TossFlight? {
        let count = track.samples.count
        guard count > 0, track.toss.count == count, track.totalLength > 0 else { return nil }
        func inRun(_ index: Int) -> Bool {
            guard let toss = track.toss[index] else { return false }
            return toss.landing == next.sampleIndex && toss.side == pin.side
        }
        var entry = pin.sampleIndex
        var walked = 0
        while !inRun(entry), walked < count { entry = (entry + 1) % count; walked += 1 }
        guard inRun(entry) else { return nil }
        var exit = entry
        for _ in 0 ..< count {
            let before = (entry + count - 1) % count
            guard inRun(before) else { break }
            entry = before
        }
        for _ in 0 ..< count {
            let after = (exit + 1) % count
            guard inRun(after) else { break }
            exit = after
        }
        guard let toss = track.toss[exit] else { return nil }

        var configuration = base
        configuration.rivalCount = 0
        let radius = configuration.shipRadius
        let start = track.sampleIndex(atArcLength: track.samples[entry].arcLength - 0.3)
        let sample = track.samples[start]
        let position = sample.point + sample.normal * (pin.side.sign * (track.halfWidth(pin.side, index: start) - radius))
        let placement = track.placement(of: position, near: start)
        var race = TrackEngine(track: track, configuration: configuration, laps: 3)
        race.state.cars[0].position = position
        race.state.cars[0].velocity = sample.tangent * configuration.cruiseSpeed
        race.state.cars[0].heading = atan2(sample.tangent.y, sample.tangent.x)
        race.state.cars[0].sampleIndex = placement.sampleIndex
        race.state.cars[0].lastProgress = placement.progress
        race.state.cars[0].lapProgress = placement.progress
        race.state.cars[0].railOffset = placement.offset
        race.state.phase = .racing

        func gap(_ car: CarState) -> (gap: Double, placement: TrackGeometry.Placement) {
            let at = track.placement(of: car.position, near: car.sampleIndex)
            return (track.halfWidth(pin.side, at: at, deformation: race.state.deformation) - pin.side.sign * at.offset, at)
        }

        var launch: SIMD2<Double>?
        var heading = SIMD2<Double>.zero
        var path: [SIMD2<Double>] = []
        var landing: SIMD2<Double>?
        for tick in 0 ..< 1800 {
            let car = race.state.cars[0]
            var torque = 0.0
            if launch == nil {
                // Nose on the road, as a pilot riding the pocket holds it.
                let at = track.placement(of: car.position, near: car.sampleIndex)
                var off = car.heading - atan2(at.tangent.y, at.tangent.x)
                off = atan2(sin(off), cos(off))
                torque = off < -0.02 ? 1 : off > 0.02 ? -1 : 0
            }
            let before = gap(car).gap
            race.step(input: PlayerInput(tick: 0, torque: torque, thrust: false))
            let thrown = race.state.cars[0]
            let now = gap(thrown)
            if launch == nil {
                // The engine's own leaving test (`settle`).
                if before < radius * 1.5, now.gap >= radius * 1.5, track.toss(at: now.placement.sampleIndex) != nil,
                   pin.side.sign * now.placement.offset > 0,
                   -pin.side.sign * simd_dot(thrown.velocity, now.placement.normal) > 0.05 * thrown.speed,
                   thrown.speed > 1e-6 {
                    launch = thrown.position
                    heading = thrown.velocity / thrown.speed
                    path.append(thrown.position)
                }
                if tick > 900 { break }
                continue
            }
            path.append(thrown.position)
            let far: RailSide = now.placement.offset >= 0 ? .left : .right
            if far != pin.side, abs(now.placement.offset) >= track.halfWidth(far, at: now.placement, deformation: race.state.deformation) - radius - 1e-3 {
                landing = thrown.position
                break
            }
        }
        guard let launch else { return nil }
        return TossFlight(toss: toss, launch: launch, heading: heading, path: path, landing: landing)
    }

    /// Ships on a grid built from `configuration`: the pilot and the rivals.
    public static func field(for configuration: TrackConfiguration) -> Int {
        1 + max(0, min(maximumRivals, configuration.rivalCount))
    }

    public mutating func updateConfiguration(_ newConfig: TrackConfiguration) {
        self.configuration = newConfig
    }

    public var countdownSecondsRemaining: Double { max(0, countdownRemaining) }

    public static func countdownSecondsRemaining(tick: UInt64, configuration: TrackConfiguration) -> Double {
        max(0, configuration.stagingSeconds + configuration.countdownSeconds - Double(tick) * configuration.stepDuration)
    }

    /// Red lights lit on the grid at `tick`: none while staging, then one
    /// to three. All three stay
    /// lit through the random hold, until the race goes green. Worked out
    /// from the tick alone, so a guest's lights match the host's.
    public static func redLights(tick: UInt64, configuration: TrackConfiguration) -> Int {
        let interval = max(configuration.stepDuration, configuration.countdownSeconds / 3)
        let seconds = Double(tick) * configuration.stepDuration - configuration.stagingSeconds
        guard seconds >= 0 else { return 0 }
        return max(1, min(3, Int(seconds / interval) + 1))
    }

    /// A fresh hold for the lights: long enough that nobody can count it.
    public static func randomStartHold() -> Double {
        Double.random(in: 0.25 ... 1.75)
    }

    /// Seconds until bolts and ropes are live, from what any board can see.
    public static func weaponsColdSecondsRemaining(state: TrackState, configuration: TrackConfiguration) -> Double {
        state.phase == .countdown
            ? configuration.weaponsColdSeconds
            : max(0, configuration.weaponsColdSeconds - state.elapsed)
    }

    /// How long a rival takes to see the green: a fixed scatter per car and
    /// start, so a sharp pilot can beat most of the grid off the line.
    static func rivalReaction(car: Int, hold: Double) -> Double {
        let seed = sin(Double(car) * 12.9898 + hold * 78.233) * 43758.5453
        return 0.18 + 0.32 * (seed - seed.rounded(.down))
    }

    public mutating func step(input: PlayerInput) {
        step(inputs: [0: input])
    }

    mutating func step(input: PlayerInput, rivalInputs: [PlayerInput]?) {
        var inputs = [0: input]
        for (offset, rival) in (rivalInputs ?? []).enumerated() { inputs[offset + 1] = rival }
        step(inputs: inputs)
    }

    public mutating func step(inputs: [Int: PlayerInput]) {
        let dt = configuration.stepDuration
        if state.phase == .countdown {
            var events: [TrackEvent] = []
            countdownRemaining -= dt
            if countdownRemaining <= 0 {
                countdownRemaining = 0
                state.phase = .racing
                goGreen(inputs: inputs, events: &events)
            }
            state.tick &+= 1
            lastEvents = events
            return
        }

        var events: [TrackEvent] = []
        state.elapsed += dt
        if weaponsColdTicks > 0 { weaponsColdTicks -= 1 }
        var controls: [PlayerInput] = []
        let snapshot = state
        for index in state.cars.indices {
            if let input = inputs[index], state.cars[index].finishSeconds == nil {
                controls.append(input)
            } else if index >= humanSeats, !state.cars[index].wrecked, state.cars[index].finishSeconds == nil {
                let trigger = triggers.indices.contains(index) ? triggers[index] : Trigger()
                let context = BotContext(track: track, configuration: configuration, state: snapshot,
                    carIndex: index, weaponCooldownTicks: trigger.cooldown)
                let decision = botDrivers[index].decide(context)
                controls.append(decision.input)
            } else {
                botDrivers[index].reset()
                controls.append(state.cars[index].wrecked ? .idle(tick: state.tick) : Self.paceCommand(
                    track: track, car: state.cars[index], configuration: configuration,
                    pace: configuration.rivalPace, tick: state.tick))
            }
        }
        launch(inputs: inputs, controls: &controls, events: &events)
        for index in state.cars.indices {
            integrate(car: index, control: controls[index])
        }
        // Every shooter still flying fires, even once the host's own race is
        // over: a guest's pads must not go dead because car 0 finished or
        // blew up. The autopilot holds its own fire off the flag.
        fireWeapons(controls: controls, events: &events)
        haulRopes(events: &events)
        flyBolts(events: &events)
        resolveShipContacts(events: &events)
        for index in state.cars.indices {
            settle(car: index, events: &events)
        }
        if configuration.wreckAtFullDamage {
            for index in state.cars.indices
            where state.cars[index].damage >= 0.999 && !state.cars[index].wrecked && state.cars[index].finishSeconds == nil {
                wreck(index, at: state.cars[index].position, events: &events)
            }
        }
        for event in events {
            if case let .impact(car, share) = event, share >= 0.5, botDrivers.indices.contains(car) {
                botDrivers[car].noteImpact(at: state.elapsed)
            }
        }
        state.tick &+= 1
        lastEvents = events
    }

    /// Every ship is in: over the line or wrecked. Nothing left to race.
    public var isSettled: Bool {
        state.cars.allSatisfy { $0.finishSeconds != nil || $0.wrecked }
    }

    /// Races the rest of the field with nobody on the pads -- bots on their
    /// line, any pilot's car on autopilot -- until every ship is in or
    /// `maxTicks` are spent. A pilot who wrecked in the lead is passed by
    /// everyone who would have passed them, and takes whatever is left.
    /// Returns the finishes and wrecks it produced, in order; laps, strikes
    /// and shots along the way are not worth announcing at this speed.
    @discardableResult
    public mutating func runToFinish(maxTicks: Int) -> [TrackEvent] {
        var produced: [TrackEvent] = []
        var spent = 0
        while state.phase != .countdown, !isSettled, spent < maxTicks {
            step(inputs: [:])
            spent += 1
            for event in lastEvents {
                switch event {
                case .carFinished, .carWrecked: produced.append(event)
                default: break
                }
            }
        }
        return produced
    }

    /// The lights go green: anyone already on the gas jumped it, everyone
    /// else is timed to their first press, and weapons stay cold a while.
    private mutating func goGreen(inputs: [Int: PlayerInput], events: inout [TrackEvent]) {
        let dt = configuration.stepDuration
        weaponsColdTicks = Int((configuration.weaponsColdSeconds / dt).rounded())
        launches = state.cars.indices.map { index in
            var launch = Launch()
            if let input = inputs[index] {
                if input.thrust {
                    launch.flooded = true
                    events.append(.launch(car: index, grade: .jumped, reaction: 0))
                } else {
                    launch.watching = true
                }
            } else {
                launch.holdUntil = Self.rivalReaction(car: index, hold: startHold)
            }
            return launch
        }
    }

    /// The first seconds of a race: a flooded jump start burns nothing
    /// until it is pumped back to life, rivals wait out their reaction, and
    /// every ship's first press is timed and paid out along the nose.
    private mutating func launch(inputs: [Int: PlayerInput], controls: inout [PlayerInput], events: inout [TrackEvent]) {
        guard !launches.isEmpty else { return }
        for index in controls.indices where index < launches.count {
            if launches[index].flooded {
                // Pumps are read off the raw pad: the burn below is cut.
                let gas = inputs[index]?.thrust ?? false
                if gas, !launches[index].gasWasOn { launches[index].pumps += 1 }
                launches[index].gasWasOn = gas
                let pumped = launches[index].pumps >= configuration.relightPumps
                    && state.elapsed >= configuration.jumpStartStallSeconds
                if pumped || state.elapsed >= configuration.relightAutoSeconds {
                    launches[index].flooded = false
                    events.append(.relit(car: index))
                } else {
                    controls[index].thrust = false
                }
                continue
            }
            if inputs[index] == nil, launches[index].holdUntil > 0 {
                // A rival goes on its reaction, and is paid for it like
                // anyone: the field strings out off the line.
                if state.elapsed < launches[index].holdUntil {
                    controls[index].thrust = false
                    continue
                }
                let reaction = launches[index].holdUntil
                launches[index].holdUntil = 0
                pay(launch: index, reaction: reaction, events: &events)
                continue
            }
            // A seat with no pads at the green that has them now (a late
            // guest) launches as a pilot would have: unpaid, and never later.
            launches[index].holdUntil = 0
            guard launches[index].watching, inputs[index] != nil else { continue }
            if controls[index].thrust {
                launches[index].watching = false
                pay(launch: index, reaction: Self.launchReaction(heard: state.elapsed, reported: inputs[index]?.launchReaction), events: &events)
            } else if state.elapsed > configuration.launchWindowSeconds {
                launches[index].watching = false
            }
        }
        if launches.allSatisfy({ !$0.flooded && !$0.watching && $0.holdUntil == 0 }) {
            launches = []
        }
    }

    /// Most of a round trip a guest's own timing may take off the host's.
    public static let launchLatencyCredit = 0.3

    /// A launch timed as the pilot saw it: the guest's own reaction, taken
    /// off when its press reached the host by no more than
    /// `launchLatencyCredit`, so a claimed reaction never beats a round
    /// trip it did not have. No report (the host, solo) is the host's clock.
    public static func launchReaction(heard: Double, reported: Double?) -> Double {
        guard let reported, reported.isFinite else { return heard }
        return min(heard, max(reported, heard - launchLatencyCredit, 0))
    }

    private mutating func pay(launch index: Int, reaction: Double, events: inout [TrackEvent]) {
        let boost = configuration.launchBoost(reaction: reaction)
        guard boost > 0 else { return }
        let car = state.cars[index]
        state.cars[index].velocity += SIMD2(cos(car.heading), sin(car.heading)) * boost
        let grade: LaunchGrade = reaction <= configuration.launchPerfectSeconds ? .perfect
            : reaction <= configuration.launchGoodSeconds ? .good : .late
        events.append(.launch(car: index, grade: grade, reaction: reaction))
    }

    private mutating func integrate(car index: Int, control: PlayerInput) {
        let car = state.cars[index]
        let grip = Self.wallGrip(car, track: track, configuration: configuration, deformation: state.deformation)
        state.cars[index] = Self.fly(car, control: control, configuration: configuration, wallGrip: grip)
    }

    static func wallGrip(
        _ car: CarState,
        track: TrackGeometry,
        configuration: TrackConfiguration,
        deformation: RailDeformation
    ) -> Double {
        guard car.strikeCooldown == 0 else { return 0 }
        let side: RailSide = car.railOffset >= 0 ? .left : .right
        let limit = track.halfWidth(side, index: car.sampleIndex, deformation: deformation) - configuration.shipRadius
        let gap = limit - abs(car.railOffset)
        return 1 - TrackGeometry.smoothstep(0, configuration.shipRadius, gap)
    }

    static let reseatSpeed = 0.08

    static func fly(_ ship: CarState, control: PlayerInput, configuration: TrackConfiguration, wallGrip: Double = 0) -> CarState {
        let dt = configuration.stepDuration
        var car = ship
        guard !car.wrecked else {
            car.velocity = .zero
            car.spin = 0
            car.thrusting = false
            car.retroing = false
            return car
        }
        let power = configuration.power(damage: car.damage)
        car.lapClock += dt
        car.heading += control.torque * configuration.torqueRate * power * dt
        if car.spin != 0 {
            car.heading += car.spin * dt
            car.spin *= max(0, 1 - configuration.spinDecay * dt)
            if abs(car.spin) < 0.01 { car.spin = 0 }
        }
        let nose = SIMD2(cos(car.heading), sin(car.heading))
        var acceleration = SIMD2<Double>(0, 0)
        if control.thrust {
            acceleration += nose * (configuration.thrustAcceleration * power)
        }
        if control.tractor {
            acceleration -= nose * (configuration.retroAcceleration * power)
        }
        let speed = simd_length(car.velocity)
        // Drag is the burn's limit, not a brake: off the gas a ship coasts
        // with no loss at all up to full-burn terminal, so lifting to throw
        // a bolt costs nothing (Ian, 2026-10-17: "zero drag" off the gas).
        // Only speed past terminal -- a kicker, a launch, a slope -- still
        // bleeds back while coasting.
        let cruise = configuration.cruiseSpeed * power
        let limit = control.thrust ? cruise : cruise + configuration.thrustAcceleration * power / configuration.dragRate
        if speed > limit {
            acceleration -= car.velocity / speed * ((speed - limit) * configuration.dragRate)
        }
        car.velocity += acceleration * dt
        let travelSpeed = simd_length(car.velocity)
        // Thruster-Dependent Grip (Decoupled Rotation): Drift adjustment ONLY bites if thrust is active!
        if configuration.driftGrip > 0, travelSpeed > 0.05, !control.tractor, control.thrust {
            let travel = atan2(car.velocity.y, car.velocity.x)
            var slip = car.heading - travel
            slip = atan2(sin(slip), cos(slip))
            if abs(slip) < .pi / 2 {
                let turning = control.torque == 0 ? slip : control.torque
                let allowance = slip * turning >= 0 ? configuration.tailSlip : configuration.noseSlip
                let excess = abs(slip) - allowance
                if excess > 0 {
                    let swing = min(excess, configuration.driftGrip * configuration.driftRate * power * dt) * (1 - min(1, wallGrip))
                    let turned = travel + (slip > 0 ? swing : -swing)
                    car.velocity = SIMD2(cos(turned), sin(turned)) * travelSpeed
                }
            }
        }
        car.position += car.velocity * dt
        car.thrusting = control.thrust
        car.retroing = control.tractor
        return car
    }

    private mutating func fireWeapons(controls: [PlayerInput], events: inout [TrackEvent]) {
        if triggers.count != state.cars.count {
            triggers = Array(repeating: Trigger(), count: state.cars.count)
        }
        for index in state.cars.indices {
            let pull = Self.pullTrigger(
                &state.cars[index],
                trigger: &triggers[index],
                control: controls[index],
                roped: state.ropes.contains { $0.owner == index },
                weaponsCold: weaponsColdTicks > 0,
                configuration: configuration
            )
            switch pull {
            case .none:
                break
            case .release:
                guard let attached = state.ropes.first(where: { $0.owner == index }) else { break }
                state.ropes.removeAll { $0.owner == index }
                events.append(.ropeSnapped(car: index, target: attached.target))
            case let .bolt(muzzle, velocity):
                state.bolts.append(Bolt(
                    owner: index,
                    position: muzzle,
                    velocity: velocity,
                    sampleIndex: state.cars[index].sampleIndex,
                    ticksLeft: Int((configuration.boltSeconds / configuration.stepDuration).rounded())
                ))
                events.append(.boltFired(car: index, position: muzzle))
            case let .rope(muzzle, fresh, walls):
                let cast = castRope(from: index, charge: 1)
                let caught = Self.beamCatch(cast, walls: walls)
                if let target = caught {
                    state.ropes.append(Rope(owner: index, target: target, ticksLeft: Self.ropeTicks(configuration, target: target)))
                    if case .wall = target { triggers[index].wallSpent = true }
                }
                if fresh || caught != nil {
                    events.append(.ropeCast(car: index, target: caught, from: muzzle, to: cast.end))
                }
            }
        }
    }

    /// What one ship's pads did with its weapons this tick.
    enum TriggerPull: Equatable, Sendable {
        case none
        /// The beam pad came up with something held: let it go.
        case release
        /// A bolt left the muzzle at this velocity.
        case bolt(muzzle: SIMD2<Double>, velocity: SIMD2<Double>)
        /// The beam is on and holding nothing: sweep the cone from the
        /// muzzle. `fresh` is the tick it switched on.
        /// `walls` is false once this hold has had its wall whip.
        case rope(muzzle: SIMD2<Double>, fresh: Bool, walls: Bool)
    }

    /// A beam on a ship holds as long as the pad does. On the rail it is a
    /// whip, not a mooring: `ropeSeconds` at most, one per press -- the wall
    /// pulls harder than the engine.
    static func ropeTicks(_ configuration: TrackConfiguration, target: RopeTarget? = nil) -> Int {
        if case .wall = target {
            return Int((configuration.ropeSeconds / configuration.stepDuration).rounded())
        }
        return Int(Int32.max)
    }

    /// What a sweeping beam grabs: the cast, less the rail once this hold
    /// has had it.
    static func beamCatch(_ cast: (target: RopeTarget?, end: SIMD2<Double>), walls: Bool) -> RopeTarget? {
        if case .wall = cast.target, !walls { return nil }
        return cast.target
    }

    /// One ship's trigger for one tick: the refire delay, the cold start,
    /// and the recoil a shot or a cast costs the shooter. The host runs it
    /// for every car and a predicting guest for its own, so a guest's ship
    /// kicks back the moment it fires instead of a round trip later.
    static func pullTrigger(
        _ car: inout CarState,
        trigger: inout Trigger,
        control: PlayerInput,
        roped: Bool,
        weaponsCold: Bool,
        configuration: TrackConfiguration
    ) -> TriggerPull {
        defer {
            trigger.fireHeld = control.fire
            trigger.ropeHeld = control.rope
        }
        if !control.rope {
            trigger.beaming = false
            trigger.wallSpent = false
        }
        // Letting go of the pad lets go of the catch, even during the
        // refire delay.
        if roped, !control.rope {
            if trigger.cooldown > 0 { trigger.cooldown -= 1 }
            return .release
        }
        let cooling = trigger.cooldown > 0
        if cooling { trigger.cooldown -= 1 }
        // Off the line nothing fires.
        if weaponsCold {
            car.ropeCharge = 0
            trigger.beaming = false
            return .none
        }
        guard car.finishSeconds == nil, !car.wrecked else { return .none }
        let nose = SIMD2(cos(car.heading), sin(car.heading))
        let muzzle = car.position + nose * (configuration.shipRadius + configuration.boltRadius)
        car.ropeCharge = 0
        let refire = Int((configuration.refireSeconds / configuration.stepDuration).rounded())
        if !cooling, control.fire, !trigger.fireHeld {
            let velocity = car.velocity + nose * configuration.boltSpeed
            car.velocity -= nose * configuration.boltRecoil
            trigger.cooldown = refire
            return .bolt(muzzle: muzzle, velocity: velocity)
        } else if !cooling, control.rope, !trigger.beaming {
            // A pad held through the refire delay switches on the moment
            // it ends. Switching on is what costs speed; the sweep is free.
            car.velocity -= nose * configuration.ropeRecoil
            trigger.cooldown = refire
            trigger.beaming = true
            return roped ? .none : .rope(muzzle: muzzle, fresh: true, walls: !trigger.wallSpent)
        } else if control.rope, trigger.beaming, !roped {
            return .rope(muzzle: muzzle, fresh: false, walls: !trigger.wallSpent)
        }
        return .none
    }

    func castRope(from index: Int, charge: Double) -> (target: RopeTarget?, end: SIMD2<Double>) {
        Self.castRope(from: index, charge: charge, state: state, track: track, configuration: configuration)
    }

    /// Where a rope cast dead ahead from `index` right now would land: a
    /// ship in the catch tube, else the first rail within reach, else
    /// nothing. Public so the board can draw the aim before the release.
    public static func castRope(
        from index: Int,
        charge: Double,
        state: TrackState,
        track: TrackGeometry,
        configuration: TrackConfiguration
    ) -> (target: RopeTarget?, end: SIMD2<Double>) {
        castRope(from: index, charge: charge, cars: state.cars, deformation: state.deformation,
                 track: track, configuration: configuration)
    }

    static func castRope(
        from index: Int,
        charge: Double,
        cars: [CarState],
        deformation: RailDeformation,
        track: TrackGeometry,
        configuration: TrackConfiguration
    ) -> (target: RopeTarget?, end: SIMD2<Double>) {
        let car = cars[index]
        let nose = SIMD2(cos(car.heading), sin(car.heading))
        let maxReach = configuration.ropeRange * charge
        let reach = clearRun(
            from: car.position, along: nose, limit: maxReach, near: car.sampleIndex,
            track: track, deformation: deformation, stride: configuration.shipRadius
        )
        let catchRadius = configuration.shipRadius * configuration.ropeCatch
        let spread = tan(configuration.beamHalfAngle)
        var caughtCar: (index: Int, along: Double)?
        for other in cars.indices where other != index && !cars[other].wrecked {
            guard track.sameLevel(car.sampleIndex, cars[other].sampleIndex) else { continue }
            let gap = cars[other].position - car.position
            let along = simd_dot(gap, nose)
            guard along > 0, along <= maxReach, along < (caughtCar?.along ?? .infinity) else { continue }
            // A thin tube off the nose, opening into the beam's cone.
            let off = abs(gap.x * nose.y - gap.y * nose.x)
            guard off <= max(catchRadius, along * spread) else { continue }
            // Off the nose line the rail can stand between: the beam needs
            // a clear line to the hull itself.
            // Closer than a held beam lets go at, it would only snap again.
            let length = simd_length(gap)
            guard length > configuration.shipRadius * 2.5 else { continue }
            guard clearRun(from: car.position, along: gap / length, limit: length, near: car.sampleIndex,
                           track: track, deformation: deformation, stride: configuration.shipRadius) >= length - 0.01
            else { continue }
            caughtCar = (other, along)
        }
        if let caught = caughtCar {
            return (.car(caught.index), cars[caught.index].position)
        } else if reach < maxReach - 0.01, reach > configuration.shipRadius * 1.2 {
            let hit = car.position + nose * reach
            return (.wall(hit), hit)
        }
        return (nil, car.position + nose * reach)
    }

    /// How far a straight line runs before it leaves the road.
    private func clearRun(from origin: SIMD2<Double>, along direction: SIMD2<Double>, limit: Double, near hint: Int) -> Double {
        Self.clearRun(
            from: origin, along: direction, limit: limit, near: hint,
            track: track, deformation: state.deformation, stride: configuration.shipRadius
        )
    }

    /// Samples either side of the last placement a beam march searches. The
    /// Mac host spent a tenth of its frame in `TrackGeometry.nearest` (build
    /// 81's profile), nearly all of it bots casting the beam every tick.
    static let clearRunWindow = 4

    private static func clearRun(
        from origin: SIMD2<Double>,
        along direction: SIMD2<Double>,
        limit: Double,
        near hint: Int,
        track: TrackGeometry,
        deformation: RailDeformation,
        stride: Double
    ) -> Double {
        var run = 0.0
        var sample = hint
        while run < limit {
            let next = min(limit, run + stride)
            // A stride of a hull radius moves the hint a sample or two, so a
            // narrow window finds it; `placement` widens by itself if not.
            let placement = track.placement(of: origin + direction * next, near: sample, window: Self.clearRunWindow)
            let side: RailSide = placement.offset >= 0 ? .left : .right
            if abs(placement.offset) > track.halfWidth(side, at: placement, deformation: deformation) { return run }
            sample = placement.sampleIndex
            run = next
        }
        return limit
    }

    /// A holding rope is a line in tension: it hauls its owner forward and
    /// its target back by the same amount, so what one gains the other has
    /// lost. It lets go when time runs out, the pair close up or pull too
    /// far apart, a rail comes between them, or either takes the flag.
    private mutating func haulRopes(events: inout [TrackEvent]) {
        state.ropes = state.ropes.compactMap { rope in
            var rope = rope
            let owner = state.cars[rope.owner]
            rope.ticksLeft -= 1
            let active = rope.ticksLeft > 0 && owner.finishSeconds == nil && !owner.wrecked
            
            var target: CarState?
            if case let .car(targetIndex) = rope.target { target = state.cars[targetIndex] }
            guard let pull = Self.ropeHaul(owner: owner, rope: rope, target: target, active: active,
                track: track, configuration: configuration, deformation: state.deformation) else {
                events.append(.ropeSnapped(car: rope.owner, target: rope.target))
                return nil
            }
            state.cars[rope.owner].velocity += pull
            if case let .car(targetIndex) = rope.target { state.cars[targetIndex].velocity -= pull }
            return rope
        }
    }

    /// One tick of a holding rope's pull on its owner, or nil if it lets go.
    /// A ship on the end is pulled back by as much. `rope.ticksLeft` is
    /// already this tick's.
    static func ropeHaul(
        owner: CarState,
        rope: Rope,
        target: CarState?,
        active: Bool,
        track: TrackGeometry,
        configuration: TrackConfiguration,
        deformation: RailDeformation
    ) -> SIMD2<Double>? {
        switch rope.target {
        case .car:
            guard let target else { return nil }
            let gap = target.position - owner.position
            let length = simd_length(gap)
            let holds = active
                && length > configuration.shipRadius * 2.5
                && length < configuration.ropeRange * 1.3
                && target.finishSeconds == nil
                && !target.wrecked
                && track.sameLevel(owner.sampleIndex, target.sampleIndex)
                && clearRun(from: owner.position, along: gap / length, limit: length, near: owner.sampleIndex,
                            track: track, deformation: deformation, stride: configuration.shipRadius) >= length - 0.01
            guard holds else { return nil }
            return gap / length * (configuration.ropePull * configuration.stepDuration)
        case .wall(let anchorPoint):
            guard active else { return nil }
            return wallRopeImpulse(owner: owner, anchor: anchorPoint, remainingTicks: rope.ticksLeft,
                configuration: configuration, track: track, deformation: deformation)
        }
    }

    /// Shared with bot forecasts: exact wall hold and force, after lifetime decrements.
    static func wallRopeImpulse(owner: CarState, anchor: SIMD2<Double>, remainingTicks: Int,
                                configuration: TrackConfiguration, track: TrackGeometry,
                                deformation: RailDeformation) -> SIMD2<Double>? {
        let gap = anchor - owner.position
        let length = simd_length(gap)
        // Once the anchor is well behind the ship's travel (over 120°) the
        // whip is done: it would only haul the ship backwards. Square-on is
        // still a turn, and the cast's own recoil leaves a slow ship there.
        guard remainingTicks > 0, owner.finishSeconds == nil, !owner.wrecked,
              simd_dot(gap, owner.velocity) >= -0.5 * length * simd_length(owner.velocity),
              length > configuration.shipRadius * 1.2,
              length < configuration.ropeRange * 1.5,
              clearRun(from: owner.position, along: gap / length, limit: length, near: owner.sampleIndex,
                       track: track, deformation: deformation, stride: configuration.shipRadius) >= length - 0.1 else { return nil }
        return gap / length * (configuration.ropePull * configuration.ropeWallPull * configuration.stepDuration)
    }

    /// Bolts fly straight, die on a rail, and hand whatever they hit their
    /// momentum plus a spin: struck left of the target's middle it turns
    /// one way, right of it the other, dead centre hardly at all.
    private mutating func flyBolts(events: inout [TrackEvent]) {
        let dt = configuration.stepDuration
        let reach = configuration.shipRadius + configuration.boltRadius
        state.bolts = state.bolts.compactMap { bolt in
            var bolt = bolt
            bolt.ticksLeft -= 1
            guard bolt.ticksLeft > 0 else { return nil }
            bolt.position += bolt.velocity * dt
            let placement = track.placement(of: bolt.position, near: bolt.sampleIndex)
            let side: RailSide = placement.offset >= 0 ? .left : .right
            guard abs(placement.offset) < track.halfWidth(side, at: placement, deformation: state.deformation) else { return nil }
            bolt.sampleIndex = placement.sampleIndex
            for index in state.cars.indices where index != bolt.owner && !state.cars[index].wrecked {
                let car = state.cars[index]
                let gap = bolt.position - car.position
                guard simd_length(gap) < reach, track.sameLevel(car.sampleIndex, bolt.sampleIndex) else { continue }
                let relative = bolt.velocity - car.velocity
                state.cars[index].velocity += relative * configuration.boltMass
                let speed = simd_length(relative)
                if speed > 1e-9 {
                    // How far off the hull's middle the blow landed, -1 to 1.
                    let lever = (gap.x * relative.y - gap.y * relative.x) / (speed * reach)
                    let turn = abs(lever) < 0.15 ? (lever < 0 ? -0.15 : 0.15) : lever
                    state.cars[index].spin += configuration.boltSpin * max(-1, min(1, turn))
                }
                events.append(.boltHit(car: bolt.owner, target: index, position: bolt.position))
                return nil
            }
            return bolt
        }
    }

    // MARK: Contact

    private mutating func resolveShipContacts(events: inout [TrackEvent]) {
        let reach = configuration.shipRadius * 2
        let count = state.cars.count
        var pair: UInt64 = 0
        for a in 0 ..< count {
            for b in (a + 1) ..< count {
                let bit: UInt64 = 1 << pair
                pair += 1
                let delta = state.cars[b].position - state.cars[a].position
                let distance = simd_length(delta)
                // One on a bridge and one underneath pass straight through,
                // and so does anything through a wreck.
                guard distance < reach, !state.cars[a].wrecked, !state.cars[b].wrecked,
                      track.sameLevel(state.cars[a].sampleIndex, state.cars[b].sampleIndex) else {
                    state.touchingPairs &= ~bit
                    continue
                }
                let normal = distance > 1e-9 ? delta / distance : SIMD2(cos(state.cars[a].heading), sin(state.cars[a].heading))
                let overlap = reach - distance
                state.cars[a].position -= normal * (overlap / 2)
                state.cars[b].position += normal * (overlap / 2)
                
                let relativeVelocity = state.cars[a].velocity - state.cars[b].velocity
                let closing = simd_dot(relativeVelocity, normal)
                let effectiveCrashSpeed = ShipContactSeverity.speed(relativeVelocity: relativeVelocity, normal: normal)
                
                if crashOutLive, state.touchingPairs & bit == 0,
                   case let share = effectiveCrashSpeed / configuration.crashOutClosingSpeed, share >= Self.impactShareFloor {
                    for car in [a, b] where state.cars[car].finishSeconds == nil {
                        events.append(.impact(car: car, share: share))
                    }
                }
                if crashesOut(a, b, closing: effectiveCrashSpeed) {
                    let at = state.cars[a].position + normal * configuration.shipRadius
                    for car in [a, b] { wreck(car, at: at, events: &events) }
                    state.touchingPairs &= ~bit
                    continue
                }
                if closing > 0 {
                    // Equal masses: each takes half the exchange.
                    let impulse = closing * (1 + configuration.shipRestitution) / 2
                    state.cars[a].velocity -= normal * impulse
                    state.cars[b].velocity += normal * impulse
                    
                    let hurt = max(0, effectiveCrashSpeed - Self.contactDamageThreshold) * configuration.damagePerHit * 0.8
                    state.cars[a].damage = min(1, state.cars[a].damage + hurt)
                    state.cars[b].damage = min(1, state.cars[b].damage + hurt)
                    if closing > 0.15, state.touchingPairs & bit == 0 {
                        events.append(.shipContact(
                            first: a,
                            second: b,
                            position: state.cars[a].position + normal * configuration.shipRadius,
                            severity: min(1, closing)
                        ))
                    }
                }
                state.touchingPairs |= bit
            }
        }
    }

    /// A touch this far under the limit is not worth a gauge, or a reliable
    /// message to every guest.
    static let impactShareFloor = 0.2

    private var crashOutLive: Bool { configuration.crashOutEnabled && state.phase != .countdown }

    /// Crash Out: both still racing, and they met too hard -- head-on,
    /// T-bone or rear-end alike.
    private func crashesOut(_ a: Int, _ b: Int, closing: Double) -> Bool {
        crashOutLive && closing > configuration.crashOutClosingSpeed
            && state.cars[a].finishSeconds == nil && state.cars[b].finishSeconds == nil
    }

    /// Crash Out: the ship's rail hits this tick, each scored against the
    /// limit; one over it blows the ship up where it hit. A kicker's launch
    /// (angle 0) drove into nothing and never counts.
    private mutating func scoreRailHits(of index: Int, in tickEvents: [TrackEvent], events: inout [TrackEvent]) {
        guard crashOutLive, state.cars[index].finishSeconds == nil else { return }
        for event in tickEvents {
            guard case let .railStrike(car, position, _, angle, speed) = event, car == index, angle > 0 else { continue }
            // Only the head-on part of a hit counts: a glance, however fast,
            // scores nothing.
            let share = speed * configuration.headOn(angle) / configuration.crashOutWallSpeed
            if share >= Self.impactShareFloor { events.append(.impact(car: index, share: share)) }
            if share > 1 {
                wreck(index, at: position, events: &events)
                return
            }
        }
    }

    /// That ship is out: stopped where it blew up, ranked by how far it got.
    /// The pilot's race is over with it.
    private mutating func wreck(_ index: Int, at position: SIMD2<Double>, events: inout [TrackEvent]) {
        let crashVelocity = state.cars[index].velocity
        state.cars[index].wrecked = true
        state.cars[index].velocity = .zero
        state.cars[index].spin = 0
        state.cars[index].thrusting = false
        state.cars[index].retroing = false
        state.cars[index].ropeCharge = 0
        state.cars[index].railContact = false
        state.ropes.removeAll { rope in
            if rope.owner == index { return true }
            if case .car(let target) = rope.target, target == index { return true }
            return false
        }
        let place = state.place(of: index)
        events.append(.carWrecked(car: index, position: position, velocity: crashVelocity, place: place))
        if index == 0, state.phase == .racing {
            state.phase = .finished
            events.append(.raceFinished(place: place))
        }
    }

    /// Rails, then laps. The per-ship work is `Self.settle`, pure; this
    /// applies what that tick did to the things every ship shares -- the rail
    /// it dented, the rut it wore, the flag it took -- before the next ship
    /// on the grid is settled against them.
    private mutating func settle(car index: Int, events: inout [TrackEvent]) {
        guard !state.cars[index].wrecked else { return }
        let settled = Self.settle(
            state.cars[index],
            index: index,
            track: track,
            configuration: configuration,
            deformation: state.deformation,
            rutMap: state.rutMap,
            phase: state.phase,
            lapsToWin: state.lapsToWin,
            elapsed: state.elapsed
        )
        events += settled.events
        if let bend = settled.bend {
            state.deformation.bend(
                bend.side,
                around: bend.sampleIndex,
                by: bend.amount,
                radius: configuration.bendRadius,
                cap: configuration.bendCap,
                track: track
            )
        }
        if let wear = settled.wear {
            state.rutMap.deposit(around: wear.sampleIndex, normalizedOffset: wear.normalizedOffset, amount: wear.amount, radius: wear.radius)
        }
        if settled.finished {
            state.finishOrder.append(index)
            let place = state.finishOrder.count
            events.append(.carFinished(car: index, place: place))
            if index == 0 {
                state.phase = .finished
                events.append(.raceFinished(place: place))
            }
        }
        state.cars[index] = settled.car
        scoreRailHits(of: index, in: settled.events, events: &events)
    }

    /// A dent one ship's tick would put in a rail.
    struct RailBend: Equatable, Sendable {
        var side: RailSide
        var sampleIndex: Int
        var amount: Double
    }

    /// The wear one ship's tick would carve into the tarmac.
    struct RutWear: Equatable, Sendable {
        var sampleIndex: Int
        var normalizedOffset: Double
        var amount: Double
        /// Half the groove's width, in rut-map bins at this spot.
        var radius: Double
    }

    /// One ship after its tick against the rails, and what that tick would
    /// have done to the shared track. Nothing shared is written here: the
    /// host applies these in grid order, and a guest predicting its own
    /// ship (`ShipPredictor`) presses them into its own copy of the track
    /// until the host's copy catches up.
    struct SettledShip: Sendable {
        var car: CarState
        var events: [TrackEvent] = []
        var bend: RailBend?
        var wear: RutWear?
        /// Took the flag this tick: the host seats it in the finish order.
        var finished = false
    }

    /// One ship's tick against the rails, then its laps: a pure function of
    /// the ship, the track and the shared state as it stands, so the host
    /// and a predicting guest fly a ship by the very same arithmetic.
    static func settle(
        _ ship: CarState,
        index: Int,
        track: TrackGeometry,
        configuration: TrackConfiguration,
        deformation: RailDeformation,
        rutMap: TrackRutMap,
        phase: RacePhase,
        lapsToWin: Int,
        elapsed: Double
    ) -> SettledShip {
        var car = ship
        var events: [TrackEvent] = []
        var bend: RailBend?
        var wear: RutWear?
        var finished = false
        // A berm's drive stops at a fifth over terminal speed, but a berm
        // never brakes: a ship that came in faster than that keeps what it
        // brought. With little drag a full burn runs far past terminal speed.
        var bermCap = max(configuration.terminalSpeed * (1 + configuration.bermSpeedCap), car.speed)
        var placement = track.placement(of: car.position, near: car.sampleIndex)
        let side: RailSide = placement.offset >= 0 ? .left : .right
        let width = track.halfWidth(side, at: placement, deformation: deformation)
        let limit = width - configuration.shipRadius
        if abs(placement.offset) > limit {
            let b = track.berm(side, at: placement.sampleIndex)
            let outward = track.railOutward(side, at: placement, deformation: deformation)
            car.position = placement.closest + placement.normal * (side.sign * limit)
            let into = simd_dot(car.velocity, outward)
            if into > 0 {
                strike(
                    car: &car,
                    index: index,
                    side: side,
                    placement: placement,
                    width: width,
                    outward: outward,
                    into: into,
                    track: track,
                    configuration: configuration,
                    bend: &bend,
                    events: &events
                )
                // A rail face turned back against the run is a tooth: the
                // penalty for cutting in is a hard shove back off that wall.
                if !track.inHairpin[placement.sampleIndex], simd_dot(outward, placement.tangent) < -0.5 {
                    car.velocity -= placement.normal * (side.sign * configuration.toothShove * into * (1 - b))
                }
            }
            if b > 0, car.speed > bermCap { car.velocity *= bermCap / car.speed }
            // A plain rail scrapes. A berm carries.
            car.velocity *= 1 - min(1, configuration.railScrape * (1 - b) * configuration.stepDuration)
            alignAlongRail(&car, outward: outward, berm: b, configuration: configuration)
            car.railContact = true
            placement = track.placement(of: car.position, near: placement.sampleIndex)
        } else {
            car.railContact = false
        }
        if car.strikeCooldown > 0 { car.strikeCooldown -= 1 }

        // Islands are solid: round one, or bounce off it.
        for block in track.blocks where track.sameLevel(placement.sampleIndex, block.sampleIndex) {
            var gap = track.samples[placement.sampleIndex].arcLength - track.samples[block.sampleIndex].arcLength
            gap -= track.totalLength * (gap / track.totalLength).rounded()
            guard abs(gap) < block.reach + configuration.shipRadius + 0.1 else { continue }
            let closest = block.closest(to: car.position)
            let away = car.position - closest
            let distance = simd_length(away)
            let reach = block.radius + configuration.shipRadius
            guard distance < reach else { continue }
            let normal = distance > 1e-9 ? away / distance : -placement.tangent
            car.position = closest + normal * reach
            let into = -simd_dot(car.velocity, normal)
            guard into > 0 else { continue }
            let speed = max(simd_length(car.velocity), 1e-9)
            let angle = into / speed
            let headOn = configuration.headOn(angle)
            let restitution = configuration.glanceRestitution
                + (configuration.headOnRestitution - configuration.glanceRestitution) * headOn
            let kept = 1 + (configuration.headOnSpeedKept - 1) * headOn
            let across = car.velocity + normal * into
            car.velocity = across * kept + normal * (into * restitution)
            let damageFactor = TrackGeometry.smoothstep(Self.headOnDamageLow, Self.headOnDamageHigh, angle)
            car.damage = min(1, car.damage + max(0, into - Self.damageThreshold) * configuration.damagePerHit * damageFactor * Self.impactWeight(into))
            if into > Self.strikeThreshold, car.strikeCooldown == 0 {
                events.append(.railStrike(
                    car: index,
                    position: closest + normal * block.radius,
                    severity: min(1, into / 1.2) * (0.3 + 0.7 * headOn),
                    angle: angle,
                    impactSpeed: into
                ))
                car.strikeCooldown = 10
            }
            placement = track.placement(of: car.position, near: placement.sampleIndex)
        }

        // Leaving a rhythm pocket's berm throws the ship off its lip, at
        // the lip's pitch, as hard as the rhythm's toss asks, and a little
        // faster (`tossBoost`). Nothing
        // here reads the pilot, so bots and guests are thrown the same.
        // Leaving is the tick the ship comes half a hull off the rail it rode.
        // Only a ship moving off it counts: a rail that falls away into the
        // pocket under a ship flying straight has not been left.
        if let toss = track.toss(at: placement.sampleIndex), toss.side.sign * placement.offset > 0,
           -toss.side.sign * simd_dot(car.velocity, placement.normal) > 0.05 * car.speed,
           track.halfWidth(toss.side, index: ship.sampleIndex, deformation: deformation) - toss.side.sign * ship.railOffset
               < configuration.shipRadius * 1.5,
           track.halfWidth(toss.side, at: placement, deformation: deformation) - toss.side.sign * placement.offset
               >= configuration.shipRadius * 1.5 {
            let speed = car.speed
            if speed > 1e-6, let heading = Self.tossHeading(toss, travel: car.velocity, tangent: placement.tangent, normal: placement.normal) {
                car.velocity = heading * speed * (1 + Self.tossBoost * toss.strength)
                // Still over the berm it left: its cap must not take the boost back.
                bermCap = max(bermCap, car.speed)
            }
        }
        car.sampleIndex = placement.sampleIndex
        car.railOffset = placement.offset

        // A wall holds a ship riding it -- a berm up to `bermHold`, a plain
        // rail harder, up to `railHold` -- drawing the hull back onto itself
        // without costing it speed. The outside wall of a bend already holds
        // a ship by the turn alone, so the hold only makes up what the turn
        // does not: whatever the corner, a burn aimed off the wall harder
        // than the hold peels the ship away.
        let grip = wallGrip(car, track: track, configuration: configuration, deformation: deformation)
        if grip > 0 {
            let wallSide: RailSide = placement.offset >= 0 ? .left : .right
            let toward = placement.normal * wallSide.sign
            let b = track.berm(wallSide, at: placement.sampleIndex)
            let along = simd_dot(car.velocity, placement.tangent)
            let bend = max(0, -track.curvature[placement.sampleIndex] * wallSide.sign)
            let hold = max(0, configuration.bermHold * b + configuration.railHold * (1 - b) - along * along * bend)
            let approach = simd_dot(car.velocity, toward)
            let speed = car.speed
            if approach < Self.reseatSpeed, speed > 1e-9 {
                car.velocity += toward * min(Self.reseatSpeed - approach, hold * grip * configuration.stepDuration)
                let kept = simd_length(car.velocity)
                if kept > 1e-9 { car.velocity *= speed / kept }
            }
        }

        // Gravity Ruts: wear accumulation and channeling
        let halfWidth = max(1e-6, placement.offset >= 0 ? track.leftWidth[placement.sampleIndex] : track.rightWidth[placement.sampleIndex])
        let normU = max(-1.0, min(1.0, placement.offset / halfWidth))
        let dt = configuration.stepDuration

        // A gravity slope tips the road one way -- toward a rail, down the
        // road, back up it, anything between -- and everything on it slides
        // that way, pilot input or not: bots and guests alike. Not on the
        // grid, though: a ship feels no slope until it first crosses the
        // line, so a slope painted behind the start can't drag the back rows
        // off the launch -- the run to the line is a clean holeshot for all.
        let slope = track.slope(at: placement.sampleIndex)
        let slopeAlong = track.slopeAlong(at: placement.sampleIndex)
        let padPull = track.padPull(at: placement.sampleIndex, offset: placement.offset)
        if slope != 0 || slopeAlong != 0 || padPull != .zero, car.lapProgress >= 0, phase == .racing || phase == .finished {
            car.velocity += (placement.normal * slope + placement.tangent * slopeAlong + padPull) * (configuration.slopePull * dt)
        }

        // A rut is as wide as a hull whatever the road's width, so its
        // radius in bins moves with the road.
        let rutRadius = max(1.5, min(4.0, configuration.rutHalfWidth / (halfWidth / Double(TrackRutMap.centerBin))))

        var currentlyInRut = false

        if !car.railContact, phase == .racing || phase == .finished {
            // A rut is felt, not forced. It leans a ship toward its middle
            // with a soft damped spring, sideways only -- it never turns the
            // nose or bends the path -- and only while the ship is flown
            // along it. Point the nose across and it lets go.
            if let rut = rutMap.rutChannel(at: placement.sampleIndex, normalizedOffset: normU, reach: rutRadius + 1) {
                let deltaOffset = rut.centerOffset * halfWidth - placement.offset
                let nose = SIMD2(cos(car.heading), sin(car.heading))
                let hold = TrackGeometry.smoothstep(0.80, 0.97, abs(simd_dot(nose, placement.tangent)))
                let grip = configuration.rutGrip * min(1.0, rut.wear) * hold
                if grip > 0 {
                    currentlyInRut = true
                    let stiffness = 12.0 * grip
                    let damping = 1.4 * stiffness.squareRoot()
                    let lateral = simd_dot(car.velocity, placement.normal)
                    car.velocity += placement.normal * ((deltaOffset * stiffness - lateral * damping) * dt)

                    // The reward for sitting in it: drive along the groove.
                    if abs(deltaOffset) < 0.5 * configuration.rutHalfWidth {
                        let cap = configuration.terminalSpeed * (1 + configuration.bermSpeedCap)
                        if car.speed < cap, car.speed > 1e-6 {
                            let boost = configuration.rutDrive * min(1.0, rut.wear) * hold * configuration.thrustAcceleration * dt
                            car.velocity *= min(cap, car.speed + boost) / car.speed
                        }
                    }
                }
            }
            // No shake: the wobble fields stay on the wire, at rest.
            car.rutWobbleTicks = 0
            car.rutWobbleIntensity = 0
            car.inRut = currentlyInRut

            // Carve wear into the tarmac
            let thrustFactor = car.thrusting ? 2.2 : 1.0
            let slipFactor = 1.0 + min(2.0, abs(car.heading - atan2(car.velocity.y, car.velocity.x)))
            let wearAmount = configuration.rutWearRate * (dt / (1.0 / 120.0)) * thrustFactor * slipFactor
            wear = RutWear(sampleIndex: placement.sampleIndex, normalizedOffset: normU, amount: wearAmount, radius: rutRadius)
        }

        // Center Berm Ridge: provides banking grip and drive along the inside line of corners
        // A painted one on a straight holds the middle of the road instead
        // of a corner's inside line.
        // A drawn line runs wherever it was drawn across the road: the
        // window is measured from the line, and it holds along the line.
        // Two running side by side: the one nearest the ship holds it.
        let lane = track.insideLane(near: placement.offset, at: placement.sampleIndex)
        let cb = lane?.strength ?? 0
        let lineOffset = lane?.offset ?? 0
        let drawn = lineOffset != 0
        let lineU = drawn ? max(-1.0, min(1.0, (placement.offset - lineOffset) / halfWidth)) : normU
        if cb > 0.05, !car.railContact, abs(lineU) < 0.35 {
            let curv = track.curvature[placement.sampleIndex]
            let bent = !drawn && abs(curv) > 0.08
            let isInsideLine = bent
                ? (curv > 0 && normU <= 0.08) || (curv < 0 && normU >= -0.08)
                : abs(lineU) <= 0.08
            do {
                if isInsideLine {
                    let outwardVelocity = bent ? simd_dot(car.velocity, placement.normal) * (curv > 0 ? 1.0 : -1.0) : 0
                    if outwardVelocity > 0 {
                        car.velocity -= placement.normal * (outwardVelocity * (curv > 0 ? 1.0 : -1.0) * min(1.0, cb * 8.0 * dt))
                    }
                    let travel = atan2(car.velocity.y, car.velocity.x)
                    let lineDirection = drawn ? track.insideBermDirection(lane: lane?.lane ?? 0, at: placement.sampleIndex) : placement.tangent
                    let trackDir = atan2(lineDirection.y, lineDirection.x)
                    var error = trackDir - travel
                    error = atan2(sin(error), cos(error))
                    if abs(error) < .pi / 2 {
                        let correction = error * min(1.0, cb * 4.0 * dt)
                        let newTravel = travel + correction
                        let spd = simd_length(car.velocity)
                        car.velocity = SIMD2(cos(newTravel), sin(newTravel)) * spd
                    }
                    let cap = configuration.terminalSpeed * (1 + configuration.bermSpeedCap)
                    if car.speed < cap {
                        let boost = configuration.bermDrive * cb * configuration.thrustAcceleration * dt * 0.85
                        let newSpeed = min(cap, car.speed + boost)
                        if car.speed > 1e-6 {
                            car.velocity *= newSpeed / car.speed
                        }
                    }
                }
            }
        }

        // Laps off the distance actually flown, wrapped short, so drifting
        // back over the line unwinds progress instead of banking a lap.
        var delta = placement.progress - car.lastProgress
        if delta > 0.5 { delta -= 1 }
        if delta < -0.5 { delta += 1 }
        let wasBeforeLine = car.lapProgress < 0
        car.lapProgress += delta
        car.lastProgress = placement.progress
        if wasBeforeLine, car.lapProgress >= 0 {
            car.lapClock = 0
        }
        while car.lapProgress >= Double(car.lapsCompleted + 1) {
            car.lapsCompleted += 1
            let lapTime = car.lapClock
            // Laps the autopilot flies after the flag are not the pilot's.
            if car.finishSeconds == nil, car.bestLapSeconds.map({ lapTime < $0 }) ?? true {
                car.bestLapSeconds = lapTime
            }
            events.append(.lapCompleted(car: index, lap: car.lapsCompleted, seconds: lapTime))
            car.lapClock = 0
        }
        if car.finishSeconds == nil, car.lapsCompleted >= lapsToWin {
            car.finishSeconds = elapsed
            finished = true
        }
        if track.berm(side, at: placement.sampleIndex) > 0, car.speed > bermCap {
            car.velocity *= bermCap / car.speed
        }
        return SettledShip(car: car, events: events, bend: bend, wear: wear, finished: finished)
    }

    /// A ship on a rail has its nose drawn along it, the way it is heading,
    /// so a rail carries a glancing ship round with it instead of only
    /// scrubbing speed. A nose pointed more than square into the rail, or
    /// back against the run, is left to the pilot.
    private static func alignAlongRail(_ car: inout CarState, outward: SIMD2<Double>, berm: Double, configuration: TrackConfiguration) {
        var along = SIMD2(-outward.y, outward.x)
        if simd_dot(along, car.velocity) < 0 { along = -along }
        var error = atan2(along.y, along.x) - car.heading
        error = atan2(sin(error), cos(error))
        guard abs(error) < .pi / 2 else { return }
        car.heading += error * min(1, configuration.railAlignRate * (1 - min(1, berm)) * configuration.stepDuration)
    }

    /// A ship moving into a rail. How square it hits decides everything: a
    /// glance settles onto the rail, barely bouncing, and costs no hull —
    /// rails are there to be ridden. A nose-first hit is thrown back out and
    /// hurts the hull. A kicker's ramp throws the ship off at any angle.
    ///
    /// The reflection: the velocity is split into the part into the rail
    /// (`normalPart`, along `outward`) and the part along it. The along part
    /// is kept -- all of it for a glance, `headOnSpeedKept` of it nose-first
    /// -- and the into part is thrown back out scaled by the restitution.
    private static func strike(
        car: inout CarState,
        index: Int,
        side: RailSide,
        placement: TrackGeometry.Placement,
        width: Double,
        outward: SIMD2<Double>,
        into: Double,
        track: TrackGeometry,
        configuration: TrackConfiguration,
        bend: inout RailBend?,
        events: inout [TrackEvent]
    ) {
        let b = track.berm(side, at: placement.sampleIndex)
        let speed = max(simd_length(car.velocity), 1e-9)
        let angle = into / speed
        let headOn = configuration.headOn(angle)
        var restitution = configuration.glanceRestitution
            + (configuration.headOnRestitution - configuration.glanceRestitution) * headOn
        // A kicker's ramp throws the ship off however gently it is taken:
        // that is the rhythm section. A tooth's face is steeper still and
        // is left to the head-on bounce and the tooth shove.
        let forward = simd_dot(car.velocity, placement.tangent) >= 0
        let ramp = -simd_dot(outward, placement.tangent) * (forward ? 1 : -1)
        let kicker = TrackGeometry.smoothstep(0.02, 0.1, ramp) * (1 - TrackGeometry.smoothstep(0.4, 0.6, ramp))
        restitution = max(restitution, configuration.kickerBounce * kicker * (1 - b))
        restitution *= 1 - b * configuration.bermGrab
        let kept = 1 + (configuration.headOnSpeedKept - 1) * headOn
            + (track.inHairpin[placement.sampleIndex] ? 0 : b * configuration.bermDrive * (1 - headOn))
        let normalPart = outward * into
        car.velocity = (car.velocity - normalPart) * kept - normalPart * restitution

        if forward && kicker > 0.05 && b < 0.5 {
            // Motocross rhythm section kicker: throws the ship smoothly across to the opposite rail
            let crossDir = -outward // Points inward across the track towards the opposite rail
            let currentFwdSpeed = max(0.2, simd_dot(car.velocity, placement.tangent))
            let launchSpeed = max(0.52, speed * configuration.kickerLaunch)
            let driveBoost = 1.0 + configuration.kickerDrive * kicker
            var newVel = (placement.tangent * currentFwdSpeed * driveBoost) + (crossDir * launchSpeed * kicker)
            // Like a berm, a kicker never brakes a ship that came in faster.
            let cap = max(configuration.terminalSpeed * (1 + configuration.bermSpeedCap * 1.5), speed)
            let newSpd = simd_length(newVel)
            if newSpd > cap { newVel *= cap / newSpd }
            car.velocity = newVel

            // Smoothly curve the heading along the launch trajectory
            let targetHeading = atan2(newVel.y, newVel.x)
            var hDiff = targetHeading - car.heading
            hDiff = atan2(sin(hDiff), cos(hDiff))
            car.heading += hDiff * min(1.0, 0.85 * kicker)

            // Break rail contact so the ship flies across cleanly
            car.railContact = false

            if car.strikeCooldown == 0 {
                events.append(.railStrike(
                    car: index,
                    position: placement.closest + placement.normal * (side.sign * width),
                    severity: 0.25 * kicker,
                    // A kicker throws the ship off the rail; nothing drove
                    // into it. Reporting no incidence keeps it outside the
                    // strike band, which is right -- taking a kicker is
                    // using the track, not crashing into it.
                    angle: 0,
                    impactSpeed: launchSpeed
                ))
                car.strikeCooldown = 8
            }
        }

        // Only a genuinely nose-first hit costs hull. Anything oblique enough
        // to still be called a glance dents the rail (below) but is free.
        let damageFactor = TrackGeometry.smoothstep(Self.headOnDamageLow, Self.headOnDamageHigh, angle)
        car.damage = min(1, car.damage + max(0, into - Self.damageThreshold) * configuration.damagePerHit * damageFactor * Self.impactWeight(into))

        // Harder and squarer bends more: a glance nudges the rail, a square
        // hit at speed reshapes it for everyone's next lap.
        let dent = configuration.bendPerHit * max(0, into - Self.bendThreshold) * (0.1 + 0.9 * headOn * headOn)
        if dent > Self.dentFloor {
            bend = RailBend(side: side, sampleIndex: placement.sampleIndex, amount: dent)
        }

        // One report per contact, plus one per fresh kick while grinding
        // along a rail, so a rhythm section sounds like rhythm.
        if into > Self.strikeThreshold, !car.railContact || car.strikeCooldown == 0 {
            events.append(.railStrike(
                car: index,
                position: placement.closest + placement.normal * (side.sign * width),
                severity: min(1, into / 1.2) * (0.3 + 0.7 * headOn),
                angle: angle,
                impactSpeed: into
            ))
            car.strikeCooldown = 10
        }
    }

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
        let placement = track.placement(of: car.position, near: car.sampleIndex)
        let count = track.samples.count
        let power = configuration.power(damage: car.damage)
        // A damaged ship plans on the engine it has, or it takes corners it
        // can no longer hold and wrecks itself further.
        let thrust = configuration.thrustAcceleration * power
        let terminal = configuration.cruiseSpeed * power + thrust / configuration.dragRate
        // Flat out from a pace a little over one: nothing but drag holds a
        // ship back on a straight, so a pace ship that lifts short of
        // terminal is just slow.
        let topSpeed = min(configuration.paceTopSpeed * pace, terminal)
        // Cornering is rate-limited, not force-limited: the path swings after
        // the nose at up to `driftGrip * driftRate`, plus what a sideways burn
        // adds, with no v-squared anywhere. The old square-root law braked
        // to 1.1 for bends the ship could hold at 1.9.
        let turnRate = configuration.driftGrip * configuration.driftRate * power
        let margin = turnShare * pace
        let shedding = max(0.1, configuration.retroAcceleration * power)

        // How fast it may go here: for every bend ahead, the speed it could
        // hold there plus what it could shed on the way.
        var wanted = topSpeed
        var index = placement.sampleIndex
        var ahead = 0.0
        while ahead < brakingHorizon {
            let bend = abs(track.curvature[index])
            if bend > 1e-6 {
                let corner = min(topSpeed, (margin * turnRate + ((margin * turnRate) * (margin * turnRate) + 4 * bend * margin * thrust).squareRoot()) / (2 * bend))
                wanted = min(wanted, (corner * corner + 2 * shedding * ahead).squareRoot())
            }
            ahead += track.segmentLength[index]
            index = (index + 1) % count
        }
        wanted = max(wanted, topSpeed * 0.25)

        // Aim down the road, but not so far that the chord across the
        // sharpest bend ahead cuts more than a third of the narrowest lane.
        var lookahead = 0.10 + 0.28 * (wanted / max(topSpeed, 1e-6))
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
        let targetSample = track.samples[targetIndex]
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
        let apex = min(apexMost, max(0, (pace - 0.85) * 1.2))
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
        for block in track.blocks where track.sameLevel(car.sampleIndex, block.sampleIndex) {
            var gap = track.samples[block.sampleIndex].arcLength - here
            gap -= track.totalLength * (gap / track.totalLength).rounded(.down)
            if gap > track.totalLength / 2 { gap -= track.totalLength }
            guard gap < block.reach + islandLookahead, gap > -block.reach else { continue }
            let clear = block.radius + configuration.shipRadius + islandMargin
            let low = block.offset - clear
            let high = block.offset + clear
            guard aim > low, aim < high else { continue }
            aim = room - high >= low + room ? high : low
        }
        aim = max(-room, min(room, aim))
        let target = targetSample.point + targetSample.normal * aim

        var toward = target - car.position
        let reach = simd_length(toward)
        toward = reach > 1e-9 ? toward / reach : placement.tangent
        let nose = SIMD2(cos(car.heading), sin(car.heading))
        // Under the speed it wants, ask for more than that. Asking for
        // exactly `wanted` leaves only the sideways correction in the burn as
        // the ship gets there, so the nose swung across the road and the
        // thrust went into it.
        let flat = wanted >= terminal * 0.999
        let speed = simd_length(car.velocity)
        var burn = (toward * (flat || speed < wanted ? wanted * underAsk : wanted) - car.velocity) * velocityGain
        if simd_length(burn) < 1e-9 { burn = nose }

        let wantHeading = atan2(burn.y, burn.x)
        var headingError = wantHeading - car.heading
        headingError = atan2(sin(headingError), cos(headingError))
        let perTick = configuration.torqueRate * power * configuration.stepDuration
        let torque = max(-1, min(1, headingError / max(perTick, 1e-9)))

        // Burn whenever it is under the speed it wants. The deadband alone
        // cut the engine ~0.29 short of `wanted`, so a pace ship never
        // reached its own top speed.
        let push = simd_dot(nose, burn)
        let lit = abs(headingError) < 1.0 && (push > thrust * thrustDeadband || speed < wanted * 0.98 || flat)
        // Retro pushes back along the nose, so it only brakes a ship whose
        // nose is still down its path.
        let retro = !lit
            && speed > wanted * 1.1
            && simd_dot(nose, car.velocity) > 0

        return PlayerInput(tick: tick, torque: torque, thrust: lit, fire: false, tractor: retro)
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

// MARK: - One ship alone

public extension TrackEngine {
    /// One tick for one ship flown by hand, on its own: the same flight and
    /// rail step the host runs for that car -- steering, burn, drag, drift,
    /// the clamp onto the rail and the reflection off it, kickers, berms --
    /// with nothing shared touched. The dent and the wear the tick would
    /// leave come back in the result for the caller to press into its own
    /// copy of the track; no flag is taken, that is the host's to say. A
    /// guest predicting its own ship (`ShipPredictor`) flies it through
    /// here, so it obeys the host's rules to the last bit until the host's
    /// word arrives.
    ///
    /// Other ships are not here: a knock from one of them reaches the guest
    /// in the host's snapshot and is folded in by reconciliation.
    internal static func stepShip(
        _ ship: CarState,
        control: PlayerInput,
        track: TrackGeometry,
        configuration: TrackConfiguration,
        deformation: RailDeformation,
        rutMap: TrackRutMap,
        phase: RacePhase
    ) -> SettledShip {
        var arms = ShipArms()
        return stepShip(ship, control: control, track: track, configuration: configuration,
                        deformation: deformation, rutMap: rutMap, phase: phase,
                        arms: &arms, weaponsCold: true, field: [])
    }

    /// One ship's own weapons, as the host keeps them for its car: the
    /// trigger and the rope it has out.
    struct ShipArms: Equatable, Sendable {
        var trigger = Trigger()
        var rope: Rope?
    }

    /// The same tick with the ship's own weapons in it, in the host's order:
    /// flight, then the trigger (recoil, a cast), then the rope's haul, then
    /// the rails. `field` is every ship as last heard, by car, with this one
    /// as car zero; a cast catches one of them and a rope on one hauls
    /// towards where it was. A bolt that leaves is the host's to fly; only
    /// its kick on the shooter is here.
    internal static func stepShip(
        _ ship: CarState,
        control: PlayerInput,
        track: TrackGeometry,
        configuration: TrackConfiguration,
        deformation: RailDeformation,
        rutMap: TrackRutMap,
        phase: RacePhase,
        arms: inout ShipArms,
        weaponsCold: Bool,
        field: [CarState]
    ) -> SettledShip {
        // On the grid nothing moves; the host's step does not integrate either.
        guard phase != .countdown else { return SettledShip(car: ship) }
        var flown = ship
        if !ship.wrecked {
            let grip = wallGrip(ship, track: track, configuration: configuration, deformation: deformation)
            flown = fly(ship, control: control, configuration: configuration, wallGrip: grip)
        }
        var events: [TrackEvent] = []
        let pull = pullTrigger(&flown, trigger: &arms.trigger, control: control, roped: arms.rope != nil,
                               weaponsCold: weaponsCold, configuration: configuration)
        switch pull {
        case .none:
            break
        case .release:
            if let rope = arms.rope { events.append(.ropeSnapped(car: 0, target: rope.target)) }
            arms.rope = nil
        case let .bolt(muzzle, _):
            events.append(.boltFired(car: 0, position: muzzle))
        case let .rope(muzzle, fresh, walls):
            var cars = field.isEmpty ? [flown] : field
            cars[0] = flown
            let cast = castRope(from: 0, charge: 1, cars: cars, deformation: deformation,
                                track: track, configuration: configuration)
            let caught = beamCatch(cast, walls: walls)
            if let target = caught {
                arms.rope = Rope(owner: 0, target: target, ticksLeft: ropeTicks(configuration, target: target))
                if case .wall = target { arms.trigger.wallSpent = true }
            }
            if fresh || caught != nil {
                events.append(.ropeCast(car: 0, target: caught, from: muzzle, to: cast.end))
            }
        }
        if var rope = arms.rope {
            rope.ticksLeft -= 1
            let active = rope.ticksLeft > 0 && flown.finishSeconds == nil && !flown.wrecked
            var target: CarState?
            if case let .car(index) = rope.target, index > 0, field.indices.contains(index) { target = field[index] }
            if let haul = ropeHaul(owner: flown, rope: rope, target: target, active: active,
                                   track: track, configuration: configuration, deformation: deformation) {
                flown.velocity += haul
                arms.rope = rope
            } else {
                events.append(.ropeSnapped(car: 0, target: rope.target))
                arms.rope = nil
            }
        }
        guard !ship.wrecked else { return SettledShip(car: flown, events: events) }
        var settled = settle(
            flown,
            index: 0,
            track: track,
            configuration: configuration,
            deformation: deformation,
            rutMap: rutMap,
            phase: phase,
            // A guest never takes the flag on its own say-so.
            lapsToWin: .max,
            elapsed: 0
        )
        settled.events = events + settled.events
        return settled
    }
}
