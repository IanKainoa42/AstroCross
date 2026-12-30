import Foundation
import Observation

/// Presets shared by solo flight and the host’s online race setup.
public enum GlideMode: String, CaseIterable, Codable, Sendable {
    case float, flow, surge

    public static let startRange = 0.1 ... 3.0
    /// Ian 2026-12-27: "120 is okay". What a fresh install's slider reads;
    /// a race sent with no figure still flies 100%.
    public static let stockStart = 1.2
    public static let buildupRange = 0.0 ... 3.0

    func apply(to configuration: inout TrackConfiguration, start: Double, buildup: Double) {
        let launch: Double
        let ceiling: Double
        switch self {
        case .float: (launch, ceiling) = (0.22, 1.2)
        case .flow: (launch, ceiling) = (0.35, 1.7)
        case .surge: (launch, ceiling) = (0.48, 2.2)
        }
        // Both sliders refer to the preset. A weaker launch does not also
        // scale down the extra thrust earned through the middle of a run.
        configuration.thrustAcceleration = launch * start
        configuration.glideThrustGain = 2 * launch * buildup
        configuration.terminalSpeed = ceiling
        configuration.launchBoostMax = 0
        configuration.dragRate = 0
        configuration.driftGrip = 0

        // Let the face turn lateral momentum around instead of absorbing
        // it or diverting it down the track. Keep the tuning dials live.
        configuration.bermBowlCarve *= 0.025
        configuration.bermBowlReturn = 0.8 + 0.2 * configuration.bermBowlReturn
        // The slope already scales with cruise speed. Keep the selected
        // fraction of downhill work going forward in every flight mode.
        configuration.bermSquish *= 0.1
        configuration.bermBowlNoseCarry = 0
        configuration.bermHold = 0

        // Keep bolt range, with more time to see the flight. The longer
        // lasso hold pulls more gently to suit the weaker engines.
        let pace = 0.5
        configuration.boltSpeed *= pace
        configuration.boltSeconds /= pace
        configuration.ropeRecoil *= pace
        configuration.ropePull *= pace * pace
        configuration.ropeSeconds /= pace
        configuration.shipRopeSeconds /= pace
        configuration.ropeSafeSeconds /= pace
    }
}

/// Everything a race is set up with, as plain values.
public struct TrackTuningSnapshot: Equatable, Sendable, Codable {
    public var trackID: String
    public var sharedCourse: OnlineCourse?
    /// Laps to race; `autoLaps` (0) picks them from the track's length.
    public var laps: Int
    /// Races in a Grand Prix; one is a plain race.
    public var races: Int
    public var rivalCount: Int
    public var rivalPace: Double
    public var terminalSpeed: Double
    public var glideMode: GlideMode?
    public var glideStart: Double?
    public var glideBuildup: Double?
    /// Radians per second at full lock, for every ship on the grid.
    public var turnRate: Double
    /// How hard drag reels a ship back to cruise speed above it.
    public var friction: Double
    /// Ship size: the real size of every ship on the grid, as a multiple of
    /// `TrackConfiguration.unitShipRadius`. Sets the collision radius, and the
    /// hulls are drawn exactly that big (Ian 2026-12-21: "I want the ship size
    /// to be the actual size of the ship").
    public var shipScale: Double
    /// How hard the nose drags the ship's path round, 0 for pure ice. The
    /// tail may hang out further than the nose before grip catches it.
    public var drift: Double
    /// How fast the snowboard-style carve edge packs under a sideways hull.
    public var carveEdgeBuild: Double
    /// How hard a sideways hull scrubs speed and bites into a carve.
    public var carveScrub: Double
    public var glanceBounce: Double
    public var headOnBounce: Double
    /// Degrees off the rail a hit may come in at and still be a pure glance;
    /// past it the hit turns head-on over the next 35 degrees.
    public var glanceAngle: Double
    /// Share of along-rail speed a square hit keeps.
    public var headOnSpeedKept: Double
    public var bendPerHit: Double
    /// Off, hits never cost hull and the hull bar is hidden.
    public var hullDamage: Bool
    /// Crash Out: a head-on hit at speed blows up both ships, and each is
    /// ranked by how far it got.
    public var crashOutMode: Bool
    /// Crash Out: speed straight into a rail that blows the ship up.
    public var crashOutWallSpeed: Double
    /// Crash Out: closing speed between two ships that blows both up.
    public var crashOutShipSpeed: Double
    /// With hull damage on, a hull worn to 100% blows the ship up.
    public var wreckAtFullDamage: Bool
    /// Seconds both weapon pads stay dead after a bolt or a cast.
    public var refireSeconds: Double
    public var damagePerHit: Double
    public var powerAtWreck: Double
    /// How fast lines get carved and darkened into the tarmac per lap.
    public var rutWearRate: Double
    /// Lateral magnetic groove stability when flying in a carved rut.
    public var rutGrip: Double
    /// Speed and drive boost carried when locked into a carved rut.
    public var rutDrive: Double
    /// Share of rebound absorbed by a fully banked rail.
    public var bermGrab: Double
    /// Extra along-rail speed a shallow bank contact carries forward.
    public var bermDrive: Double
    /// How much a berm's lip hugs a ship riding right at the top of its bowl.
    public var bermHold: Double
    /// Extra speed the inside (cyan) berm hands a ship riding its line.
    public var insideBermDrive: Double
    /// How firmly the inside berm's rut holds a ship on its line (spring rate, 1/s).
    public var insideBermHold: Double
    /// How fast the inside berm's rut lines a ship's nose up with it (1/s).
    public var insideBermSteer: Double
    /// Outside berm bowl: how steep its face climbs (1 = stock; 0 = flat).
    public var bermBowlSlope: Double
    /// Outside berm bowl: how far its face reaches in from the rail, as a
    /// share of the road's half width.
    public var bermBowlWidth: Double
    /// Outside berm bowl: how sharply the face steepens toward the rail
    /// (1 = even parabola, the old bowl; higher = gentle low, a wall up top).
    public var bermBowlCurve: Double
    /// Outside berm bowl: the speed it is built for. A ship well over it
    /// can still top the lip; at or under it the bowl turns it back.
    public var bermBowlSpeed: Double
    /// Outside berm bowl: how soft its top is. Loading in soaks the speed
    /// heading for the rail and the hull squashes; coming off, it springs
    /// the ship back down the face. 0 = hard face.
    public var bermSquish: Double
    /// Outside berm bowl: how much of the drop back down the face bleeds off
    /// (never turned into forward speed). 0 = off.
    public var bermBowlCarve: Double
    /// Outside berm bowl: the share of its push a ship heading back down
    /// the face still gets (1 = all of it, build 159's catapult).
    public var bermBowlReturn: Double
    /// A jump pocket's berm (a toss lip just ahead on its rail): the share
    /// of its push a ship heading back down still gets (0.5 = build 160,
    /// 1 = build 159's pump).
    public var bermPocketReturn: Double
    /// Share of a corner face's drop turned into speed along the road.
    public var bermPump: Double
    public var impactSoak: Double
    public var impactSoft: Double
    public var impactHard: Double
    /// How heavy ships are in a bump: heavier leans and pushes, lighter
    /// bounces and spins (1 = stock).
    public var shipWeight: Double
    /// How hard a plain rail holds a riding ship: harder than a berm.
    public var railHold: Double
    /// Share of speed per second a plain rail scrapes off a ship riding it.
    public var railScrape: Double
    /// Cross-track launch impulse velocity when hitting a kicker ramp.
    public var kickerLaunch: Double
    /// Forward drive boost gained when taking an alternating kicker in rhythm.
    public var kickerDrive: Double
    /// Duration of the automatic burst after a 180°+ counter-turn.
    public var counterTurnBoostDuration: Double
    /// Online only: the render rate every board draws at, 30, 60 or 120.
    /// Nobody picks it: the host writes the agreed match rate
    /// (`OnlineFrameRate.agreed`) here for seating and GO; solo ignores it.
    /// The saved Race Tuning copy (`warble.onlineFrameRate1`) is a leftover
    /// of the retired picker and is read by nothing online.
    public var onlineFrameRate: Int = OnlineFrameRate.defaultPick
    /// The race clock against real time, 0.5–1.0: the whole field flies
    /// slow motion. Physics per tick is untouched; fewer ticks go by a second.
    public var raceSpeed: Double
    /// Sprint straights: the clock runs full speed while every pilot is on
    /// a long straight; slow motion everywhere else.
    public var sprintStraights: Bool
    /// How firmly a thrown ship is steered along its jump's curve
    /// (`TrackConfiguration.tossCurveYaw`, per second); 0 is off. The host's
    /// value rides seating and GO so every board flies the same jump.
    public var jumpGuidance: Double
    /// How far off the curve a ship still counts as flying it
    /// (`TrackConfiguration.tossCurveReach`); 0 is off.
    public var jumpGuidanceReach: Double
    /// Hull repair (Ian 2026-12-14). Shares of a full hull; each is off at 0.
    /// Restored at the start of every race after the first of a series.
    public var repairPerRace: Double
    /// A hull never starts a race with less health than this.
    public var startHealthFloor: Double
    /// Restored each lap, at the start line.
    public var lapRepair: Double
    /// Restored per second after `TrackConfiguration.selfRepairDelay` clean seconds.
    public var selfRepairRate: Double
    /// Experimental fuel rules (Ian 2026-12-20), all off by default.
    public var limitedFuel: Bool
    public var fuelCoastRegen: Bool
    public var fuelLapTopUp: Bool
    /// How long a hop off a berm's lip hangs, and how fast a ship turns in
    /// the air against the ground. Nil is stock, and stays off the wire:
    /// online everyone flies the stock jump.
    public var jumpFloat: Double?
    public var airTurn: Double?
    public var bermFaceGrip: Double?
    /// Which bumping sample (`BumpStyle`); nil is stock and stays off the wire.
    public var bumpStyle: Int?
    /// Edge bumpers off (`TrackConfiguration.openEdges`); nil is on. Stock is off
    /// since b216 (Ian 2026-12-28), and online it is the host's.
    public var openEdges: Bool?
    /// Thrust pressure (`TrackConfiguration.thrustPressure`); nil is off and stays off the wire.
    public var thrustPressure: Double?
    /// The place handicap (Ian 2026-12-28): how much more thrust and top
    /// speed last place has than the leader, and how much harder its bolt
    /// lands. Nil is stock; online they are the host's.
    public var trailSpeed: Double?
    public var trailBoost: Double?

