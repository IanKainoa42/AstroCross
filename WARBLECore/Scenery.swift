import Foundation
import simd

/// What a track looks like past its rails: a sky and the landmarks hung in
/// it. Cosmetic only -- nothing in the engine reads it, so it never rides the
/// wire and two boards can't disagree about anything that matters.
public struct Scenery: Codable, Equatable, Sendable {
    /// The sky the whole track sits in.
    public enum Theme: String, Codable, CaseIterable, Sendable, Identifiable {
        case deepSpace, nebula, solar, frost, aurora, void
        case synthwave, toxic, crimson, abyss, dusk

        public var id: Self { self }

        /// The skies an undressed track may be handed. Pinned to the first
        /// six: drawing from `allCases` would re-sky every undressed track
        /// each time a theme is added.
        public static let generated: [Theme] = [.deepSpace, .nebula, .solar, .frost, .aurora, .void]

        public var title: String {
            switch self {
            case .deepSpace: "Deep Space"
            case .nebula: "Nebula"
            case .solar: "Solar Flare"
            case .frost: "Frost Belt"
            case .aurora: "Aurora"
            case .void: "The Void"
            case .synthwave: "Synthwave"
            case .toxic: "Toxic"
            case .crimson: "Crimson"
            case .abyss: "Abyss"
            case .dusk: "Dusk"
            }
        }
    }

    /// Something big and far off, hung behind the road.
    public enum Kind: String, Codable, CaseIterable, Sendable, Identifiable {
        case planet, ringed, moon, sun, blackHole, asteroids, nebula, galaxy, station, comet
        case pulsar, wormhole, satellite, cluster

        public var id: Self { self }

        public var title: String {
            switch self {
            case .planet: "Planet"
            case .ringed: "Ringed Planet"
            case .moon: "Moon"
            case .sun: "Star"
            case .blackHole: "Black Hole"
            case .asteroids: "Asteroids"
            case .nebula: "Nebula Cloud"
            case .galaxy: "Galaxy"
            case .station: "Station"
            case .comet: "Comet"
            case .pulsar: "Pulsar"
            case .wormhole: "Wormhole"
            case .satellite: "Satellite"
            case .cluster: "Star Cluster"
            }
        }

        /// A new one's radius, in track units.
        public var defaultSize: Double {
            switch self {
            case .planet: 0.7
            case .ringed: 0.6
            case .moon: 0.3
            case .sun: 0.8
            case .blackHole: 0.55
            case .asteroids: 0.5
            case .nebula: 1.4
            case .galaxy: 0.9
            case .station: 0.35
            case .comet: 0.5
            case .pulsar: 0.45
            case .wormhole: 0.6
            case .satellite: 0.25
            case .cluster: 0.8
            }
        }
    }

    public struct Landmark: Codable, Equatable, Sendable {
        public var kind: Kind
        /// Where it hangs, in track units.
        public var x: Double
        public var y: Double
        /// Radius, in track units.
        public var size: Double
        /// Its colour, 0 ... 1 round the wheel.
        public var hue: Double
        /// Turn, in radians: a ring's tilt, a comet's tail, a galaxy's arms.
        public var turn: Double

        public init(kind: Kind, x: Double, y: Double, size: Double? = nil, hue: Double = 0.6, turn: Double = 0) {
            self.kind = kind
            self.x = x
            self.y = y
            self.size = size ?? kind.defaultSize
            self.hue = hue
            self.turn = turn
        }

        public var position: SIMD2<Double> { SIMD2(x, y) }
    }

    public static let sizeRange: ClosedRange<Double> = 0.15 ... 3.0
    public static let maximumLandmarks = 24

    public static let starsRange: ClosedRange<Double> = 0 ... 3
    public static let glowRange: ClosedRange<Double> = 0 ... 2
    public static let tintRange: ClosedRange<Double> = -0.5 ... 0.5

