import Foundation
import Observation

/// Everything a race is set up with, as plain values.
public struct TrackTuningSnapshot: Equatable, Sendable, Codable {
    public var trackID: String
    /// Laps to race; `autoLaps` (0) picks them from the track's length.
    public var laps: Int
    /// Races in a Grand Prix; one is a plain race.
    public var races: Int
    public var rivalCount: Int
    public var rivalPace: Double
    public var terminalSpeed: Double
    /// Radians per second at full lock, for every ship on the grid.
    public var turnRate: Double
    /// How hard drag reels a ship back to cruise speed above it.
    public var friction: Double
    /// Cosmetic hull size on screen. Purely visual — collision geometry
    /// always uses `TrackConfiguration.shipRadius`, unaffected by this.
    public var shipScale: Double
    /// How hard the nose drags the ship's path round, 0 for pure ice. The
    /// tail may hang out further than the nose before grip catches it.
    public var drift: Double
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
    /// How hard a berm holds a riding ship against itself.
    public var bermHold: Double
    /// Extra speed the inside (cyan) berm hands a ship riding its line.
    public var insideBermDrive: Double
    /// How hard the inside berm stops a ship drifting wide off its line.
    public var insideBermHold: Double
    /// How fast the inside berm swings a ship's travel onto its line.
    public var insideBermSteer: Double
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
    /// The host's pick rides seating and GO; solo ignores it.
    public var onlineFrameRate: Int = OnlineFrameRate.defaultValue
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

    public init(
        trackID: String = TrackCatalog.defaultID,
        laps: Int = TrackTuningSnapshot.autoLaps,
        races: Int = 10,
        rivalCount: Int = 9,
        rivalPace: Double = 3.0,
        terminalSpeed: Double = TrackTuningSnapshot.defaultTerminalSpeed,
        turnRate: Double = 4.0,
        friction: Double = 0.5,
        shipScale: Double = 1.85,
        drift: Double = 0.15,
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
        bermHold: Double = 0.8,
        insideBermDrive: Double = 0.2,
        insideBermHold: Double = 13.5,
        insideBermSteer: Double = 6.5,
        railHold: Double = 0.2,
        railScrape: Double = 0.5,
        kickerLaunch: Double = 0.55,
        kickerDrive: Double = 0.14,
        counterTurnBoostDuration: Double = 0.9,
        onlineFrameRate: Int = OnlineFrameRate.defaultValue,
        raceSpeed: Double = TrackTuningSnapshot.defaultRaceSpeed,
        sprintStraights: Bool = true,
        jumpGuidance: Double = TrackTuningSnapshot.defaultJumpGuidance,
        jumpGuidanceReach: Double = TrackTuningSnapshot.defaultJumpGuidanceReach
    ) {
        self.trackID = trackID
        self.laps = laps
        self.races = races
        self.rivalCount = rivalCount
        self.rivalPace = rivalPace
        self.terminalSpeed = terminalSpeed
        self.turnRate = turnRate
        self.friction = friction
        self.shipScale = shipScale
        self.drift = drift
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
    }

    /// A light pull along a jump's curve. 14 (build 150) dragged ships into
    /// the far wall; 1.5 keeps race times within about 5% of build 149.
    public static let defaultJumpGuidance = 1.5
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

    public static let defaultRaceSpeed = 0.7
    public static let raceSpeedRange: ClosedRange<Double> = 0.5 ... 1.0

    public static func clampedRaceSpeed(_ value: Double) -> Double {
        guard value.isFinite else { return defaultRaceSpeed }
        return min(max(value, raceSpeedRange.lowerBound), raceSpeedRange.upperBound)
    }

    public static let defaults = TrackTuningSnapshot()

    public var track: TrackGeometry { TrackCatalog.track(id: trackID) }

    /// The laps setting that means "by the track's length".
    public static let autoLaps = 0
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
        configuration.driftGrip = drift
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
        return configuration
    }
}

/// The race setup, persisted.
@MainActor
@Observable
public final class TrackTuningStore {
    @ObservationIgnored private let defaults: UserDefaults