    public init(
        trackID: String = TrackCatalog.defaultID,
        laps: Int = TrackTuningSnapshot.defaultLaps,
        races: Int = 10,
        rivalCount: Int = 9,
        rivalPace: Double = 3.0,
        glideMode: GlideMode? = nil,
        glideStart: Double? = nil,
        glideBuildup: Double? = nil,
        terminalSpeed: Double = TrackTuningSnapshot.defaultTerminalSpeed,
        turnRate: Double = 4.0,
        friction: Double = 0.5,
        shipScale: Double = TrackTuningSnapshot.defaultShipScale,
        drift: Double = 0.15,
        carveEdgeBuild: Double = TrackTuningSnapshot.defaultCarveEdgeBuild,
        carveScrub: Double = TrackTuningSnapshot.defaultCarveScrub,
        glanceBounce: Double = 0.01,
        headOnBounce: Double = 0.05,
        glanceAngle: Double = 55,
        headOnSpeedKept: Double = 0.5,
        bendPerHit: Double = 0.15,
        hullDamage: Bool = true,
        crashOutMode: Bool = true,
        crashOutWallSpeed: Double = 4.2,
        crashOutShipSpeed: Double = 7.0,
        wreckAtFullDamage: Bool = true,
        refireSeconds: Double = 0.58,
        damagePerHit: Double = 0.02,
        powerAtWreck: Double = 0.5,
        rutWearRate: Double = 0.003,
        rutGrip: Double = 0.2,
        rutDrive: Double = 0.08,
        bermGrab: Double = 0.2,
        bermDrive: Double = 0.22,
        // Berm/rail defaults after merging main's "Ian's iPhone defaults" (PR #97) with
        // berm-bowls-ruts (builds 151-153): every berm and rail value is the berm branch's,
        // the numbers its bowl physics, tests and builds 151-153 were tuned and flown with.
        // PR #97's iPhone values (bermGrab 0.6, bermHold 0.4, insideBermDrive 0.22,
        // insideBermSteer 7.0, railHold 0.1, railScrape 0.25) were set against the old berm;
        // with the bowls they changed the guest wreck test and the autopilot's rail hits.
        bermHold: Double = 0.1,
        insideBermDrive: Double = 0.2,
        insideBermHold: Double = 7.0,
        insideBermSteer: Double = 2.5,
        bermBowlSlope: Double = 3.0,
        bermBowlWidth: Double = TrackTuningSnapshot.defaultBermBowlWidth,
        bermBowlCurve: Double = TrackTuningSnapshot.defaultBermBowlCurve,
        bermBowlSpeed: Double = TrackTuningSnapshot.defaultBermBowlSpeed,
        bermSquish: Double = TrackTuningSnapshot.defaultBermSquish,
        bermBowlCarve: Double = TrackTuningSnapshot.defaultBermBowlCarve,
        bermBowlReturn: Double = TrackTuningSnapshot.defaultBermBowlReturn,
        bermPocketReturn: Double = TrackTuningSnapshot.defaultBermPocketReturn,
        bermPump: Double = TrackTuningSnapshot.defaultBermPump,
        impactSoak: Double = TrackTuningSnapshot.defaultImpactSoak,
        impactSoft: Double = TrackTuningSnapshot.defaultImpactSoft,
        impactHard: Double = TrackTuningSnapshot.defaultImpactHard,
        shipWeight: Double = 1.0,
        railHold: Double = 0.2,
        railScrape: Double = 0.5,
        kickerLaunch: Double = 0.55,
        kickerDrive: Double = 0.14,
        counterTurnBoostDuration: Double = 0.9,
        onlineFrameRate: Int = OnlineFrameRate.defaultPick,
        raceSpeed: Double = TrackTuningSnapshot.defaultRaceSpeed,
        sprintStraights: Bool = true,
        jumpGuidance: Double = TrackTuningSnapshot.defaultJumpGuidance,
        jumpGuidanceReach: Double = TrackTuningSnapshot.defaultJumpGuidanceReach,
        repairPerRace: Double = TrackTuningSnapshot.defaultRepairPerRace,
        startHealthFloor: Double = TrackTuningSnapshot.defaultStartHealthFloor,
        lapRepair: Double = TrackTuningSnapshot.defaultLapRepair,
        selfRepairRate: Double = TrackTuningSnapshot.defaultSelfRepairRate,
        limitedFuel: Bool = false,
        fuelCoastRegen: Bool = false,
        fuelLapTopUp: Bool = false,
        jumpFloat: Double? = nil,
        airTurn: Double? = nil,
        bermFaceGrip: Double? = nil,
        bumpStyle: Int? = nil,
        openEdges: Bool? = nil,
        thrustPressure: Double? = nil,
        trailSpeed: Double? = nil,
        trailBoost: Double? = nil
    ) {
        self.trackID = trackID
        self.laps = laps
        self.races = races
        self.rivalCount = rivalCount
        self.rivalPace = rivalPace
        self.glideMode = glideMode
        self.glideStart = glideStart
        self.glideBuildup = glideBuildup
        self.terminalSpeed = terminalSpeed
        self.turnRate = turnRate
        self.friction = friction
        self.shipScale = shipScale
        self.drift = drift
        self.carveEdgeBuild = Self.clamped(carveEdgeBuild, to: Self.carveEdgeBuildRange, fallback: Self.defaultCarveEdgeBuild)
        self.carveScrub = Self.clamped(carveScrub, to: Self.carveScrubRange, fallback: Self.defaultCarveScrub)
        self.glanceBounce = glanceBounce
        self.headOnBounce = headOnBounce
        self.glanceAngle = glanceAngle
        self.headOnSpeedKept = headOnSpeedKept
        self.bendPerHit = bendPerHit
        self.hullDamage = hullDamage
        self.crashOutMode = crashOutMode
        self.crashOutWallSpeed = crashOutWallSpeed
        self.crashOutShipSpeed = crashOutShipSpeed
        self.wreckAtFullDamage = wreckAtFullDamage
        self.refireSeconds = refireSeconds
        self.damagePerHit = damagePerHit
        self.powerAtWreck = powerAtWreck
        self.rutWearRate = rutWearRate
        self.rutGrip = rutGrip
        self.rutDrive = rutDrive
        self.bermGrab = bermGrab
        self.bermDrive = bermDrive
        self.bermHold = bermHold
        self.insideBermDrive = insideBermDrive
        self.insideBermHold = insideBermHold
        self.insideBermSteer = insideBermSteer
        self.bermBowlSlope = bermBowlSlope
        self.bermBowlWidth = bermBowlWidth
        self.bermBowlCurve = Self.clamped(bermBowlCurve, to: Self.bermBowlCurveRange, fallback: Self.defaultBermBowlCurve)
        self.bermBowlSpeed = Self.clamped(bermBowlSpeed, to: Self.bermBowlSpeedRange, fallback: Self.defaultBermBowlSpeed)
        self.bermSquish = Self.clamped(bermSquish, to: Self.bermSquishRange, fallback: Self.defaultBermSquish)
        self.bermBowlCarve = Self.clamped(bermBowlCarve, to: Self.bermBowlCarveRange, fallback: Self.defaultBermBowlCarve)
        self.bermBowlReturn = Self.clamped(bermBowlReturn, to: Self.bermBowlReturnRange, fallback: Self.defaultBermBowlReturn)
        self.bermPocketReturn = Self.clamped(bermPocketReturn, to: Self.bermPocketReturnRange, fallback: Self.defaultBermPocketReturn)
        self.bermPump = Self.clamped(bermPump, to: Self.bermPumpRange, fallback: Self.defaultBermPump)
        self.impactSoak = Self.clamped(impactSoak, to: Self.impactSoakRange, fallback: Self.defaultImpactSoak)
        self.impactSoft = Self.clamped(impactSoft, to: Self.impactSoftRange, fallback: Self.defaultImpactSoft)
        self.impactHard = Self.clamped(impactHard, to: Self.impactHardRange, fallback: Self.defaultImpactHard)
        self.shipWeight = shipWeight
        self.railHold = railHold
        self.railScrape = railScrape
        self.kickerLaunch = kickerLaunch
        self.kickerDrive = kickerDrive
        self.counterTurnBoostDuration = counterTurnBoostDuration
        self.onlineFrameRate = OnlineFrameRate.clamped(onlineFrameRate)
        self.raceSpeed = Self.clampedRaceSpeed(raceSpeed)
        self.sprintStraights = sprintStraights
        self.jumpGuidance = Self.clampedJumpGuidance(jumpGuidance)
        self.jumpGuidanceReach = Self.clampedJumpGuidanceReach(jumpGuidanceReach)
        self.repairPerRace = Self.clamped(repairPerRace, to: Self.repairPerRaceRange, fallback: Self.defaultRepairPerRace)
        self.startHealthFloor = Self.clamped(startHealthFloor, to: Self.startHealthFloorRange, fallback: Self.defaultStartHealthFloor)
        self.lapRepair = Self.clamped(lapRepair, to: Self.lapRepairRange, fallback: Self.defaultLapRepair)
        self.selfRepairRate = Self.clamped(selfRepairRate, to: Self.selfRepairRateRange, fallback: Self.defaultSelfRepairRate)
        self.limitedFuel = limitedFuel
        self.fuelCoastRegen = fuelCoastRegen
        self.fuelLapTopUp = fuelLapTopUp
        self.jumpFloat = jumpFloat
        self.airTurn = airTurn
        self.bermFaceGrip = bermFaceGrip
        self.bumpStyle = bumpStyle
        self.openEdges = openEdges
        self.thrustPressure = thrustPressure
        self.trailSpeed = trailSpeed
        self.trailBoost = trailBoost
    }

