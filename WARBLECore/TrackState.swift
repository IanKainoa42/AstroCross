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
    /// Seconds since this hull last took damage, for self-repair
    /// (`TrackConfiguration.selfRepairRate`). Not on the wire: a guest's
    /// copy restarts at zero on every snapshot and the host's repairs ride
    /// the damage it does send.
    public var calmSeconds = 0.0
    /// Seconds on the gas without getting anywhere, and where that began.
    /// Not on the wire: the host frees a stuck guest.
    public var stuckSeconds = 0.0
    public var stuckFrom = SIMD2<Double>(0, 0)
    /// Thrust pressure, 0...1: builds while the engine is off and is spent
    /// as extra push on the next burn (`TrackConfiguration.thrustPressure`).
    /// Not on the wire; solo only.
    public var pressure = 0.0
    /// `damage` as the last tick left it, so the next tick can tell a hit
    /// from a repair.
    public var damageSeen = 0.0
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
    /// Ready to earn a counter-turn burst: armed on a forward-facing line,
    /// spent after a 180° deliberate turn.
    public var counterBurnArmed = false
    /// Accumulated deliberate nose rotation since a forward-facing turn-in.
    public var counterTurnRadians = 0.0
    /// Seconds left in the turn-in burst.
    public var counterTurnBoostSeconds = 0.0
    /// A finished flip is held, not fired: the burst waits here until the
    /// pilot's next fresh press of the gas (wire v56, Ian 2026-11-08: it
    /// fired "at a time that I don't choose").
    public var counterBurnHeld = false
    /// Seconds the pilot has no steering left: a bolt hit, a whiplash, or
    /// an engine zapped dead. The hull shakes, and a crash comes sooner.
    public var stunSeconds = 0.0
    /// Seconds left of a bolt's tumble (Ian 2026-12-23). While it runs the
    /// hull keeps rolling, the roll drags speed off, and steering stays
    /// lost. On the wire in tenths of a second (wire 96), so a guest's
    /// prediction keeps the roll after each snapshot.
    public var boltTumbleSeconds = 0.0
    /// Bolts left this race (Ian 2026-12-20: five bolts and five lassos a
    /// race, so weapons are precious). Spent by each bolt fired or zap, never
    /// refilled by a wreck; back to `raceAmmo` only when the race is built.
    public var boltAmmo = CarState.raceAmmo
    /// Lasso casts left this race; spent once when the beam switches on.
    public var lassoAmmo = CarState.raceAmmo
    /// The targeting laser this ship has on, for every board to draw (Ian
    /// 2026-12-27: "at least there's a warning before they shoot you"):
    /// 0 none, 1 the bolt's, 2 the tractor beam's. Rides f[17] with the tilt.
    public var aim = 0
    /// Where this ship's bolt and beam leave the hull, from its workbench
    /// mounts: 1 the left wing, -1 the right, 0 the nose. Not on the wire;
    /// online every ship fires from the nose.
    public var gunSide = 0.0
    /// Over an open edge and gone: the velocity this ship drifts off into
    /// the void at, for good, and how long it has been falling. It is out
    /// of the race like a wreck, but nothing blew up. Not on the wire.
    /// How far back this ship is running, 0 (leading) to 1 (last), in
    /// fifteenths: the host's word each tick, on the wire (format 101), so a
    /// guest flies the same handicap.
    public var trail = 0.0
    public var adrift: SIMD2<Double>?
    public var voidSeconds = 0.0
    public var lassoSide = 0.0
    /// Fuel left, 1 full to 0 empty. Only matters with `limitedFuel` on.
    public var fuel = 1.0
    /// Grind balance on a rounded coping or spine rail (on the wire in f[17-18]).
    public var grind = TrackGrind.State()
    /// Past the berm lip, ballistic return on the same face (2D shadow height).
    public var bermAirborne: BermAirborne?
    /// Launched vertically off a 3D Supercross mound lip (height above base road).
    public var jumpAir: JumpAirborne?
    /// Brief local landing feedback tag (DOUBLE / TRIPLE / QUAD / CASED). Not on the wire.
    public var jumpCallout: JumpCallout?
    /// Seconds left in which the speed a landing gave back is not soaked.
    /// On the wire in f[19], which a ship in the air uses for its climb.
    public var landingSeconds = 0.0
    /// While between a fork's split and join, 0 = main loop, 1 = alternate path.
    public var forkBranch = 0
    /// Last tick's steer input, for grind balance (set from pads each tick).
    public var steerInput = 0.0
    /// Signed snow/carve edge built up under the hull (-1...1) while held
    /// across its direction of travel. Positive when nose is left of travel.
    public var carveEdge = 0.0
    /// Active sequential gear (0 = direct drive, 1...4 = manual gears).
    public var gear = 0
    /// Engine over-rev heat (0...1): builds when burning past redline in
    /// gears 1...3; cools rapidly once upshifted or off the gas.
    public var engineHeat = 0.0
    /// True after over-revving blows the engine: thrust stays cut and hull
    /// takes escalating damage until the pilot shifts all the way down to 1st.
    public var engineStalled = false
    /// How long the engine has been stalled (drives escalating stall damage).
    public var engineStallSeconds = 0.0
    /// How the current gear has been run, for grading the next upshift.
    public var shift = ShiftState()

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

    /// Bolts and lassos each ship starts a race with.
    public static let raceAmmo = 5
    public var speed: Double { simd_length(velocity) }
}