    public var trackID: String { didSet { defaults.set(trackID, forKey: Keys.trackID) } }
    public var laps: Int { didSet { defaults.set(laps, forKey: Keys.laps) } }
    public var races: Int { didSet { defaults.set(races, forKey: Keys.races) } }
    public var rivalCount: Int { didSet { defaults.set(rivalCount, forKey: Keys.rivalCount) } }
    public var rivalPace: Double { didSet { defaults.set(rivalPace, forKey: Keys.rivalPace) } }
    public var terminalSpeed: Double { didSet { defaults.set(terminalSpeed, forKey: Keys.terminalSpeed) } }
    public var turnRate: Double { didSet { defaults.set(turnRate, forKey: Keys.turnRate) } }
    public var friction: Double { didSet { defaults.set(friction, forKey: Keys.friction) } }
    public var shipScale: Double { didSet { defaults.set(shipScale, forKey: Keys.shipScale) } }
    public var drift: Double { didSet { defaults.set(drift, forKey: Keys.drift) } }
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
    public var railHold: Double { didSet { defaults.set(railHold, forKey: Keys.railHold) } }
    public var railScrape: Double { didSet { defaults.set(railScrape, forKey: Keys.railScrape) } }
    public var kickerLaunch: Double { didSet { defaults.set(kickerLaunch, forKey: Keys.kickerLaunch) } }
    public var kickerDrive: Double { didSet { defaults.set(kickerDrive, forKey: Keys.kickerDrive) } }
    public var counterTurnBoostDuration: Double { didSet { defaults.set(counterTurnBoostDuration, forKey: Keys.counterTurnBoostDuration) } }
    public var onlineFrameRate: Int { didSet { defaults.set(onlineFrameRate, forKey: Keys.onlineFrameRate) } }
    public var raceSpeed: Double { didSet { defaults.set(raceSpeed, forKey: Keys.raceSpeed) } }
    public var sprintStraights: Bool { didSet { defaults.set(sprintStraights, forKey: Keys.sprintStraights) } }
    public var jumpGuidance: Double { didSet { defaults.set(jumpGuidance, forKey: Keys.jumpGuidance) } }
    public var jumpGuidanceReach: Double { didSet { defaults.set(jumpGuidanceReach, forKey: Keys.jumpGuidanceReach) } }