    public static let trailSpeedRange: ClosedRange<Double> = 0 ... 0.2
    public static let defaultTrailSpeed = 0.06
    public static let trailBoostRange: ClosedRange<Double> = 0 ... 1
    public static let defaultTrailBoost = 0.35

    /// Ian 2026-12-26: a jump "should float like someone snowboard racing",
    /// turning "a little looser than on the ground".
    public static let defaultJumpFloat = 1.4
    public static let jumpFloatRange: ClosedRange<Double> = 1 ... 3
    public static let thrustPressureRange: ClosedRange<Double> = 0 ... 0.4
    public static let defaultThrustPressure = 0.1
    public static let defaultAirTurn = 1.2
    public static let airTurnRange: ClosedRange<Double> = 0.5 ... 2
    /// Ian 2026-12-27: a berm's face has "a little more friction than the
    /// regular floor", so a ship can bank off it. Radians a second the face
    /// turns travel onto the nose at its top; 0 is the bare floor.
    public static let defaultBermFaceGrip = 2.0
    public static let bermFaceGripRange: ClosedRange<Double> = 0 ... 10

    /// Hull repair defaults. Ian (2026-12-14, later the same day): "I don't
    /// want the health to completely regenerate. I just want it to
    /// regenerate." A race tops the hull up by 15% and no more (no floor), a
    /// lap mends 2%, and self-repair is off. The earlier defaults (25%, floor
    /// 50%, 10% a lap, 1%/s) live only on this branch, never released.
    public static let defaultRepairPerRace = 0.15
    public static let repairPerRaceRange: ClosedRange<Double> = 0 ... 1
    public static let defaultStartHealthFloor = 0.0
    public static let startHealthFloorRange: ClosedRange<Double> = 0 ... 1
    public static let defaultLapRepair = 0.02
    public static let lapRepairRange: ClosedRange<Double> = 0 ... 0.5
    public static let defaultSelfRepairRate = 0.0
    public static let selfRepairRateRange: ClosedRange<Double> = 0 ... 0.05

    /// A light pull along a jump's curve. 14 (build 150) dragged ships into
    /// the far wall; 1.5 keeps race times within about 5% of build 149.
    /// 0 = a jump's line never steers a ship (Ian 2026-12-09 on berm-bowls-ruts:
    /// "I don't want it to guide you"; builds 151-153 flew that way). The soft
    /// pull from sim 87 stays in Race Tuning: set "Jump guidance" to 1.5 to get it.
    /// Merged with berm bowls, 1.5 doubled the autopilot's rail hits on Warpular
    /// (16 against 8 at 0), so it is off by default.
    public static let defaultJumpGuidance = 0.0
    public static let jumpGuidanceRange: ClosedRange<Double> = 0 ... 14
    public static let defaultJumpGuidanceReach = 0.3
    public static let jumpGuidanceReachRange: ClosedRange<Double> = 0 ... 0.6

    public static func clampedJumpGuidance(_ value: Double) -> Double {
        guard value.isFinite else { return defaultJumpGuidance }
        return min(max(value, jumpGuidanceRange.lowerBound), jumpGuidanceRange.upperBound)
    }

    public static func clampedJumpGuidanceReach(_ value: Double) -> Double {
        guard value.isFinite else { return defaultJumpGuidanceReach }
        return min(max(value, jumpGuidanceReachRange.lowerBound), jumpGuidanceReachRange.upperBound)
    }

    /// The bowl's shape (Ian 2026-12-12: "more exponential... the slope needs
    /// to be able to go higher... it should be hard to get to the rail").
    public static let defaultBermBowlCurve = 3.0
    public static let bermBowlCurveRange: ClosedRange<Double> = 1 ... 6
    public static let defaultBermBowlSpeed = 1.2
    public static let bermBowlSpeedRange: ClosedRange<Double> = 0.5 ... 4
    public static let defaultBermSquish = 0.8
    public static let bermSquishRange: ClosedRange<Double> = 0 ... 1
    /// Drop soak: the share of the drop back down a bowl's face it bleeds
    /// off. Build 160 turned that drop along the berm with the speed kept
    /// (30), which handed the bowl's push to the ship as forward speed, a
    /// different amount every berm (Ian 2026-12-15: "the speed changes are
    /// all random"). On a corner it only ever bleeds now (20: a square 2.4
    /// dive comes back under 0.8, not 1.5); a rhythm pocket keeps 160's carve.
    public static let defaultBermBowlCarve = 20.0
    public static let bermBowlCarveRange: ClosedRange<Double> = 0 ... 60
    /// The share of the push on the way down: a corner's berm hands back
    /// little of the climb, so it no longer throws the ship back across the
    /// road (4.5-speed coast: 2.2 on build 159) and a rail rider
    /// meeting a berm is not launched.
    public static let defaultBermBowlReturn = 0.5
    public static let bermBowlReturnRange: ClosedRange<Double> = 0 ... 1
    /// A rhythm pocket's rebound: 0.5 is build 160's; 1 is build 159's pump
    /// (faster takeoffs, more missed lips).
    public static let defaultBermPocketReturn = 0.5
    public static let bermPocketReturnRange: ClosedRange<Double> = 0 ... 1
    /// Berm pump: 0.35 of the drop's work goes along the road.
    public static let defaultBermPump = 0.35
    /// Snowboard-style carving defaults (Ian 2026-12-22: 0.1 is the vibe he
    /// was going for): a light edge buildup and a light sideways scrub.
    public static let defaultCarveEdgeBuild = 0.15
    public static let carveEdgeBuildRange: ClosedRange<Double> = 0 ... 4.0
    public static let defaultCarveScrub = 0.15
    public static let carveScrubRange: ClosedRange<Double> = 0 ... 3.0
    /// Impact soak (since sim 99): the most of the speed into a rail, a jump
    /// face or a landing a hit soaks instead of bouncing back, reached by a
    /// hard square hit; a glance or a soft touch keeps it all.
    public static let defaultImpactSoak = 0.6
    /// Speed into the wall under which a hit soaks nothing.
    public static let defaultImpactSoft = 0.6
    /// Speed into the wall from which a square hit soaks the most.
    public static let defaultImpactHard = 3.0
    public static let bermPumpRange: ClosedRange<Double> = 0 ... 0.6
    public static let impactSoakRange: ClosedRange<Double> = 0 ... 0.9
    public static let impactSoftRange: ClosedRange<Double> = 0 ... 3
    public static let impactHardRange: ClosedRange<Double> = 0.5 ... 8
    /// Berm width, share of the half road (Race Tuning shows half of it).
    public static let defaultBermBowlWidth = 1.0
    public static let bermBowlWidthRange: ClosedRange<Double> = 0.2 ... 2

    public static func clamped(_ value: Double, to range: ClosedRange<Double>, fallback: Double) -> Double {
        guard value.isFinite else { return fallback }
        return min(max(value, range.lowerBound), range.upperBound)
    }

    public static let defaultRaceSpeed = 0.7
    /// Online tables fly the host's speed pick (`OnlineSeating.locked`); stock
    /// online is full clock, solo stays at `defaultRaceSpeed`.
    public static let defaultOnlineRaceSpeed = 1.0
    public static let raceSpeedRange: ClosedRange<Double> = 0.5 ... 1.0

    public static func clampedRaceSpeed(_ value: Double) -> Double {
        guard value.isFinite else { return defaultRaceSpeed }
        return min(max(value, raceSpeedRange.lowerBound), raceSpeedRange.upperBound)
    }

    public static let defaults = TrackTuningSnapshot()

    public var track: TrackGeometry {
        if let course = sharedCourse, course.blueprint.id == trackID {
            return TrackCatalog.matchTrack(course)
        }
        return TrackCatalog.track(id: trackID)
    }