    public var theme: Theme
    public var landmarks: [Landmark]
    /// How many stars, against the sky's own count. Nil is 1.
    public var stars: Double?
    /// How strong the sky's glow, against its own. Nil is 1.
    public var glow: Double?
    /// Turns the glow's colour round the wheel. Nil is 0.
    public var tint: Double?

    public init(theme: Theme = .deepSpace, landmarks: [Landmark] = [], stars: Double? = nil, glow: Double? = nil, tint: Double? = nil) {
        self.theme = theme
        self.landmarks = landmarks
        self.stars = stars
        self.glow = glow
        self.tint = tint
    }

    /// A track nobody has dressed: a sky and a few landmarks picked from its
    /// id, so every board -- and every launch -- draws the same ones. FNV-1a,
    /// never `hashValue`, which is salted per process.
    public static func generated(for track: TrackGeometry) -> Scenery {
        var seed: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in track.id.utf8 {
            seed ^= UInt64(byte)
            seed = seed &* 0x0000_0100_0000_01b3
        }
        func random() -> Double {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Double(seed >> 11) / Double(UInt64(1) << 53)
        }
        let theme = Theme.generated[Int(random() * Double(Theme.generated.count)) % Theme.generated.count]
        let hueBase: Double = switch theme {
        case .deepSpace: 0.6
        case .nebula: 0.85
        case .solar: 0.07
        case .frost: 0.52
        case .aurora: 0.38
        case .void: 0.75
        case .synthwave: 0.88
        case .toxic: 0.27
        case .crimson: 0.99
        case .abyss: 0.58
        case .dusk: 0.04
        }

        var low = SIMD2<Double>(repeating: .greatestFiniteMagnitude)
        var high = -low
        var reach = 0.0
        for index in track.samples.indices {
            low = simd_min(low, track.samples[index].point)
            high = simd_max(high, track.samples[index].point)
            reach = max(reach, track.leftWidth[index], track.rightWidth[index])
        }
        low -= SIMD2(repeating: 0.8)
        high += SIMD2(repeating: 0.8)
        let stride = max(1, track.samples.count / 240)

        // A big one, a smaller one, and something drifting; then a far
        // glow, a bit of traffic, a second body and some loose rock. The
        // first three roll as they always have, so old skies keep them.
        let picks: [[Kind]] = [
            [.planet, .ringed, .sun, .galaxy, .blackHole],
            [.moon, .station, .asteroids, .moon],
            [.nebula, .comet, .asteroids, .nebula],
            [.cluster, .galaxy, .nebula, .pulsar],
            [.satellite, .station, .comet, .satellite],
            [.moon, .planet, .wormhole, .ringed],
            [.asteroids, .comet, .cluster, .asteroids],
        ]
        var landmarks: [Landmark] = []
        for (slot, kinds) in picks.enumerated() {
            let kind = kinds[Int(random() * Double(kinds.count)) % kinds.count]
            let size = kind.defaultSize * (0.8 + random() * 0.5)
            // Off the road: far enough from every sample that the landmark
            // sits in the infield or out past the rails, never under them.
            let clearance = reach + size * (kind == .nebula ? 0.4 : 1) + 0.12
            for _ in 0 ..< 60 {
                let candidate = low + (high - low) * SIMD2(random(), random())
                let clear = Swift.stride(from: 0, to: track.samples.count, by: stride).allSatisfy {
                    simd_distance(track.samples[$0].point, candidate) > clearance
                }
                let apart = landmarks.allSatisfy { simd_distance($0.position, candidate) > $0.size + size }
                guard clear, apart else { continue }
                let hue = (hueBase + (random() - 0.5) * (slot == 0 ? 0.5 : 0.25) + 1).truncatingRemainder(dividingBy: 1)
                landmarks.append(Landmark(kind: kind, x: candidate.x, y: candidate.y, size: size, hue: hue, turn: random() * 2 * .pi))
                break
            }
        }
        return Scenery(theme: theme, landmarks: landmarks)
    }
}
