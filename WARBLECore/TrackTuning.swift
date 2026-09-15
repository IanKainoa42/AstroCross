import Foundation
import Observation

/// Everything a race is set up with, as plain values.
public struct TrackTuningSnapshot: Equatable, Sendable, Codable {
    public var trackID: String
    public var laps: Int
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
    public var bendPerHit: Double
    /// Off, hits never cost hull and the hull bar is hidden.
    public var hullDamage: Bool
    public var damagePerHit: Double
    public var powerAtWreck: Double

    public init(
        trackID: String = TrackCatalog.defaultID,
        laps: Int = 3,
        rivalCount: Int = 3,
        rivalPace: Double = 1.1,
        terminalSpeed: Double = 2.4,
        turnRate: Double = 6.5,
        friction: Double = 15.0,
        shipScale: Double = 2.5,
        drift: Double = 0.15,
        glanceBounce: Double = 0.03,
        headOnBounce: Double = 0.8,
        bendPerHit: Double = 0.03,
        hullDamage: Bool = true,
        damagePerHit: Double = 0.08,
        powerAtWreck: Double = 0.43
    ) {
        self.trackID = trackID
        self.laps = laps
        self.rivalCount = rivalCount
        self.rivalPace = rivalPace
        self.terminalSpeed = terminalSpeed
        self.turnRate = turnRate
        self.friction = friction
        self.shipScale = shipScale
        self.drift = drift
        self.glanceBounce = glanceBounce
        self.headOnBounce = headOnBounce
        self.bendPerHit = bendPerHit
        self.hullDamage = hullDamage
        self.damagePerHit = damagePerHit
        self.powerAtWreck = powerAtWreck
    }

    public static let defaults = TrackTuningSnapshot()

    public var track: TrackGeometry { TrackCatalog.track(id: trackID) }

    public var configuration: TrackConfiguration {
        var configuration = TrackConfiguration()
        configuration.rivalCount = max(0, min(TrackEngine.maximumRivals, rivalCount))
        configuration.rivalPace = rivalPace
        configuration.terminalSpeed = terminalSpeed
        configuration.driftGrip = drift
        configuration.glanceRestitution = glanceBounce
        configuration.headOnRestitution = headOnBounce
        configuration.bendPerHit = bendPerHit
        configuration.torqueRate = turnRate
        configuration.dragRate = friction
        configuration.damagePerHit = hullDamage ? damagePerHit : 0
        configuration.powerAtWreck = powerAtWreck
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
    public var rivalCount: Int { didSet { defaults.set(rivalCount, forKey: Keys.rivalCount) } }
    public var rivalPace: Double { didSet { defaults.set(rivalPace, forKey: Keys.rivalPace) } }
    public var terminalSpeed: Double { didSet { defaults.set(terminalSpeed, forKey: Keys.terminalSpeed) } }
    public var turnRate: Double { didSet { defaults.set(turnRate, forKey: Keys.turnRate) } }
    public var friction: Double { didSet { defaults.set(friction, forKey: Keys.friction) } }
    public var shipScale: Double { didSet { defaults.set(shipScale, forKey: Keys.shipScale) } }
    public var drift: Double { didSet { defaults.set(drift, forKey: Keys.drift) } }
    public var glanceBounce: Double { didSet { defaults.set(glanceBounce, forKey: Keys.glanceBounce) } }
    public var headOnBounce: Double { didSet { defaults.set(headOnBounce, forKey: Keys.headOnBounce) } }
    public var bendPerHit: Double { didSet { defaults.set(bendPerHit, forKey: Keys.bendPerHit) } }
    public var hullDamage: Bool { didSet { defaults.set(hullDamage, forKey: Keys.hullDamage) } }
    public var damagePerHit: Double { didSet { defaults.set(damagePerHit, forKey: Keys.damagePerHit) } }
    public var powerAtWreck: Double { didSet { defaults.set(powerAtWreck, forKey: Keys.powerAtWreck) } }

    private enum Keys {
        static let trackID = "warble.trackID"
        static let laps = "warble.laps"
        static let rivalCount = "warble.rivalCount"
        static let rivalPace = "warble.rivalPace"
        static let terminalSpeed = "warble.terminalSpeed"
        static let turnRate = "warble.turnRate"
        static let friction = "warble.friction"
        static let shipScale = "warble.shipScale"
        static let hullDamage = "warble.hullDamage"
        static let drift = "warble.drift.v2"
        // Suffixed whenever a default moves, so a saved value from before
        // cannot mask the new one.
        static let glanceBounce = "warble.glanceBounce3"
        static let headOnBounce = "warble.headOnBounce3"
        static let bendPerHit = "warble.bendPerHit2"
        static let damagePerHit = "warble.damagePerHit"
        static let powerAtWreck = "warble.powerAtWreck"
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
        rivalCount = defaults.object(forKey: Keys.rivalCount) as? Int ?? fallback.rivalCount
        rivalPace = read(Keys.rivalPace, fallback.rivalPace)
        terminalSpeed = read(Keys.terminalSpeed, fallback.terminalSpeed)
        turnRate = read(Keys.turnRate, fallback.turnRate)
        friction = read(Keys.friction, fallback.friction)
        shipScale = read(Keys.shipScale, fallback.shipScale)
        hullDamage = defaults.object(forKey: Keys.hullDamage) as? Bool ?? fallback.hullDamage
        drift = read(Keys.drift, fallback.drift)
        glanceBounce = read(Keys.glanceBounce, fallback.glanceBounce)
        headOnBounce = read(Keys.headOnBounce, fallback.headOnBounce)
        bendPerHit = read(Keys.bendPerHit, fallback.bendPerHit)
        damagePerHit = read(Keys.damagePerHit, fallback.damagePerHit)
        powerAtWreck = read(Keys.powerAtWreck, fallback.powerAtWreck)
    }

    public var snapshot: TrackTuningSnapshot {
        TrackTuningSnapshot(
            trackID: trackID,
            laps: laps,
            rivalCount: rivalCount,
            rivalPace: rivalPace,
            terminalSpeed: terminalSpeed,
            turnRate: turnRate,
            friction: friction,
            shipScale: shipScale,
            drift: drift,
            glanceBounce: glanceBounce,
            headOnBounce: headOnBounce,
            bendPerHit: bendPerHit,
            hullDamage: hullDamage,
            damagePerHit: damagePerHit,
            powerAtWreck: powerAtWreck
        )
    }

    /// Back to the defaults, keeping the track the pilot picked.
    public func reset() {
        let fallback = TrackTuningSnapshot.defaults
        laps = fallback.laps
        rivalCount = fallback.rivalCount
        rivalPace = fallback.rivalPace
        terminalSpeed = fallback.terminalSpeed
        turnRate = fallback.turnRate
        friction = fallback.friction
        shipScale = fallback.shipScale
        drift = fallback.drift
        glanceBounce = fallback.glanceBounce
        headOnBounce = fallback.headOnBounce
        bendPerHit = fallback.bendPerHit
        hullDamage = fallback.hullDamage
        damagePerHit = fallback.damagePerHit
        powerAtWreck = fallback.powerAtWreck
    }
}