    /// The laps setting that means "by the track's length".
    public static let autoLaps = 0
    /// A new race is on Auto (Ian 2026-12-22: he meant for the auto laps to be
    /// brought down to a minimum of 2, and the rest accordingly), so each track
    /// races its own count by length: two on long tracks up to seven on short
    /// ones.
    public static let defaultLaps = autoLaps
    /// Ship size 1.3: collision and drawing alike (Ian 2026-12-21).
    public static let defaultShipScale = 1.3
    public static let shipScaleRange: ClosedRange<Double> = 0.8 ... 2.0
    /// Full-burn top speed in the original units, where 1.0 was the long-standing
    /// default. 0.5 is half that speed; Race Tuning can set 0.1...3.0.
    public static let defaultTerminalSpeed = 0.5
    public static let terminalSpeedRange: ClosedRange<Double> = 0.1 ... 3.0

    public static func clampedTerminalSpeed(_ value: Double) -> Double {
        guard value.isFinite else { return defaultTerminalSpeed }
        return min(max(value, terminalSpeedRange.lowerBound), terminalSpeedRange.upperBound)
    }
    /// What the race is actually run over: the pilot's pick, or on auto
    /// the track's own count (`TrackCatalog.laps(forLength:)`).
    public var racedLaps: Int { laps > 0 ? laps : TrackCatalog.laps(forLength: track.totalLength) }

    public var configuration: TrackConfiguration {
        var configuration = TrackConfiguration()
        configuration.rivalCount = max(0, min(TrackEngine.maximumRivals, rivalCount))
        configuration.rivalPace = rivalPace
        configuration.terminalSpeed = Self.clampedTerminalSpeed(terminalSpeed)
        configuration.shipRadius = TrackConfiguration.unitShipRadius
            * Self.clamped(shipScale, to: Self.shipScaleRange, fallback: Self.defaultShipScale)
        configuration.driftGrip = drift
        configuration.carveEdgeBuild = Self.clamped(carveEdgeBuild, to: Self.carveEdgeBuildRange, fallback: Self.defaultCarveEdgeBuild)
        configuration.carveScrub = Self.clamped(carveScrub, to: Self.carveScrubRange, fallback: Self.defaultCarveScrub)
        configuration.glanceRestitution = glanceBounce
        configuration.headOnRestitution = headOnBounce
        configuration.glanceAngle = glanceAngle
        configuration.headOnSpeedKept = headOnSpeedKept
        configuration.bendPerHit = bendPerHit
        configuration.torqueRate = turnRate
        configuration.dragRate = friction
        configuration.damagePerHit = hullDamage ? damagePerHit : 0
        configuration.crashOutEnabled = crashOutMode
        configuration.crashOutWallSpeed = crashOutWallSpeed
        configuration.crashOutClosingSpeed = crashOutShipSpeed
        configuration.wreckAtFullDamage = hullDamage && wreckAtFullDamage
        // Rides the host's tuning online: keep it finite and in the slider's range.
        configuration.refireSeconds = refireSeconds.isFinite ? min(max(refireSeconds, 0.3), 1.5) : 0.58
        configuration.powerAtWreck = powerAtWreck
        configuration.damageLightens = races > 1
        configuration.rutWearRate = rutWearRate
        configuration.rutGrip = rutGrip
        configuration.rutDrive = rutDrive
        configuration.bermGrab = bermGrab
        configuration.bermDrive = bermDrive
        configuration.bermHold = bermHold
        configuration.insideBermDrive = insideBermDrive
        configuration.insideBermHold = insideBermHold
        configuration.insideBermSteer = insideBermSteer
        configuration.bermBowlSlope = bermBowlSlope.isFinite ? min(max(bermBowlSlope, 0), 6) : 3
        configuration.bermBowlWidth = Self.clamped(bermBowlWidth, to: Self.bermBowlWidthRange, fallback: Self.defaultBermBowlWidth)
        // Ride the host's tuning online: kept finite and in the sliders' ranges.
        configuration.bermBowlCurve = Self.clamped(bermBowlCurve, to: Self.bermBowlCurveRange, fallback: Self.defaultBermBowlCurve)
        configuration.bermBowlSpeed = Self.clamped(bermBowlSpeed, to: Self.bermBowlSpeedRange, fallback: Self.defaultBermBowlSpeed)
        configuration.bermSquish = Self.clamped(bermSquish, to: Self.bermSquishRange, fallback: Self.defaultBermSquish)
        configuration.bermBowlCarve = Self.clamped(bermBowlCarve, to: Self.bermBowlCarveRange, fallback: Self.defaultBermBowlCarve)
        configuration.bermBowlReturn = Self.clamped(bermBowlReturn, to: Self.bermBowlReturnRange, fallback: Self.defaultBermBowlReturn)
        configuration.bermPocketReturn = Self.clamped(bermPocketReturn, to: Self.bermPocketReturnRange, fallback: Self.defaultBermPocketReturn)
        configuration.bermPump = Self.clamped(bermPump, to: Self.bermPumpRange, fallback: Self.defaultBermPump)
        configuration.impactSoak = Self.clamped(impactSoak, to: Self.impactSoakRange, fallback: Self.defaultImpactSoak)
        configuration.impactSoft = Self.clamped(impactSoft, to: Self.impactSoftRange, fallback: Self.defaultImpactSoft)
        configuration.impactHard = Self.clamped(impactHard, to: Self.impactHardRange, fallback: Self.defaultImpactHard)
        configuration.shipWeight = shipWeight.isFinite ? min(max(shipWeight, 0.4), 3) : 1
        configuration.railHold = railHold
        configuration.railScrape = railScrape
        configuration.kickerLaunch = kickerLaunch
        configuration.kickerDrive = kickerDrive
        configuration.counterTurnBoostDuration = counterTurnBoostDuration.isFinite
            ? min(max(counterTurnBoostDuration, 0), 5) : 0.9
        // Rides the host's tuning online, like the refire.
        configuration.baseSpeed = Self.clampedRaceSpeed(raceSpeed)
        // The shared clock is always the road's (Ian 2026-12-06: "the track
        // is the ground truth"). `sprintStraights` stays in the snapshot so
        // the wire and saved settings keep their shape, but nothing reads it.
        configuration.sprintStraights = true
        // Rides the host's tuning online, like the race speed.
        configuration.tossCurveYaw = Self.clampedJumpGuidance(jumpGuidance)
        configuration.tossCurveReach = Self.clampedJumpGuidanceReach(jumpGuidanceReach)
        // Repair means nothing with hull damage off. Online every board runs
        // the defaults (`OnlineSeating.raceTuning`), so host and guest agree.
        configuration.repairPerRace = hullDamage ? Self.clamped(repairPerRace, to: Self.repairPerRaceRange, fallback: Self.defaultRepairPerRace) : 0
        configuration.startHealthFloor = hullDamage ? Self.clamped(startHealthFloor, to: Self.startHealthFloorRange, fallback: Self.defaultStartHealthFloor) : 0
        configuration.lapRepair = hullDamage ? Self.clamped(lapRepair, to: Self.lapRepairRange, fallback: Self.defaultLapRepair) : 0
        configuration.selfRepairRate = hullDamage ? Self.clamped(selfRepairRate, to: Self.selfRepairRateRange, fallback: Self.defaultSelfRepairRate) : 0
        configuration.limitedFuel = limitedFuel
        configuration.fuelCoastRegen = fuelCoastRegen
        configuration.fuelLapTopUp = fuelLapTopUp
        configuration.airHang = Self.clamped(jumpFloat ?? Self.defaultJumpFloat, to: Self.jumpFloatRange, fallback: Self.defaultJumpFloat)
        configuration.airTurn = Self.clamped(airTurn ?? Self.defaultAirTurn, to: Self.airTurnRange, fallback: Self.defaultAirTurn)
        configuration.aimLaser = true
        configuration.stunAnchor = 1
        configuration.edgeRim = 1
        // The drawn hulls' stretch (b222): 10% longer, 8% narrower.
        configuration.unstickSeconds = 2.5
        configuration.hullLength = 1.1
        configuration.hullWidth = 0.92
        configuration.ropeSling = 0.9
        configuration.tailGuard = 0.35
        configuration.trailBoost = Self.clamped(trailBoost ?? Self.defaultTrailBoost, to: Self.trailBoostRange, fallback: Self.defaultTrailBoost)
        configuration.trailSpeed = Self.clamped(trailSpeed ?? Self.defaultTrailSpeed, to: Self.trailSpeedRange, fallback: Self.defaultTrailSpeed)
        BumpStyle(rawValue: bumpStyle ?? 0)?.apply(to: &configuration)
        configuration.openEdges = openEdges ?? false
        configuration.thrustPressure = Self.clamped(thrustPressure ?? 0, to: Self.thrustPressureRange, fallback: 0)
        configuration.toothBite = 1.5
        configuration.bermFaceGrip = Self.clamped(bermFaceGrip ?? Self.defaultBermFaceGrip, to: Self.bermFaceGripRange, fallback: Self.defaultBermFaceGrip)
        glideMode?.apply(
            to: &configuration,
            start: Self.clamped(glideStart ?? 1, to: GlideMode.startRange, fallback: 1),
            buildup: Self.clamped(glideBuildup ?? 1, to: GlideMode.buildupRange, fallback: 1)
        )
        return configuration
    }
}