public struct TrackState: Equatable, Sendable {
    public var tick: UInt64 = 0
    /// Index zero is the pilot.
    public var cars: [CarState]
    public var phase: RacePhase = .countdown
    public var elapsed = 0.0
    /// The race clock against real time: 0.7 flies the field at 70%, and
    /// a sprint straight runs it back up to full. Every tick is still `stepDuration` of
    /// game time; this only says how many of them go by a real second.
    public var timeScale = 1.0
    /// Real seconds the slow clock has added over `tick * stepDuration`,
    /// summed tick by tick. Zero while the clock runs at 1.
    public var slowSeconds = 0.0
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

    /// Real seconds since the grid formed, on the host's clock: what a
    /// guest's smoothing keys its snapshots by.
    public func realSeconds(stepDuration: Double) -> Double {
        Double(tick) * stepDuration + slowSeconds
    }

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
    public var forkBranch: Int
    public var ticksLeft: Int

    public init(owner: Int, position: SIMD2<Double>, velocity: SIMD2<Double>, sampleIndex: Int,
                forkBranch: Int = 0, ticksLeft: Int) {
        self.owner = owner
        self.position = position
        self.velocity = velocity
        self.sampleIndex = sampleIndex
        self.forkBranch = forkBranch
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
    /// A jump-started or zapped engine caught again.
    case relit(car: Int)
    /// A ship on the end of a beam fought back: `car` broke `holder`'s hold.
    /// A zap (the bolt pad) floods the holder's engine; a sling (the beam
    /// pad) flings `car` along its own nose. `from` is `car`, `to` the holder.
    case countered(car: Int, holder: Int, zap: Bool, from: SIMD2<Double>, to: SIMD2<Double>)

    /// Laps, the flag, wrecks and launches must arrive; scrapes and glances
    /// can drop — they are only sparks on someone else's ship.
    public var needsReliability: Bool {
        switch self {
        case .lapCompleted, .carFinished, .carWrecked, .raceFinished,
             .launch, .relit, .boltHit, .ropeSnapped, .countered:
            true
        case .railStrike, .shipContact, .impact, .boltFired, .ropeCast:
            false
        }
    }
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
    /// Extra acceleration at full speed before the forward thrust taper.
    /// A zero gain is a constant burn. Nil selects classic flight.
    public var glideThrustGain: Double?
    public var glideEnabled: Bool { glideThrustGain != nil }
    static let classicThrust = 2.75
    public var thrustAcceleration = TrackConfiguration.classicThrust

    /// Available thrust before gear, damage and the forward speed limit.
    /// Terrain follows this curve even when the pilot lifts.
    func availableThrust(at speed: Double) -> Double {
        guard let gain = glideThrustGain else { return thrustAcceleration }
        return thrustAcceleration + gain * min(1, speed / terminalSpeed)
    }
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
    /// A needle, not a slug (0.025 → 0.006, 10-29): a hit has to land on
    /// the hull itself, swept along the bolt's whole tick so it never hops a ship.
    public var boltRadius = 0.006
    public var boltSeconds = 0.45
    /// Radians per second a square-on bolt leaves its target spinning at.
    /// It bleeds off at `spinDecay`, so the nose ends about
    /// `boltSpin / spinDecay` radians off line.
    public var boltSpin = 20.0
    /// Bolt hit retune (Ian 2026-12-20: "more spin, less shove"). Share of
    /// the bolt's momentum handed to the struck ship as linear knockback.
    public var boltHitShove = 0.35
    /// Multiplier on the spin a bolt hit imparts. 3.75, not 3 (Ian
    /// 2026-12-22: "the bolts to roll and tumble the victim a lil more"):
    /// a quarter more spin on every bolt hit, shove unchanged.
    public var boltHitSpinScale = 3.75
    /// Bolt tumble (Ian 2026-12-23: "roll and be more realistic and
    /// critical. most people brush off a shot with hardly any time
    /// penalty"). A hit sets the hull tumbling for this long: steering is
    /// lost for all of it, the spin bleeds off at `boltTumbleDecay`
    /// instead of `spinDecay` so the roll carries on, and the rolling hull
    /// scrubs speed at `boltTumbleScrub` a second while it spins fast.
    public var boltTumbleSeconds = 1.4
    public var boltTumbleDecay = 1.8
    public var boltTumbleScrub = 0.4
    /// Spin (rad/s) at which the tumble scrub reaches full strength.
    public var boltTumbleFullSpin = 12.0
    /// Steering lost to a bolt hit, so the spin it left plays out.
    public var boltStunSeconds = 0.6
    /// Radians per second of shake while stunned.
    public var stunWobble = 5.0
    /// Crash Out limits scale by this for a stunned ship.
    public var stunCrashScale = 0.6
    /// A bolt met nose to nose (within 25° of the target's nose) by a ship
    /// flying at least `boltKillApproach` into it is a kill shot.
    public var boltKillCosine = 0.906
    public var boltKillApproach = 0.8
    public var spinDecay = 6.0
    /// Speed a ship gives up to switch the tractor beam on, catch or not.
    public var ropeRecoil = 0.15
    public var ropeRange = 2.2
    /// How far off the nose line a hull's middle may be and still be
    /// caught close in, as a share of its radius. Further out the beam's
    /// cone (`beamHalfAngle`) takes over.
    /// 0.75, down from 1.2 (2026-12-02): a thread, not a tube. A full hull
    /// off the line misses; the beam sweeps while held, so a tap never had
    /// to be this wide.
    public var ropeCatch = 0.75
    /// Half-angle of the tractor beam's cone, in radians: 4 degrees,
    /// down from 6 (Ian, 2026-12-02: thinner). Narrower than AstroSpike's 23.
    public var beamHalfAngle = 4.0 * Double.pi / 180
    /// Kept for existing tuning snapshots; tap casts now use full reach.
    public var ropeChargeSeconds = 0.35
    /// A rail grab, and how long a bot holds a wall whip. One press, then
    /// it lets go: the wall pulls harder than the engine.
    public var ropeSeconds = 1.25
    /// A ship hold. The pad used to keep it forever; it now breaks on its
    /// own (Ian, 2026-12-02: don't cling).
    public var shipRopeSeconds = 0.75
    /// Letting go of a ship before this, measured from the catch, just
    /// drops the line. After it the line is loaded: releasing whips the
    /// holder, and riding the hold to `shipRopeSeconds` is the hard end
    /// of that same whip.
    public var ropeSafeSeconds = 0.34
    /// What a loaded release does to the holder, slack to the cap. The
    /// ship on the other end is left alone.
    /// The lasso as a pass (Ian 2026-12-28): let a held ship go inside the
    /// last `ropeSlingWindow` seconds of the safe time and the line slings
    /// the holder at it by this much. 0 is off.
    public var ropeSling = 0.0
    public var ropeSlingWindow = 0.14
    /// Blocking pays (Ian 2026-12-28): a bolt up the tail of a ship that is
    /// burning lands with only this share of its shove, spin, stun and
    /// damage. 1 is off.
    public var tailGuard = 1.0
    public var ropeSnapSpin = 11.0
    public var ropeSnapYank = 0.4
    public var ropeSnapStun = 0.4
    public var ropeSnapDamage = 0.07
    /// Acceleration along a holding rope: the target's loss is the owner's
    /// gain, tick for tick.
    public var ropePull = 1.6
    /// A wall anchor gives the owner this many times `ropePull`: nothing on
    /// the other end gives, so it whips a ship round a corner.
    public var ropeWallPull = 2.0
    /// A ship caught by a beam can fight back with a fresh press. The beam
    /// pad slings it: the hold snaps and the ship is kicked this much along
    /// its own nose, so the pilot aims the whip (Ian, 2026-11-02).
    public var slingKick = 0.9
    /// What a sling's snap does to the holder, slack to bar-tight: the line
    /// whips its nose round and yanks the hull toward the ship that cut it.
    public var whipSpin = 10.0
    public var whipTightSpin = 14.0
    public var whipYank = 0.6
    public var whipStunSeconds = 0.8
    /// The bolt pad zaps down the line instead: the hold snaps and the
    /// holder's engine floods -- no burn for at least `zapStallSeconds`,
    /// then `relightPumps` pumps, or on its own after `zapRelightSeconds`.
    public var zapStallSeconds = 1.0
    public var zapRelightSeconds = 2.5
    /// Acceleration on a gravity slope painted at 100%, the way it tips.
    /// About half a full burn: a pilot can fight it, but not for free.
    /// Painted up to `slopeMaxDepth` (300%) it outpulls the gas, and pins
    /// ships to a rail.
    public var slopePull = 1.4
    /// A hairpin's outside hill at its top, the outer rail, as a share of
    /// `slopePull`: 6.5 × 1.4 ≈ 9, more than a full burn (2.75) plus what
    /// the bowl itself asks to hold a ship at terminal on its outer edge
    /// (v²/r ≈ 4), so the outer wall can't be reached under power (Ian,
    /// 2026-10-29: "if you try to hit the wall... it would just push you").
    public var hairpinHillPull = 6.5
    /// How fast the hill soaks up a ship's climb toward the outer rail, per
    /// second at the top. Only the climb: the push back down is kept, but a
    /// spring with no loss would sling ships into the dividing wall. 12
    /// keeps a 2.4 kicker-overspeed ship aimed square at the rail under 90%
    /// of the way up (pinned by `outsideHillPushesIn`).
    public var hairpinHillDamp = 12.0
    /// Share of the speed the hairpin hill soaks that it hands back along
    /// the road: 1 is a lossless quarter pipe, 0 the old dead wall. 0.85,
    /// not 1: at 1 a 2.4 ship aimed square at the outer rail rides all the
    /// way up it (`outsideHillPushesIn`).
    public var hairpinHillReturn = 0.85
    /// A bank turn's shove toward the inside at its top, the outer rail, as
    /// a share of `slopePull`: under the hill's, so the outer wall can still
    /// be reached flat out, but the hull is carried down toward the exit.
    public var bankTurnPull = 5.0
    /// How hard a bank turn spins the nose up the slope, radians per second
    /// squared at the top with the nose square across it (`spinDecay`
    /// bleeds it off): the nose swings out while the hull goes in.
    public var bankTurnSpin = 6.0
    /// Seconds both weapon pads stay dead after a bolt or a cast. 0.65,
    /// not 0.5 (Ian, 2026-10-07: "a little longer"); a solo slider.
    public var refireSeconds = 0.58
    /// A weapon's first tap only switches on its targeting laser. The second
    /// tap fires, once the laser has shown this long; it goes dark by itself
    /// after `aimHoldSeconds`.
    public var aimWarnSeconds = 0.3
    /// Off in a bare configuration (one press fires, as before sim 136); on
    /// from every tuning snapshot, so every race flies it.
    public var aimLaser = false
    /// The handicap (Ian 2026-12-28: "last place got a little bit stronger
    /// weapons ... a constant handicap"): how much harder last place's bolt
    /// lands than the leader's, scaled evenly by place between them.
    /// How much of a push from behind a stunned ship refuses (1 = all of it).
    public var stunAnchor = 0.0
    public var trailBoost = 0.0
    /// The same handicap as speed: last place's extra thrust and top speed.
    public var trailSpeed = 0.0
    public var aimHoldSeconds = 4.0
    /// How far a ship-to-ship hurt tilts onto the ship that drove into the
    /// other (`TrackEngine.rammerShares`): a pure rear-ender takes 1.75× and
    /// the ship it hit 0.25×. Discourages punting through the field.
    public var rammerPenalty = 0.75
    /// Where an undamaged ship at full burn settles. Below `cruiseSpeed`
    /// nothing slows a ship at all; above it drag grows with the excess.
    public var terminalSpeed = 1.75
    public var dragRate = 5.0
    /// Collision radius. Race setups set it from the Ship size dial
    /// (`TrackTuningSnapshot.shipScale` x `unitShipRadius`), and the renderer
    /// draws every hull exactly this big, so what you see is what collides.
    public var shipRadius = TrackConfiguration.unitShipRadius
    /// The collision radius at Ship size 1.0.
    public static let unitShipRadius = 0.048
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
    /// Acceleration along the nose during a counter-turn burst.
    /// A short, hard shove (wire v54, Ian 2026-11-06: a burst, not a long
    /// soft impulse): the same 1.35 of speed the old 0.45 x 3 s gave, in 0.5 s.
    public var counterBurnKick = 1.2
    /// Duration of the automatic drive burst after a 180°+ turn-in.
    public var counterTurnBoostDuration = 0.9
    /// Nose rotation that charges a burst: 180° (270° from 2026-11-09 until
    /// Ian 2026-12-21: "you have to turn way too much").
    public var counterTurnRadians = Double.pi
    /// How fast an unfinished flip's wind-up fades once the pilot stops
    /// steering (time constant, seconds). 0.5 s: a pause of a second keeps
    /// ~14% of it.
    public var counterTurnLeakSeconds = 0.5
    /// Seconds the burst takes to build from its opening nudge to full push.
    public var counterBurnRamp = 0.3
    /// Retained for compatibility with older tuning; counter-turns use a
    /// 180° accumulated steering threshold.
    public var counterBurnCosine = -0.5
    /// Below this the ship is not really travelling anywhere to counter.
    public var counterBurnMinSpeed = 0.8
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
    /// Impact soak (since sim 99): of the speed a hit drives into a rail, a
    /// jump face or a landing rail, this share at most is soaked instead of
    /// bounced back (or, off a jump face, thrown back across). It rises
    /// smoothly from nothing at impactSoft into the wall to all of it at
    /// impactHard, and with how square the hit is; the speed along the wall
    /// is never touched, so a smooth landing keeps everything. Race Tuning
    /// "Impact soak", "Soft impact", "Hard impact".
    public var impactSoak = 0.6
    public var impactSoft = 0.6
    public var impactHard = 3.0
    public var kickerLaunch = 0.25
    public var kickerDrive = 0.08
    public var bermGrab = 1.0
    public var bermDrive = 0.12
    public var bermHold = 0.1
    /// Outward shove when a berm is stuffed into, scaled by squish.
    public var bermSpring = 1.35
    /// A berm is a cushion, not a wall (wire v79, Ian 2026-12-03: "more
    /// padded and supportive... more marshmallowy"). Over the last
    /// `bermCushionDepth` before the rail (about 1.5 hulls) it catches the
    /// ship's speed into the rail at up to `bermCushionRate` a second,
    /// harder the deeper it sinks, and hands a glance's share of it on along
    /// the road. A berm acts before contact, and what still reaches the rail
    /// strikes softer: less hull, a smaller Crash Out score. Not in
    /// hairpins, whose outside is a hill.
    public var bermCushionDepth = 0.072
    public var bermCushionRate = 15.0
    /// An outside berm is a bowl (Ian 2026-12-07: "like big slabs... a big
    /// wave with not much friction"). Over the last `bermBowlWidth` of the
    /// half width before the rail its face rises, and a smooth pull back
    /// down the face grows with how high up it a ship rides. Climbing trades
    /// speed for height and dropping back hands it all back: no scrub, no
    /// stop, no bounce. `bermBowlSlope` 1 lets a ship coming square at the
    /// face at terminal speed just about reach the lip; each painted berm
    /// scales it (`BermStretch.slope`) and may set its own width
    /// (`BermStretch.bowl`). 0 turns the bowl off: the old cushioned rail.
    public var bermBowlSlope = 3.0
    /// Share of the half road the face reaches in from the rail (since sim
    /// 98 up to bermBowlWidthMax, past the centreline; Race Tuning shows
    /// half of it, so the old 100% reads 50%).
    public var bermBowlWidth = 1.0
    /// Widest bermBowlWidth: the face may reach right across the road.
    public static let bermBowlWidthMax = 2.0
    /// The depth (share of the half road) the lip's push is sized on: a
    /// face this wide takes the old climb; wider takes proportionally more.
    public static let bermBowlStockWidth = 0.7
    /// Fastest (rad/s, at the lip) the bowl carries a ship's nose round
    /// with the travel it bends; a pilot's steer is faster.
    public var bermBowlNoseCarry = 3.0
    /// A ship that still tops the lip is caught dead (no bounce), and this
    /// share of the speed it drove into the lip goes on along the berm.
    public var bermBowlLipCarry = 0.6
    /// How the bowl's face steepens toward the rail (Ian 2026-12-12: "it
    /// should be more exponential"). The push back down the face grows as
    /// height^curve: 1 is the old even parabola, 3 is gentle low on the face
    /// and a wall of push near the lip. The work of the whole climb stays
    /// `bermBowlSlope`, so a higher curve moves the same work up toward the
    /// rail: the low line is easier, the lip is much harder.
    public var bermBowlCurve = 3.0
    /// The speed a bowl is built for. Ships race at 4-5 (a full burn runs far
    /// past terminal speed) but the bowl used to be sized off terminal speed
    /// (0.5), so the autopilot topped the lip on every track. The climb's work
    /// is slope x this^2, so a ship coming square at the face needs about
    /// sqrt(2 x slope) x this to top it, before squish soaks any of it.
    public var bermBowlSpeed = 1.2
    /// Squish (Ian 2026-12-12: "there's no squish to it"). The top of every
    /// bowl is soft: loading into it soaks the speed heading for the rail
    /// (the hull visibly sinks in), and coming back off it springs the ship
    /// back down the face. 0 is a hard face. Flat berms (Slope 0) keep their
    /// own per-berm squish: a spring off the rail.
    public var bermSquish = 0.8
    /// Share of the face, from the lip down, that is soft.
    public var bermSquishZone = 0.45
    /// How fast (1/s, full squish at the lip) loading soaks speed toward the rail.
    public var bermSquishSoak = 14.0
    /// The release: extra push back down the face, as a share of the lip's pull.
    /// 0 since build 160: build 159's 0.6 flung a ship back across the road
    /// off every outside berm (Ian 2026-12-14: "the turns... are real weird").
    public var bermSquishKick = 0.0
    /// Drop soak (1/s at the lip, scaled by height): travel coming back
    /// down the bowl's face loses this share of its drop a second. It never
    /// turns the drop along the berm: build 160 did (30, speed kept), and
    /// every tick high on the face handed the bowl's push to the ship as
    /// forward speed, up to +2.8 out of one coasting berm and a different
    /// amount every berm. 20 since sim 98, and only on corner berms (a
    /// rhythm pocket keeps build 160's carve, bermPocketCarve).
    /// Race Tuning "Berm drop soak".
    public var bermBowlCarve = 20.0
    /// Rebound: the share of the bowl's push a ship already heading back
    /// down the face still gets. 1 hands back every bit of the climb and
    /// more: a ship carried to the top by a rail, or onto a berm as it ramps
    /// in, never paid the climb, and the drop launched it (1.35 -> 3.2 in a
    /// third of a second on build 159). 0.5 since build 160. Rhythm pockets
    /// use bermPocketReturn. Race Tuning
    /// "Berm rebound".
    public var bermBowlReturn = 0.5
    /// A rhythm pocket's berm hands back this share of the climb on the way
    /// down instead of bermBowlReturn. 0.5 is build 160's pocket; build 159
    /// handed back all of it (takeoffs about 9% faster, but most ships left
    /// the face before the lip and missed the throw). Race Tuning "Jump
    /// pocket rebound".
    public var bermPocketReturn = 0.5
    /// Berm pump (since sim 98): on the way down a corner's face this share
    /// of the work it hands back goes along the road, paid per bit of
    /// height lost, so a berm ridden well gives a little speed and never
    /// more than pump x rebound of the climb. Race Tuning "Berm pump".
    public var bermPump = 0.25
    /// How far either way along the lap from a rhythm pocket's pin its berm
    /// counts as the pocket.
    public static let bermPocketReach = 0.8
    /// A rhythm pocket's carve (1/s at the lip): build 160's, kept there
    /// only, so a ship riding a pocket stays on it to the lip.
    public static let bermPocketCarve = 30.0
    /// The inside (cyan) berm is a rut (Ian 2026-12-07: "ruts that you can
    /// just pin... you still should be able to pop out"). A ship sinks into
    /// its groove from any angle and settles onto the line without losing
    /// any speed: what it had across the rut turns into speed along it.
    /// `insideBermHold` is the groove's spring rate (1/s, how firmly it is
    /// held), `insideBermSteer` how fast it lines the nose up with the rut
    /// (1/s), `insideBermDrive` the share of thrust it adds on the line.
    /// Pointing the nose out of the groove, or moving out of it fast
    /// enough, pops the ship out clean.
    public var insideBermDrive = 0.12
    public var insideBermHold = 7.0
    public var insideBermSteer = 2.5
    /// Damping ratio of the rut's settle: under 1 is a soft sink with no
    /// sway back across.
    public var insideBermDamping = 0.9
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
    /// How much hull a bunker tooth costs against a nose-first rail hit at
    /// the same speed (0: teeth are plain rail, and notch the berm facing
    /// them, as before sim 138).
    public var toothBite = 0.0
    /// Edge bumpers off: a bare edge lets a ship go over, and it is out
    /// (`TrackEngine.edgeIsOpen`). Off in a bare configuration and online.
    public var openEdges = false
    /// How strongly an open edge's rim resists (1 = b220's strip, 0 = none).
    public var edgeRim = 0.0
    /// The hull's hitbox against other ships and bolts, in ship radii: how
    /// far it reaches fore and aft, and how thick it is. 1 and 1 is a circle.
    /// A ship on the gas that has gone nowhere for this long is set free
    /// (`TrackEngine.unstick`). 0 turns it off.
    public var unstickSeconds = 0.0
    public var hullLength = 1.0
    public var hullWidth = 1.0
    /// The same for two ships touching: the average drawn hull, about half as
    /// thick as `hullWidth` (Ian 2026-12-30: "close to form ... right now it's
    /// too big and you can't squeeze"). Nil: `hullLength` and `hullWidth`.
    public var bumpLength: Double?
    public var bumpWidth: Double?
    /// Thrust pressure (Ian 2026-12-28: "a very, very tiny amount that you
    /// can store up"): the extra share of thrust a full charge gives. A
    /// charge takes `pressureFillSeconds` off the gas and lasts
    /// `pressureSpendSeconds` on it. 0 is off (bare configuration, online).
    public var thrustPressure = 0.0
    public static let pressureFillSeconds = 1.0, pressureSpendSeconds = 0.5
    public var bendPerHit = 0.03
    /// Arc length a dent spreads over either side of the strike. 0.12 (two
    /// and a half hulls) read as sharp little nicks; a dent is now a wider,
    /// rounder bowl (Ian, 2026-10-17). Not wider still: a guest riding a
    /// rail a bot dented a round trip ago corrects by the dent's width
    /// (0.28 fails `thePredictedShipIsWhereTheHostPutsIt` at a 20-tick lag).
    public var bendRadius = 0.24
    public var bendCap = TrackGeometry.bendCap
    public var damagePerHit = 0.25
    /// Hull repair (Ian 2026-12-14: "ways to regenerate health", "every race
    /// should regenerate some health"). All of it is a share of full hull
    /// (1 = a whole hull), and every default here is zero (off); Race
    /// Tuning's defaults turn it on.
    ///
    /// Restored at the start of every race a hull carries wear into.
    public var repairPerRace = 0.0
    /// A hull never starts a race with less health than this: a ship worn
    /// to the last few percent used to blow up on the first touch after the
    /// lights went green.
    public var startHealthFloor = 0.0
    /// Restored each time the ship completes a lap (the start line is the pit).
    public var lapRepair = 0.0
    /// Restored per second once the hull has gone `selfRepairDelay` seconds
    /// without taking damage.
    public var selfRepairRate = 0.0
    public var selfRepairDelay = 4.0
    /// Experimental fuel rules (Ian 2026-12-20). All off by default.
    /// A per-race fuel tank: thrusting burns `fuelBurnRate` a second, and an
    /// empty tank cuts the engine until fuel is back.
    public var limitedFuel = false
    /// With limited fuel: coasting off the gas while moving refills `fuelCoastRegen` a second.
    public var fuelCoastRegen = false
    /// With limited fuel: each lap finished at the start line adds `fuelLapTopUp`.
    public var fuelLapTopUp = false
    /// Share of a full tank burned per second of thrust: ~22 s of nonstop burn.
    public var fuelBurnRate = 0.045
    /// Share of a full tank regained per second of coasting.
    public var fuelCoastRegenRate = 0.028
    /// Share of a full tank added at each lap.
    public var fuelLapTopUpAmount = 0.10
    public var powerAtWreck = 0.5
    /// Damage barely slows the steering (it read as slow and heavy, Ian
    /// 2026-11-05): a wrecked-to-be hull still turns at this share. It
    /// wobbles instead: the nose weaves `damageWobble` rad/s at full damage,
    /// `damageWobbleHz` times a second, and thrust (`powerAtWreck`) fades.
    public var steerAtWreck = 0.9
    public var damageWobble = 2.2
    public var damageWobbleHz = 1.4
    /// Grand Prix with hull wear carried round to round (Ian 2026-11-05):
    /// a worn hull is lighter, not heavier — a touch faster and looser on
    /// the road, so it races on but is likelier to wreck. Set from
    /// `races > 1`, which rides the host's race tuning, so guests match.
    public var damageLightens = false
    /// Extra thrust and top speed at full damage when `damageLightens`.
    public var damageLift = 0.08
    /// Drift grip lost at full damage when `damageLightens`.
    public var damageGripLoss = 0.4
    public var driftGrip = 0.40
    /// How fast the snowboard-style carve edge packs under a sideways hull
    /// (per second at full 90-degree angle). 0 keeps it feathery with no buildup.
    public var carveEdgeBuild = TrackTuningSnapshot.defaultCarveEdgeBuild
    /// How hard a sideways hull scrubs speed and bites into a carve.
    /// Starts feathery (20%) and compounds to 100% as `carveEdge` builds.
    public var carveScrub = TrackTuningSnapshot.defaultCarveScrub
    public var driftRate = 10.0
    public var tailSlip = 0.40
    public var noseSlip = 0.05
    public var shipRestitution = 0.6
    /// Yaw spin (rad/s) a hard, square-on-the-corner knock gives a ship. A
    /// knock spins a ship by where it lands along the hull: dead on its
    /// side or square on its nose or tail it pushes, off a corner it turns.
    public var shipContactSpin = 9.0
    /// Ships are heavy (Ian 2026-12-07: "you should be able to finesse a
    /// side bump rather than spin em out from a tap"). Below
    /// `shipSpinSoft` x terminal speed of closing a touch is a lean: no
    /// spin, no bounce, and only `shipLeanRate` a second of the push passes
    /// across, so you can lean on a ship and move it off its line. Spin and
    /// bounce build smoothly to full at `shipSpinHard` x terminal. A hit on
    /// a rear corner spins from lower (`shipRearSpinSoft`/`shipRearSpinHard`).
    /// `shipWeight` scales all of it: heavier, harder to move and to spin.
    public var shipWeight = 1.0
    public var shipLeanRate = 9.0
    public var shipSpinSoft = 0.3
    public var shipSpinHard = 0.95
    public var shipRearSpinSoft = 0.15
    public var shipRearSpinHard = 0.6
    /// Trading paint: how fast a ship sliding along another drags it along
    /// (1/s, split between the two).
    public var shipPaintDrag = 1.5
    /// Shouldering (Ian 2026-12-27): a ship burning with its nose into the
    /// other counts up to `1 + shipBrace` times as heavy in the push, so
    /// position and thrust move a rival, not closing speed. 0 is stock.
    public var shipBrace = 0.0
    /// The bounce a soft touch keeps (a lean has none in stock).
    public var shipLeanBounce = 0.0
    /// Mid-air pull toward the next jump pocket before touchdown (world accel).
    public var tossLandingAssist = 2.4
    /// How far ahead a toss landing may be magnetized (arc length units).
    public var tossLandingAssistReach = 1.1
    /// How quickly the nose aligns to the landing line while magnetized.
    public var tossLandingYaw = 7.5
    /// A thrown ship is steered along its jump's `TossCurve`: how fast its
    /// travel turns onto the curve's tangent (per second) ... A light pull (build 149 had none):
    /// 14 (sim 86) dragged a ship into the far wall a few ticks after the
    /// guide let go, ~20-35% slower laps on the jump tracks. 0 turns the
    /// guidance off (a jump flies as in sim 84). Race Tuning: "Jump guidance".
    /// Off by default since the berm-bowls-ruts merge (see `TrackTuningSnapshot.defaultJumpGuidance`).
    public var tossCurveYaw = TrackTuningSnapshot.defaultJumpGuidance
    /// ... how hard it is drawn back onto the line (1/s of the gap) ...
    public var tossCurvePull = 5.0
    /// ... and how far off the curve a ship still counts as flying it
    /// (Race Tuning: "Jump guidance reach"). 0 turns the guidance off.
    public var tossCurveReach = 0.3
    /// How long a hop off a berm's lip hangs, against build 194's (1).
    public var airHang = TrackTuningSnapshot.defaultJumpFloat
    /// Turn rate in the air against the ground's.
    public var airTurn = TrackTuningSnapshot.defaultAirTurn
    /// How hard a berm's face turns travel onto the nose ("Berm face grip").
    public var bermFaceGrip = 0.0
    /// Share of the ground's sideways bite a ship in the air is without.
    public var airSlip = 0.5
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
    public var crashOutClosingSpeed = 4.25
    /// Speed straight into a rail that wrecks a ship. Measured over a full
    /// bot field, rail hits run about 0.7 typical, 1.3 at the 90th
    /// percentile, 2.1 at worst: 1.5 is a real slam, not a corner clipped.
    public var crashOutWallSpeed = 2.35
    /// A hull worn to 100% blows up, Crash Out or not.
    public var wreckAtFullDamage = false

    /// The race clock against real time (`TrackState.timeScale`). 1 by
    /// default, so an engine built without tuning flies at full speed.
    /// Most of a race flies at this clock: slow motion.
    public var baseSpeed = 1.0
    /// The clock on this track's straightest road. The sharpest bend is
    /// `TrackEngine.cornerClock` (half speed); everything between is the
    /// road's own bend, not a straight-or-not switch.
    public var sprintSpeed = TrackEngine.fullClock
    public var sprintStraights = false
    /// Time constant of the clock's follow, game seconds. The road's own
    /// blur (`TrackGeometry.sprintBlur`) does most of the fading; this
    /// smooths whatever is left, online pilots handing the clock over included.
    public var clockEaseSeconds = 0.6
    /// How much of the slow base clock the steering makes up: torque per
    /// game tick is scaled by (1 / baseSpeed)^this, so at 70% a ship turns
    /// at 0.7^0.3 = 90% of its full-speed rate in real seconds, not 70%
    /// (Ian, 2026-11-29: "turn rate to not be as effected by the slow mo").
    /// 0 is plain slow motion, 1 turns exactly as fast as at full speed.
    public var clockTurnShare = 0.7

    /// Steering scale (`clockTurnShare`). Read off the race's constant
    /// `baseSpeed`, never the live clock: the clock eases on every pilot's
    /// road online, and a guest a ping behind cannot know it tick for tick.
    /// So a sprint straight turns ~28% sharper in real time than a 1.0×
    /// race did.
    public var turnBoost: Double {
        let scale = baseSpeed.isFinite ? min(1, max(0.05, baseSpeed)) : 1
        return pow(1 / scale, min(1, max(0, clockTurnShare)))
    }

    public init() {}

    /// Speed a launch this many seconds after the green is paid.
    public func launchBoost(reaction: Double) -> Double {
        let left = max(0, 1 - reaction / launchWindowSeconds)
        return launchBoostMax * left * left
    }

    /// A ship's own top speed on a flat full burn (thrust against drag
    /// above cruise): the berm and rut drives' caps sit over this.
    public var burnTopSpeed: Double {
        glideEnabled ? terminalSpeed : cruiseSpeed + thrustAcceleration / max(dragRate, 0.05)
    }

    public var cruiseSpeed: Double {
        if dragRate < 2.0 {
            return max(0.2, terminalSpeed - 0.02 * dragRate)
        } else {
            return max(0.2, terminalSpeed - thrustAcceleration / dragRate)
        }
    }

    /// A hull's wear as it leaves the pits for the next race: `repairPerRace`
    /// restored, and never worse than `startHealthFloor`. Wear of zero stays
    /// zero. Pure, so the host's engine, a guest's board and the HUD's
    /// "REPAIRED" readout agree on it.
    public func repairedForRace(damage carried: Double) -> Double {
        let worn = min(1, max(0, carried.isFinite ? carried : 0))
        let restored = min(1, 1 - worn + max(0, repairPerRace))
        let health = max(restored, min(1, max(0, startHealthFloor)))
        return min(worn, 1 - health)
    }

    /// A ship's engine: what its hull's wear leaves it, and the handicap its
    /// place earns it (`CarState.trail`).
    public func power(of car: CarState) -> Double {
        power(damage: car.damage) * (1 + trailSpeed * car.trail)
    }

    public func power(damage: Double) -> Double {
        let hurt = min(1, max(0, damage))
        return damageLightens ? 1 + hurt * damageLift : 1 - hurt * (1 - powerAtWreck)
    }

    public func steering(damage: Double) -> Double {
        damageLightens ? 1 : 1 - min(1, max(0, damage)) * (1 - steerAtWreck)
    }

    /// How hard the drift pulls travel back onto the nose: a lightened hull
    /// holds the road less.
    public func grip(damage: Double) -> Double {
        let hurt = min(1, max(0, damage))
        return damageLightens ? 1 - hurt * damageGripLoss : power(damage: damage)
    }

    /// The damaged nose's weave, rad/s, from the lap clock so a guest
    /// predicts the same wobble the host flies.
    public func wobble(damage: Double, lapClock: Double) -> Double {
        let hurt = min(1, max(0, damage))
        guard hurt > 0 else { return 0 }
        return hurt * damageWobble * sin(2 * .pi * damageWobbleHz * lapClock)
    }
}

/// A ship over an open edge shrinks as it falls (drawing and 3D scale).
public enum VoidFall: Equatable, Sendable {
    public static func scale(voidSeconds: Double) -> Double {
        max(0.06, 1 - voidSeconds / 4.5)
    }
}