    private enum Keys {
        static let trackID = "warble.trackID"
        static let laps = "warble.laps3"
        static let races = "warble.races2"
        static let rivalCount = "warble.rivalCount3"
        static let rivalPace = "warble.rivalPace2"
        static let terminalSpeed = "warble.terminalSpeed5"
        static let turnRate = "warble.turnRate4"
        static let friction = "warble.friction4"
        static let shipScale = "warble.shipScale4"
        static let hullDamage = "warble.hullDamage3"
        static let crashOutMode = "warble.crashOutMode1"
        static let crashOutWallSpeed = "warble.crashOutWallSpeed4"
        static let crashOutShipSpeed = "warble.crashOutShipSpeed3"
        static let wreckAtFullDamage = "warble.wreckAtFullDamage2"
        static let refireSeconds = "warble.refireSeconds2"
        static let drift = "warble.drift.v4"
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
        static let bermGrab = "warble.bermGrab4"
        static let bermDrive = "warble.bermDrive4"
        static let bermHold = "warble.bermHold3"
        static let insideBermDrive = "warble.insideBermDrive2"
        static let insideBermHold = "warble.insideBermHold2"
        static let insideBermSteer = "warble.insideBermSteer2"
        static let railHold = "warble.railHold1"
        static let railScrape = "warble.railScrape2"
        static let kickerLaunch = "warble.kickerLaunch4"
        static let kickerDrive = "warble.kickerDrive3"
        static let counterTurnBoostDuration = "warble.counterTurnBoostDuration3"
        static let onlineFrameRate = "warble.onlineFrameRate1"
        static let raceSpeed = "warble.raceSpeed1"
        static let sprintStraights = "warble.sprintStraights1"
        static let jumpGuidance = "warble.jumpGuidance1"
        static let jumpGuidanceReach = "warble.jumpGuidanceReach1"
    }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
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
        terminalSpeed = TrackTuningSnapshot.clampedTerminalSpeed(read(Keys.terminalSpeed, fallback.terminalSpeed))
        turnRate = read(Keys.turnRate, fallback.turnRate)
        friction = read(Keys.friction, fallback.friction)
        shipScale = read(Keys.shipScale, fallback.shipScale)
        hullDamage = defaults.object(forKey: Keys.hullDamage) as? Bool ?? fallback.hullDamage
        crashOutMode = defaults.object(forKey: Keys.crashOutMode) as? Bool ?? fallback.crashOutMode
        crashOutWallSpeed = read(Keys.crashOutWallSpeed, fallback.crashOutWallSpeed)
        crashOutShipSpeed = read(Keys.crashOutShipSpeed, fallback.crashOutShipSpeed)
        wreckAtFullDamage = defaults.object(forKey: Keys.wreckAtFullDamage) as? Bool ?? fallback.wreckAtFullDamage
        refireSeconds = read(Keys.refireSeconds, fallback.refireSeconds)
        drift = read(Keys.drift, fallback.drift)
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
        railHold = read(Keys.railHold, fallback.railHold)
        railScrape = read(Keys.railScrape, fallback.railScrape)
        kickerLaunch = read(Keys.kickerLaunch, fallback.kickerLaunch)
        kickerDrive = read(Keys.kickerDrive, fallback.kickerDrive)
        counterTurnBoostDuration = read(Keys.counterTurnBoostDuration, fallback.counterTurnBoostDuration)
        onlineFrameRate = OnlineFrameRate.clamped(defaults.object(forKey: Keys.onlineFrameRate) as? Int ?? fallback.onlineFrameRate)
        raceSpeed = TrackTuningSnapshot.clampedRaceSpeed(read(Keys.raceSpeed, fallback.raceSpeed))
        sprintStraights = defaults.object(forKey: Keys.sprintStraights) as? Bool ?? fallback.sprintStraights
        jumpGuidance = TrackTuningSnapshot.clampedJumpGuidance(read(Keys.jumpGuidance, fallback.jumpGuidance))
        jumpGuidanceReach = TrackTuningSnapshot.clampedJumpGuidanceReach(read(Keys.jumpGuidanceReach, fallback.jumpGuidanceReach))
    }

    public var snapshot: TrackTuningSnapshot {
        TrackTuningSnapshot(
            trackID: trackID,
            laps: laps,
            races: races,
            rivalCount: rivalCount,
            rivalPace: rivalPace,
            terminalSpeed: terminalSpeed,
            turnRate: turnRate,
            friction: friction,
            shipScale: shipScale,
            drift: drift,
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
            railHold: railHold,
            railScrape: railScrape,
            kickerLaunch: kickerLaunch,
            kickerDrive: kickerDrive,
            counterTurnBoostDuration: counterTurnBoostDuration,
            onlineFrameRate: onlineFrameRate,
            raceSpeed: raceSpeed,
            sprintStraights: sprintStraights,
            jumpGuidance: jumpGuidance,
            jumpGuidanceReach: jumpGuidanceReach
        )
    }

    /// Back to the defaults, keeping the track the pilot picked.
    public func reset() {
        let fallback = TrackTuningSnapshot.defaults
        laps = fallback.laps
        races = fallback.races
        rivalCount = fallback.rivalCount
        rivalPace = fallback.rivalPace
        terminalSpeed = fallback.terminalSpeed
        turnRate = fallback.turnRate
        friction = fallback.friction
        shipScale = fallback.shipScale
        drift = fallback.drift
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
        railHold = fallback.railHold
        railScrape = fallback.railScrape
        kickerLaunch = fallback.kickerLaunch
        kickerDrive = fallback.kickerDrive
        counterTurnBoostDuration = fallback.counterTurnBoostDuration
        onlineFrameRate = fallback.onlineFrameRate
        raceSpeed = fallback.raceSpeed
        sprintStraights = fallback.sprintStraights
        jumpGuidance = fallback.jumpGuidance
        jumpGuidanceReach = fallback.jumpGuidanceReach
    }
}