/// The race setup, persisted.
@MainActor
@Observable
public final class TrackTuningStore {
    @ObservationIgnored private let defaults: UserDefaults
    public var iceSlide: Bool { didSet { defaults.set(iceSlide, forKey: "warble.iceSlide") } }

    /// A solo overlay. The multiplayer host always sends the unmodified tuning.
    public var soloSnapshot: TrackTuningSnapshot {
        var race = snapshot
        guard iceSlide else { return race }
        // Glide caps thrust without slowing a coasting ship.
        if race.glideMode == nil { race.glideMode = .surge }
        race.drift = 0
        race.carveScrub = 0
        race.friction = 0
        race.bermBowlCarve = 0
        race.bermBowlReturn = 1
        race.bermPocketReturn = 1
        race.bermPump = 0
        race.rutGrip = 0
        race.rutDrive = 0
        return race
    }

    public var trackID: String { didSet { defaults.set(trackID, forKey: Keys.trackID) } }
    public var laps: Int { didSet { defaults.set(laps, forKey: Keys.laps) } }
    public var races: Int { didSet { defaults.set(races, forKey: Keys.races) } }
    public var rivalCount: Int { didSet { defaults.set(rivalCount, forKey: Keys.rivalCount) } }
    public var rivalPace: Double { didSet { defaults.set(rivalPace, forKey: Keys.rivalPace) } }
    public var glideStart: Double { didSet { defaults.set(glideStart, forKey: Keys.glideStart) } }
    public var glideBuildup: Double { didSet { defaults.set(glideBuildup, forKey: Keys.glideBuildup) } }
    /// The flight picked for the view being raced. The 3D view keeps its own
    /// and starts on Float (Ian 2026-12-26: "for the 3d version i felt like
    /// float was a better speed"); the flat view starts on Classic.
    public var glideMode: GlideMode? {
        didSet {
            if view3D { defaults.set(glideMode?.rawValue ?? "classic", forKey: Keys.glideMode3D) }
            else { defaults.set(glideMode?.rawValue, forKey: Keys.glideMode) }
        }
    }
    @ObservationIgnored private var view3D: Bool

    /// The 3D view was turned on or off: take up that view's flight.
    public func use(view3D on: Bool) {
        guard on != view3D else { return }
        view3D = on
        glideMode = Self.flight(defaults, view3D: on)
    }

    private static func flight(_ defaults: UserDefaults, view3D: Bool) -> GlideMode? {
        guard view3D else { return defaults.string(forKey: Keys.glideMode).flatMap(GlideMode.init(rawValue:)) }
        guard let saved = defaults.string(forKey: Keys.glideMode3D) else { return .surge }
        return GlideMode(rawValue: saved)
    }
    public var jumpFloat: Double { didSet { defaults.set(jumpFloat, forKey: Keys.jumpFloat) } }
    public var airTurn: Double { didSet { defaults.set(airTurn, forKey: Keys.airTurn) } }
    public var bermFaceGrip: Double { didSet { defaults.set(bermFaceGrip, forKey: Keys.bermFaceGrip) } }
    public var bumpStyle: BumpStyle { didSet { defaults.set(bumpStyle.rawValue, forKey: Keys.bumpStyle) } }
    /// Bumpers on every bare edge. Off, a ship can go over and is out.
    public var edgeBumpers: Bool { didSet { defaults.set(edgeBumpers, forKey: Keys.edgeBumpers) } }
    public var thrustPressure: Double { didSet { defaults.set(thrustPressure, forKey: Keys.thrustPressure) } }
    public var trailSpeed: Double { didSet { defaults.set(trailSpeed, forKey: Keys.trailSpeed) } }
    public var trailBoost: Double { didSet { defaults.set(trailBoost, forKey: Keys.trailBoost) } }
    public var terminalSpeed: Double { didSet { defaults.set(terminalSpeed, forKey: Keys.terminalSpeed) } }
    public var turnRate: Double { didSet { defaults.set(turnRate, forKey: Keys.turnRate) } }
    public var friction: Double { didSet { defaults.set(friction, forKey: Keys.friction) } }
    public var shipScale: Double { didSet { defaults.set(shipScale, forKey: Keys.shipScale) } }
    public var drift: Double { didSet { defaults.set(drift, forKey: Keys.drift) } }
    public var carveEdgeBuild: Double { didSet { defaults.set(carveEdgeBuild, forKey: Keys.carveEdgeBuild) } }
    public var carveScrub: Double { didSet { defaults.set(carveScrub, forKey: Keys.carveScrub) } }
    public var glanceBounce: Double { didSet { defaults.set(glanceBounce, forKey: Keys.glanceBounce) } }
    public var headOnBounce: Double { didSet { defaults.set(headOnBounce, forKey: Keys.headOnBounce) } }
    public var glanceAngle: Double { didSet { defaults.set(glanceAngle, forKey: Keys.glanceAngle) } }
    public var headOnSpeedKept: Double { didSet { defaults.set(headOnSpeedKept, forKey: Keys.headOnSpeedKept) } }
    public var bendPerHit: Double { didSet { defaults.set(bendPerHit, forKey: Keys.bendPerHit) } }
    public var hullDamage: Bool { didSet { defaults.set(hullDamage, forKey: Keys.hullDamage) } }
    public var crashOutMode: Bool { didSet { defaults.set(crashOutMode, forKey: Keys.crashOutMode) } }
    public var crashOutWallSpeed: Double { didSet { defaults.set(crashOutWallSpeed, forKey: Keys.crashOutWallSpeed) } }
    public var crashOutShipSpeed: Double { didSet { defaults.set(crashOutShipSpeed, forKey: Keys.crashOutShipSpeed) } }
    public var wreckAtFullDamage: Bool { didSet { defaults.set(wreckAtFullDamage, forKey: Keys.wreckAtFullDamage) } }
    public var refireSeconds: Double { didSet { defaults.set(refireSeconds, forKey: Keys.refireSeconds) } }
    public var damagePerHit: Double { didSet { defaults.set(damagePerHit, forKey: Keys.damagePerHit) } }
    public var powerAtWreck: Double { didSet { defaults.set(powerAtWreck, forKey: Keys.powerAtWreck) } }
    public var rutWearRate: Double { didSet { defaults.set(rutWearRate, forKey: Keys.rutWearRate) } }
    public var rutGrip: Double { didSet { defaults.set(rutGrip, forKey: Keys.rutGrip) } }
    public var rutDrive: Double { didSet { defaults.set(rutDrive, forKey: Keys.rutDrive) } }
    public var bermGrab: Double { didSet { defaults.set(bermGrab, forKey: Keys.bermGrab) } }
    public var bermDrive: Double { didSet { defaults.set(bermDrive, forKey: Keys.bermDrive) } }
    public var bermHold: Double { didSet { defaults.set(bermHold, forKey: Keys.bermHold) } }
    public var insideBermDrive: Double { didSet { defaults.set(insideBermDrive, forKey: Keys.insideBermDrive) } }
    public var insideBermHold: Double { didSet { defaults.set(insideBermHold, forKey: Keys.insideBermHold) } }
    public var insideBermSteer: Double { didSet { defaults.set(insideBermSteer, forKey: Keys.insideBermSteer) } }
    public var bermBowlSlope: Double { didSet { defaults.set(bermBowlSlope, forKey: Keys.bermBowlSlope) } }
    public var bermBowlWidth: Double { didSet { defaults.set(bermBowlWidth, forKey: Keys.bermBowlWidth) } }
    public var bermBowlCurve: Double { didSet { defaults.set(bermBowlCurve, forKey: Keys.bermBowlCurve) } }
    public var bermBowlSpeed: Double { didSet { defaults.set(bermBowlSpeed, forKey: Keys.bermBowlSpeed) } }
    public var bermSquish: Double { didSet { defaults.set(bermSquish, forKey: Keys.bermSquish) } }
    public var bermBowlCarve: Double { didSet { defaults.set(bermBowlCarve, forKey: Keys.bermBowlCarve) } }
    public var bermBowlReturn: Double { didSet { defaults.set(bermBowlReturn, forKey: Keys.bermBowlReturn) } }
    public var bermPocketReturn: Double { didSet { defaults.set(bermPocketReturn, forKey: Keys.bermPocketReturn) } }
    public var bermPump: Double { didSet { defaults.set(bermPump, forKey: Keys.bermPump) } }
    public var impactSoak: Double { didSet { defaults.set(impactSoak, forKey: Keys.impactSoak) } }
    public var impactSoft: Double { didSet { defaults.set(impactSoft, forKey: Keys.impactSoft) } }
    public var impactHard: Double { didSet { defaults.set(impactHard, forKey: Keys.impactHard) } }
    public var shipWeight: Double { didSet { defaults.set(shipWeight, forKey: Keys.shipWeight) } }
    public var railHold: Double { didSet { defaults.set(railHold, forKey: Keys.railHold) } }
    public var railScrape: Double { didSet { defaults.set(railScrape, forKey: Keys.railScrape) } }
    public var kickerLaunch: Double { didSet { defaults.set(kickerLaunch, forKey: Keys.kickerLaunch) } }
    public var kickerDrive: Double { didSet { defaults.set(kickerDrive, forKey: Keys.kickerDrive) } }
    public var counterTurnBoostDuration: Double { didSet { defaults.set(counterTurnBoostDuration, forKey: Keys.counterTurnBoostDuration) } }
    public var onlineFrameRate: Int { didSet { defaults.set(onlineFrameRate, forKey: Keys.onlineFrameRate) } }
    public var raceSpeed: Double { didSet { defaults.set(raceSpeed, forKey: Keys.raceSpeed) } }
    /// Host-only: online tables read this, not `raceSpeed` (solo stays slower
    /// by default). Its own key so a solo slider does not drag online down.
    public var onlineRaceSpeed: Double { didSet { defaults.set(onlineRaceSpeed, forKey: Keys.onlineRaceSpeed) } }
    public var sprintStraights: Bool { didSet { defaults.set(sprintStraights, forKey: Keys.sprintStraights) } }
    public var jumpGuidance: Double { didSet { defaults.set(jumpGuidance, forKey: Keys.jumpGuidance) } }
    public var jumpGuidanceReach: Double { didSet { defaults.set(jumpGuidanceReach, forKey: Keys.jumpGuidanceReach) } }
    public var repairPerRace: Double { didSet { defaults.set(repairPerRace, forKey: Keys.repairPerRace) } }
    public var startHealthFloor: Double { didSet { defaults.set(startHealthFloor, forKey: Keys.startHealthFloor) } }
    public var lapRepair: Double { didSet { defaults.set(lapRepair, forKey: Keys.lapRepair) } }
    public var selfRepairRate: Double { didSet { defaults.set(selfRepairRate, forKey: Keys.selfRepairRate) } }
    public var limitedFuel: Bool { didSet { defaults.set(limitedFuel, forKey: Keys.limitedFuel) } }
    public var fuelCoastRegen: Bool { didSet { defaults.set(fuelCoastRegen, forKey: Keys.fuelCoastRegen) } }
    public var fuelLapTopUp: Bool { didSet { defaults.set(fuelLapTopUp, forKey: Keys.fuelLapTopUp) } }

    private enum Keys {
        static let trackID = "warble.trackID"
        // laps5 (2026-12-22): the default goes back to Auto, now two to seven
        // laps by length, for players who had the fixed two saved under laps4.
        // shipScale5 (2026-12-21): the now physical ship size.
        static let laps = "warble.laps5"
        static let races = "warble.races2"
        static let rivalCount = "warble.rivalCount3"
        static let rivalPace = "warble.rivalPace2"
        static let glideStart = "warble.glideStart2"
        static let glideBuildup = "warble.glideBuildup1"
        static let glideMode = "warble.glideMode1"
        static let glideMode3D = "warble.glideMode3D2"
        static let jumpFloat = "warble.jumpFloat2"
        static let airTurn = "warble.airTurn1"
        static let bermFaceGrip = "warble.bermFaceGrip2"
        static let bumpStyle = "warble.bumpStyle1"
        static let edgeBumpers = "warble.edgeBumpers2"
        static let thrustPressure = "warble.thrustPressure1"
        static let trailSpeed = "warble.trailSpeed1"
        static let trailBoost = "warble.trailBoost1"
        static let terminalSpeed = "warble.terminalSpeed5"
        static let turnRate = "warble.turnRate4"
        static let friction = "warble.friction4"
        static let shipScale = "warble.shipScale5"
        static let hullDamage = "warble.hullDamage3"
        static let crashOutMode = "warble.crashOutMode1"
        static let crashOutWallSpeed = "warble.crashOutWallSpeed4"
        static let crashOutShipSpeed = "warble.crashOutShipSpeed3"
        static let wreckAtFullDamage = "warble.wreckAtFullDamage2"
        static let refireSeconds = "warble.refireSeconds2"
        static let drift = "warble.drift.v4"
        // carveEdgeBuild2 / carveScrub2 (2026-12-22): the 0.1 carve defaults
        // reach players who had 1.1 and 1.2 saved.
        static let carveEdgeBuild = "warble.carveEdgeBuild3"
        static let carveScrub = "warble.carveScrub3"
        // Suffixed whenever a default moves, so a saved value from before
        // cannot mask the new one.
        static let glanceBounce = "warble.glanceBounce4"
        static let headOnBounce = "warble.headOnBounce4"
        static let glanceAngle = "warble.glanceAngle1"
        static let headOnSpeedKept = "warble.headOnSpeedKept1"
        static let bendPerHit = "warble.bendPerHit4"
        static let damagePerHit = "warble.damagePerHit4"
        static let powerAtWreck = "warble.powerAtWreck4"
        static let rutWearRate = "warble.rutWearRate3"
        static let rutGrip = "warble.rutGrip3"
        static let rutDrive = "warble.rutDrive2"
        static let bermGrab = "warble.bermGrab5"
        static let bermDrive = "warble.bermDrive5"
        static let bermHold = "warble.bermHold5"
        static let insideBermDrive = "warble.insideBermDrive2"
        static let insideBermHold = "warble.insideBermHold3"
        static let insideBermSteer = "warble.insideBermSteer3"
        static let bermBowlSlope = "warble.bermBowlSlope2"
        static let bermBowlWidth = "warble.bermBowlWidth3"
        static let bermBowlCurve = "warble.bermBowlCurve1"
        static let bermBowlSpeed = "warble.bermBowlSpeed1"
        static let bermSquish = "warble.bermSquish1"
        // 2: from sim 98 the carve only bleeds a corner's drop (20).
        static let bermBowlCarve = "warble.bermBowlCarve2"
        static let bermBowlReturn = "warble.bermBowlReturn1"
        static let bermPocketReturn = "warble.bermPocketReturn1"
        static let bermPump = "warble.bermPump2"
        static let impactSoak = "warble.impactSoak1"
        static let impactSoft = "warble.impactSoft1"
        static let impactHard = "warble.impactHard1"
        static let shipWeight = "warble.shipWeight1"
        static let railHold = "warble.railHold1"
        static let railScrape = "warble.railScrape2"
        static let kickerLaunch = "warble.kickerLaunch4"
        static let kickerDrive = "warble.kickerDrive3"
        static let counterTurnBoostDuration = "warble.counterTurnBoostDuration3"
        static let onlineFrameRate = "warble.onlineFrameRate1"
        static let raceSpeed = "warble.raceSpeed1"
        static let onlineRaceSpeed = "warble.onlineRaceSpeed1"
        static let sprintStraights = "warble.sprintStraights1"
        static let jumpGuidance = "warble.jumpGuidance1"
        static let jumpGuidanceReach = "warble.jumpGuidanceReach1"
        static let repairPerRace = "warble.repairPerRace2"
        static let startHealthFloor = "warble.startHealthFloor2"
        static let lapRepair = "warble.lapRepair2"
        static let selfRepairRate = "warble.selfRepairRate2"
        static let limitedFuel = "warble.limitedFuel1"
        static let fuelCoastRegen = "warble.fuelCoastRegen1"
        static let fuelLapTopUp = "warble.fuelLapTopUp1"
    }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        iceSlide = defaults.object(forKey: "warble.iceSlide") as? Bool ?? true
        let fallback = TrackTuningSnapshot.defaults
        func read(_ key: String, _ value: Double) -> Double {
            defaults.object(forKey: key) as? Double ?? value
        }
        let savedTrack = defaults.string(forKey: Keys.trackID) ?? fallback.trackID
        trackID = TrackCatalog.contains(savedTrack) ? savedTrack : fallback.trackID
        laps = defaults.object(forKey: Keys.laps) as? Int ?? fallback.laps
        races = defaults.object(forKey: Keys.races) as? Int ?? fallback.races
        rivalCount = defaults.object(forKey: Keys.rivalCount) as? Int ?? fallback.rivalCount
        rivalPace = read(Keys.rivalPace, fallback.rivalPace)
        glideStart = TrackTuningSnapshot.clamped(read(Keys.glideStart, GlideMode.stockStart), to: GlideMode.startRange, fallback: GlideMode.stockStart)
        glideBuildup = TrackTuningSnapshot.clamped(read(Keys.glideBuildup, 1), to: GlideMode.buildupRange, fallback: 1)
        view3D = defaults.bool(forKey: "warble.view3D")
        glideMode = Self.flight(defaults, view3D: defaults.bool(forKey: "warble.view3D"))
        jumpFloat = TrackTuningSnapshot.clamped(read(Keys.jumpFloat, TrackTuningSnapshot.defaultJumpFloat), to: TrackTuningSnapshot.jumpFloatRange, fallback: TrackTuningSnapshot.defaultJumpFloat)
        airTurn = TrackTuningSnapshot.clamped(read(Keys.airTurn, TrackTuningSnapshot.defaultAirTurn), to: TrackTuningSnapshot.airTurnRange, fallback: TrackTuningSnapshot.defaultAirTurn)
        bermFaceGrip = TrackTuningSnapshot.clamped(read(Keys.bermFaceGrip, TrackTuningSnapshot.defaultBermFaceGrip), to: TrackTuningSnapshot.bermFaceGripRange, fallback: TrackTuningSnapshot.defaultBermFaceGrip)
        bumpStyle = BumpStyle(rawValue: defaults.integer(forKey: Keys.bumpStyle)) ?? .stock
        edgeBumpers = defaults.object(forKey: Keys.edgeBumpers) as? Bool ?? false
        thrustPressure = TrackTuningSnapshot.clamped(read(Keys.thrustPressure, TrackTuningSnapshot.defaultThrustPressure), to: TrackTuningSnapshot.thrustPressureRange, fallback: TrackTuningSnapshot.defaultThrustPressure)
        trailSpeed = TrackTuningSnapshot.clamped(read(Keys.trailSpeed, TrackTuningSnapshot.defaultTrailSpeed), to: TrackTuningSnapshot.trailSpeedRange, fallback: TrackTuningSnapshot.defaultTrailSpeed)
        trailBoost = TrackTuningSnapshot.clamped(read(Keys.trailBoost, TrackTuningSnapshot.defaultTrailBoost), to: TrackTuningSnapshot.trailBoostRange, fallback: TrackTuningSnapshot.defaultTrailBoost)
        terminalSpeed = TrackTuningSnapshot.clampedTerminalSpeed(read(Keys.terminalSpeed, fallback.terminalSpeed))
        turnRate = read(Keys.turnRate, fallback.turnRate)
        friction = read(Keys.friction, fallback.friction)
        shipScale = TrackTuningSnapshot.clamped(read(Keys.shipScale, fallback.shipScale), to: TrackTuningSnapshot.shipScaleRange, fallback: fallback.shipScale)
        hullDamage = defaults.object(forKey: Keys.hullDamage) as? Bool ?? fallback.hullDamage
        crashOutMode = defaults.object(forKey: Keys.crashOutMode) as? Bool ?? fallback.crashOutMode
        crashOutWallSpeed = read(Keys.crashOutWallSpeed, fallback.crashOutWallSpeed)
        crashOutShipSpeed = read(Keys.crashOutShipSpeed, fallback.crashOutShipSpeed)
        wreckAtFullDamage = defaults.object(forKey: Keys.wreckAtFullDamage) as? Bool ?? fallback.wreckAtFullDamage
        refireSeconds = read(Keys.refireSeconds, fallback.refireSeconds)
        drift = read(Keys.drift, fallback.drift)
        carveEdgeBuild = TrackTuningSnapshot.clamped(read(Keys.carveEdgeBuild, fallback.carveEdgeBuild), to: TrackTuningSnapshot.carveEdgeBuildRange, fallback: fallback.carveEdgeBuild)
        carveScrub = TrackTuningSnapshot.clamped(read(Keys.carveScrub, fallback.carveScrub), to: TrackTuningSnapshot.carveScrubRange, fallback: fallback.carveScrub)
        glanceBounce = read(Keys.glanceBounce, fallback.glanceBounce)
        headOnBounce = read(Keys.headOnBounce, fallback.headOnBounce)
        glanceAngle = read(Keys.glanceAngle, fallback.glanceAngle)
        headOnSpeedKept = read(Keys.headOnSpeedKept, fallback.headOnSpeedKept)
        bendPerHit = read(Keys.bendPerHit, fallback.bendPerHit)
        damagePerHit = read(Keys.damagePerHit, fallback.damagePerHit)
        powerAtWreck = read(Keys.powerAtWreck, fallback.powerAtWreck)
        rutWearRate = read(Keys.rutWearRate, fallback.rutWearRate)
        rutGrip = read(Keys.rutGrip, fallback.rutGrip)
        rutDrive = read(Keys.rutDrive, fallback.rutDrive)
        bermGrab = read(Keys.bermGrab, fallback.bermGrab)
        bermDrive = read(Keys.bermDrive, fallback.bermDrive)
        bermHold = read(Keys.bermHold, fallback.bermHold)
        insideBermDrive = read(Keys.insideBermDrive, fallback.insideBermDrive)
        insideBermHold = read(Keys.insideBermHold, fallback.insideBermHold)
        insideBermSteer = read(Keys.insideBermSteer, fallback.insideBermSteer)
        bermBowlSlope = read(Keys.bermBowlSlope, fallback.bermBowlSlope)
        bermBowlWidth = read(Keys.bermBowlWidth, fallback.bermBowlWidth)
        bermBowlCurve = TrackTuningSnapshot.clamped(read(Keys.bermBowlCurve, fallback.bermBowlCurve), to: TrackTuningSnapshot.bermBowlCurveRange, fallback: fallback.bermBowlCurve)
        bermBowlSpeed = TrackTuningSnapshot.clamped(read(Keys.bermBowlSpeed, fallback.bermBowlSpeed), to: TrackTuningSnapshot.bermBowlSpeedRange, fallback: fallback.bermBowlSpeed)
        bermSquish = TrackTuningSnapshot.clamped(read(Keys.bermSquish, fallback.bermSquish), to: TrackTuningSnapshot.bermSquishRange, fallback: fallback.bermSquish)
        bermBowlCarve = TrackTuningSnapshot.clamped(read(Keys.bermBowlCarve, fallback.bermBowlCarve), to: TrackTuningSnapshot.bermBowlCarveRange, fallback: fallback.bermBowlCarve)
        bermBowlReturn = TrackTuningSnapshot.clamped(read(Keys.bermBowlReturn, fallback.bermBowlReturn), to: TrackTuningSnapshot.bermBowlReturnRange, fallback: fallback.bermBowlReturn)
        bermPocketReturn = TrackTuningSnapshot.clamped(read(Keys.bermPocketReturn, fallback.bermPocketReturn), to: TrackTuningSnapshot.bermPocketReturnRange, fallback: fallback.bermPocketReturn)
        bermPump = TrackTuningSnapshot.clamped(read(Keys.bermPump, fallback.bermPump), to: TrackTuningSnapshot.bermPumpRange, fallback: fallback.bermPump)
        impactSoak = TrackTuningSnapshot.clamped(read(Keys.impactSoak, fallback.impactSoak), to: TrackTuningSnapshot.impactSoakRange, fallback: fallback.impactSoak)
        impactSoft = TrackTuningSnapshot.clamped(read(Keys.impactSoft, fallback.impactSoft), to: TrackTuningSnapshot.impactSoftRange, fallback: fallback.impactSoft)
        impactHard = TrackTuningSnapshot.clamped(read(Keys.impactHard, fallback.impactHard), to: TrackTuningSnapshot.impactHardRange, fallback: fallback.impactHard)
        shipWeight = read(Keys.shipWeight, fallback.shipWeight)
        railHold = read(Keys.railHold, fallback.railHold)
        railScrape = read(Keys.railScrape, fallback.railScrape)
        kickerLaunch = read(Keys.kickerLaunch, fallback.kickerLaunch)
        kickerDrive = read(Keys.kickerDrive, fallback.kickerDrive)
        counterTurnBoostDuration = read(Keys.counterTurnBoostDuration, fallback.counterTurnBoostDuration)
        onlineFrameRate = OnlineFrameRate.clamped(defaults.object(forKey: Keys.onlineFrameRate) as? Int ?? fallback.onlineFrameRate)
        raceSpeed = TrackTuningSnapshot.clampedRaceSpeed(read(Keys.raceSpeed, fallback.raceSpeed))
        onlineRaceSpeed = TrackTuningSnapshot.clampedRaceSpeed(
            read(Keys.onlineRaceSpeed, TrackTuningSnapshot.defaultOnlineRaceSpeed)
        )
        sprintStraights = defaults.object(forKey: Keys.sprintStraights) as? Bool ?? fallback.sprintStraights
        jumpGuidance = TrackTuningSnapshot.clampedJumpGuidance(read(Keys.jumpGuidance, fallback.jumpGuidance))
        jumpGuidanceReach = TrackTuningSnapshot.clampedJumpGuidanceReach(read(Keys.jumpGuidanceReach, fallback.jumpGuidanceReach))
        repairPerRace = TrackTuningSnapshot.clamped(read(Keys.repairPerRace, fallback.repairPerRace), to: TrackTuningSnapshot.repairPerRaceRange, fallback: fallback.repairPerRace)
        startHealthFloor = TrackTuningSnapshot.clamped(read(Keys.startHealthFloor, fallback.startHealthFloor), to: TrackTuningSnapshot.startHealthFloorRange, fallback: fallback.startHealthFloor)
        lapRepair = TrackTuningSnapshot.clamped(read(Keys.lapRepair, fallback.lapRepair), to: TrackTuningSnapshot.lapRepairRange, fallback: fallback.lapRepair)
        selfRepairRate = TrackTuningSnapshot.clamped(read(Keys.selfRepairRate, fallback.selfRepairRate), to: TrackTuningSnapshot.selfRepairRateRange, fallback: fallback.selfRepairRate)
        limitedFuel = defaults.object(forKey: Keys.limitedFuel) as? Bool ?? fallback.limitedFuel
        fuelCoastRegen = defaults.object(forKey: Keys.fuelCoastRegen) as? Bool ?? fallback.fuelCoastRegen
        fuelLapTopUp = defaults.object(forKey: Keys.fuelLapTopUp) as? Bool ?? fallback.fuelLapTopUp
    }

    /// The garage setup with the host's online speed substituted for solo.
    public var onlineSnapshot: TrackTuningSnapshot {
        var setup = snapshot
        setup.raceSpeed = onlineRaceSpeed
        return setup
    }

    public var snapshot: TrackTuningSnapshot {
        TrackTuningSnapshot(
            trackID: trackID,
            laps: laps,
            races: races,
            rivalCount: rivalCount,
            rivalPace: rivalPace,
            glideMode: glideMode,
            glideStart: glideMode == nil ? nil : glideStart,
            glideBuildup: glideMode == nil ? nil : glideBuildup,
            terminalSpeed: terminalSpeed,
            turnRate: turnRate,
            friction: friction,
            shipScale: shipScale,
            drift: drift,
            carveEdgeBuild: carveEdgeBuild,
            carveScrub: carveScrub,
            glanceBounce: glanceBounce,
            headOnBounce: headOnBounce,
            glanceAngle: glanceAngle,
            headOnSpeedKept: headOnSpeedKept,
            bendPerHit: bendPerHit,
            hullDamage: hullDamage,
            crashOutMode: crashOutMode,
            crashOutWallSpeed: crashOutWallSpeed,
            crashOutShipSpeed: crashOutShipSpeed,
            wreckAtFullDamage: wreckAtFullDamage,
            refireSeconds: refireSeconds,
            damagePerHit: damagePerHit,
            powerAtWreck: powerAtWreck,
            rutWearRate: rutWearRate,
            rutGrip: rutGrip,
            rutDrive: rutDrive,
            bermGrab: bermGrab,
            bermDrive: bermDrive,
            bermHold: bermHold,
            insideBermDrive: insideBermDrive,
            insideBermHold: insideBermHold,
            insideBermSteer: insideBermSteer,
            bermBowlSlope: bermBowlSlope,
            bermBowlWidth: bermBowlWidth,
            bermBowlCurve: bermBowlCurve,
            bermBowlSpeed: bermBowlSpeed,
            bermSquish: bermSquish,
            bermBowlCarve: bermBowlCarve,
            bermBowlReturn: bermBowlReturn,
            bermPocketReturn: bermPocketReturn,
            bermPump: bermPump,
            impactSoak: impactSoak,
            impactSoft: impactSoft,
            impactHard: impactHard,
            shipWeight: shipWeight,
            railHold: railHold,
            railScrape: railScrape,
            kickerLaunch: kickerLaunch,
            kickerDrive: kickerDrive,
            counterTurnBoostDuration: counterTurnBoostDuration,
            onlineFrameRate: onlineFrameRate,
            raceSpeed: raceSpeed,
            sprintStraights: sprintStraights,
            jumpGuidance: jumpGuidance,
            jumpGuidanceReach: jumpGuidanceReach,
            repairPerRace: repairPerRace,
            startHealthFloor: startHealthFloor,
            lapRepair: lapRepair,
            selfRepairRate: selfRepairRate,
            limitedFuel: limitedFuel,
            fuelCoastRegen: fuelCoastRegen,
            fuelLapTopUp: fuelLapTopUp,
            jumpFloat: jumpFloat == TrackTuningSnapshot.defaultJumpFloat ? nil : jumpFloat,
            airTurn: airTurn == TrackTuningSnapshot.defaultAirTurn ? nil : airTurn,
            bermFaceGrip: bermFaceGrip == TrackTuningSnapshot.defaultBermFaceGrip ? nil : bermFaceGrip,
            bumpStyle: bumpStyle == .stock ? nil : bumpStyle.rawValue,
            openEdges: edgeBumpers ? nil : true,
            thrustPressure: thrustPressure > 0 ? thrustPressure : nil,
            trailSpeed: trailSpeed == TrackTuningSnapshot.defaultTrailSpeed ? nil : trailSpeed,
            trailBoost: trailBoost == TrackTuningSnapshot.defaultTrailBoost ? nil : trailBoost
        )
    }

    /// Back to the defaults, keeping the track the pilot picked.
    public func reset() {
        let fallback = TrackTuningSnapshot.defaults
        iceSlide = true
        laps = fallback.laps
        races = fallback.races
        rivalCount = fallback.rivalCount
        rivalPace = fallback.rivalPace
        glideMode = view3D ? .float : nil
        jumpFloat = TrackTuningSnapshot.defaultJumpFloat
        airTurn = TrackTuningSnapshot.defaultAirTurn
        bermFaceGrip = TrackTuningSnapshot.defaultBermFaceGrip
        bumpStyle = .stock
        edgeBumpers = false
        thrustPressure = TrackTuningSnapshot.defaultThrustPressure
        trailSpeed = TrackTuningSnapshot.defaultTrailSpeed
        trailBoost = TrackTuningSnapshot.defaultTrailBoost
        glideStart = GlideMode.stockStart
        glideBuildup = 1
        terminalSpeed = fallback.terminalSpeed
        turnRate = fallback.turnRate
        friction = fallback.friction
        shipScale = fallback.shipScale
        drift = fallback.drift
        carveEdgeBuild = fallback.carveEdgeBuild
        carveScrub = fallback.carveScrub
        glanceBounce = fallback.glanceBounce
        headOnBounce = fallback.headOnBounce
        glanceAngle = fallback.glanceAngle
        headOnSpeedKept = fallback.headOnSpeedKept
        bendPerHit = fallback.bendPerHit
        hullDamage = fallback.hullDamage
        crashOutMode = fallback.crashOutMode
        crashOutWallSpeed = fallback.crashOutWallSpeed
        crashOutShipSpeed = fallback.crashOutShipSpeed
        wreckAtFullDamage = fallback.wreckAtFullDamage
        refireSeconds = fallback.refireSeconds
        damagePerHit = fallback.damagePerHit
        powerAtWreck = fallback.powerAtWreck
        rutWearRate = fallback.rutWearRate
        rutGrip = fallback.rutGrip
        rutDrive = fallback.rutDrive
        bermGrab = fallback.bermGrab
        bermDrive = fallback.bermDrive
        bermHold = fallback.bermHold
        insideBermDrive = fallback.insideBermDrive
        insideBermHold = fallback.insideBermHold
        insideBermSteer = fallback.insideBermSteer
        bermBowlSlope = fallback.bermBowlSlope
        bermBowlWidth = fallback.bermBowlWidth
        bermBowlCurve = fallback.bermBowlCurve
        bermBowlSpeed = fallback.bermBowlSpeed
        bermSquish = fallback.bermSquish
        bermBowlCarve = fallback.bermBowlCarve
        bermBowlReturn = fallback.bermBowlReturn
        bermPocketReturn = fallback.bermPocketReturn
        bermPump = fallback.bermPump
        impactSoak = fallback.impactSoak
        impactSoft = fallback.impactSoft
        impactHard = fallback.impactHard
        shipWeight = fallback.shipWeight
        railHold = fallback.railHold
        railScrape = fallback.railScrape
        kickerLaunch = fallback.kickerLaunch
        kickerDrive = fallback.kickerDrive
        counterTurnBoostDuration = fallback.counterTurnBoostDuration
        onlineFrameRate = fallback.onlineFrameRate
        raceSpeed = fallback.raceSpeed
        onlineRaceSpeed = TrackTuningSnapshot.defaultOnlineRaceSpeed
        sprintStraights = fallback.sprintStraights
        jumpGuidance = fallback.jumpGuidance
        jumpGuidanceReach = fallback.jumpGuidanceReach
        repairPerRace = fallback.repairPerRace
        startHealthFloor = fallback.startHealthFloor
        lapRepair = fallback.lapRepair
        selfRepairRate = fallback.selfRepairRate
        limitedFuel = fallback.limitedFuel
        fuelCoastRegen = fallback.fuelCoastRegen
        fuelLapTopUp = fallback.fuelLapTopUp
    }
}

/// Bumping samples to try (Ian 2026-12-27: "bumping should be more of a part
/// of the game... shoulder somebody and position yourself"). Solo only until
/// one is picked; online flies stock.
public enum BumpStyle: Int, CaseIterable, Sendable {
    case stock, shoulder, bully, grapple, bumper

    public var title: String {
        switch self {
        case .stock: "Stock"
        case .shoulder: "Shoulder"
        case .bully: "Bully"
        case .grapple: "Grapple"
        case .bumper: "Bumper"
        }
    }

    public var detail: String {
        switch self {
        case .stock: "As it is now: a soft touch leans, a hard one knocks and spins."
        case .shoulder: "Burn with your nose into a rival and you move them; they have to burn back to hold. Touches stay leans up to a higher speed, so less spin."
        case .bully: "Shoulder, harder: the one burning in counts five times as heavy, and a shove on a rear corner turns them from a light touch."
        case .grapple: "Hulls stick: sliding past drags you together, so side by side you carry each other and have to steer out."
        case .bumper: "Every touch bounces, even a slow one. No leaning: you ping off each other."
        }
    }

    func apply(to c: inout TrackConfiguration) {
        switch self {
        case .stock: break
        case .shoulder:
            c.shipBrace = 2; c.shipLeanRate = 18; c.shipSpinSoft = 0.45; c.shipSpinHard = 1.1
        case .bully:
            c.shipBrace = 4; c.shipLeanRate = 24; c.shipSpinSoft = 0.45; c.shipSpinHard = 1.1
            c.shipRearSpinSoft = 0.06; c.shipRearSpinHard = 0.35
        case .grapple:
            c.shipBrace = 1; c.shipLeanRate = 14; c.shipPaintDrag = 8; c.shipSpinSoft = 0.45; c.shipSpinHard = 1.1
        case .bumper:
            c.shipLeanBounce = 0.9; c.shipLeanRate = 240
        }
    }
}
