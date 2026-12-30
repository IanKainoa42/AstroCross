import WARBLECore
import SpriteKit
import UIKit
import SwiftUI
import simd

/// Ship colours. Pilot (car 0) customisable via player settings.
enum ShipPalette {
    static let rgb: [(red: CGFloat, green: CGFloat, blue: CGFloat)] = [
        (0.30, 0.86, 1.00),
        (1.00, 0.55, 0.18),
        (1.00, 0.32, 0.68),
        (0.62, 1.00, 0.32),
        (1.00, 0.86, 0.22),
        (0.66, 0.52, 1.00),
    ]

    static let names = [
        "Astro Cyan",
        "Solar Orange",
        "Neon Magenta",
        "Acid Lime",
        "Golden Sun",
        "Electric Violet"
    ]

    static func sk(_ car: Int) -> SKColor {
        let index = car == 0 ? (UserDefaults.standard.object(forKey: "playerShipColor") as? Int ?? 0) : car
        let c = rgb[index % rgb.count]
        return SKColor(red: c.red, green: c.green, blue: c.blue, alpha: 1)
    }

    static func color(_ car: Int) -> Color {
        let index = car == 0 ? (UserDefaults.standard.object(forKey: "playerShipColor") as? Int ?? 0) : car
        let c = rgb[index % rgb.count]
        return Color(red: c.red, green: c.green, blue: c.blue)
    }
}

/// The whole race on one screen. The lap is fitted into the space under the
/// HUD -- turned a quarter if that draws it bigger -- and never moves, so
/// every ship is tiny and every corner is always in view.
///
/// The rails are cut into short chunks, and when a hit bends a rail only the
/// chunks around the dent are redrawn -- from the same numbers the engine
/// collides against, so the rail the pilot sees is the rail that bounces them.
@MainActor
final class TrackScene: SKScene {
    var snapshot: TrackState? { didSet { render(); showStage3D() } }
    /// The real 3D view of this race, while it is on screen (`Race3D.swift`).
    var stage3D: Race3DStage?
    /// The pockets of time warps that take turns, by pad (`showTurnWarps`).
    var turnWarps: [(pad: Int, node: SKNode)] = []
    /// Times the render's parts for the link log; set by the session.
    var phases: FramePhaseClock?

    /// Online, the seat this board flies. Colours and hulls follow the host's
    /// car numbers, so a ship is the same colour on every phone at the table.
    var colorSeat = 0
    /// Names over the ships that have pilots, by this board's car numbers.
    var tags: [Int: String] = [:]
    /// The hull each car is drawn as, by this board's car numbers. Set by the
    /// session; a change reshapes the ships in place, no rebuild.
    var hulls: [Hull] = [] {
        didSet {
            guard hulls != oldValue else { return }
            reshapeShips()
        }
    }
    /// The workbench parts on each car, by this board's car numbers. Only the
    /// 3D view draws them.
    var hullParts: [Int: [String]] = [:]
    /// Ships that went over an open edge: their wreck event draws no blast.
    var adriftCars: Set<Int> = []

    /// Points from each edge of the view the lap must stay clear of: the HUD
    /// and the rounded corners. The pads float over the track.
    var playInsets: UIEdgeInsets = .zero {
        didSet {
            guard playInsets != oldValue else { return }
            isBuilt = false
            layoutMoved()
            render()
        }
    }

    var track: TrackGeometry
    var roadRelief: [RoadRelief]
    var configuration: TrackConfiguration
    var fieldSize: Int

    let cameraNode = SKCameraNode()
    /// Position, lap, speed and clock, under the road.
    let backdropStats = BackdropStats()
    let starLayer = SKNode()
    /// Track, ships and effects, turned and placed as one.
    let worldLayer = SKNode()
    let trackLayer = SKNode()
    let actorLayer = SKNode()
    let effectLayer = SKNode()
    /// Engine launch smoke, between the track (0) and the ships (20), so
    /// hulls and flames draw over it (TrackSceneEngineSmoke.swift).
    let engineSmokeLayer = SKNode()
    var engineSmokeNodes: [SKSpriteNode] = []
    var engineSmokePuffs: [EngineSmokePuff] = []
    var engineSmokeNext = 0
    var engineSmokeShips: [EngineSmokeShip] = []
    /// Slow motion (`TrackSceneSlowMotion.swift`).
    var slowDepth = 0.0
    /// How slow this pilot's own road feels (`LocalClock`), client-side only.
    var localClock = LocalClock()
    var sprinting = false
    var ghosts: [Ghosts] = []
    var ghostClock = 0.0
    let vignette = SKSpriteNode(color: .clear, size: .zero)
    /// The slow-motion colour wash (`SlowMoLook`): one flat sprite, only its
    /// alpha moves per frame.
    let slowTint = SKSpriteNode(color: .clear, size: .zero)
    var slowLook = SlowMoLook()
    var slowLookDepth = 0.0
    var slowLookGrade = SlowMoLook.Grade(tintAlpha: 0, vignetteAlpha: 0)
    var slowLookReadClock = 0.0
    /// Crash Out's near-miss gauge, riding on the pilot's ship.
    let impactMeter = SKNode()

    var chunks: [Chunk] = []
    /// The samples each chunk draws, and the chunk each sample is in.
    var spans: [Range<Int>] = []
    var chunkOf: [Int] = []
    var ships: [Ship] = []
    var kickerMask: [[Bool]] = [[], []]
    var teethMask: [[Bool]] = [[], []]
    var jumpMask: [[Bool]] = [[], []]
    var drawnLeft: [Double] = []
    var drawnRight: [Double] = []
    var drawnRevision: UInt64 = 0
    var drawnRutRevision: UInt64 = 0
    var rutFrame = 0
    /// The rut map's wear as the chunks last drew it, bin for bin, so a
    /// fresh revision redraws only the chunks a ship has just worn.
    var drawnWear: [Float] = []
    /// Chunks whose grooves have changed since they were drawn.
    var rutDirty: Set<Int> = []
    var rutDrawnAt: [Int: TimeInterval] = [:]
    /// Chunks whose rails a dent has moved since they were drawn.
    var railDirty: Set<Int> = []
    var railDrawnAt: [Int: TimeInterval] = [:]
    /// Each chunk's footprint in `trackLayer` points, for culling.
    var chunkBounds: [CGRect] = []
    /// Whether each chunk's nodes are in the tree's draw list right now.
    var chunkShown: [Bool] = []
    /// Damage arcs and smoke are drawn from these, never from fresh nodes.
    var arcPool: [SKShapeNode] = []
    /// Bolts or ropes were drawn last frame, so the next frame has paths to clear.
    var weaponsDrawn = false
    /// Rail-heat flashes: a halo and a core each, reused. Making two shape
    /// nodes per ship per few ticks, and keeping each alive for a second,
    /// was the heaviest thing a ship grinding a rail did every frame.
    var heatPool: [(halo: SKShapeNode, core: SKShapeNode)] = []
    var smokePool: [SKShapeNode] = []
    var smokeRadius: CGFloat = 0
    /// Which way the slope under the pilot pulls, drawn on the ship.
    let pullArrow = SKShapeNode()
    /// Bolts in flight, one node per hull so each burns its shooter's colour.
    var boltNodes: [Hull: SKShapeNode] = [:]
    let boltCore: SKShapeNode = {
        let node = SKShapeNode()
        node.strokeColor = .white
        node.lineWidth = 0.6
        node.lineCap = .round
        node.zPosition = 20
        return node
    }()
    lazy var ropeNode: SKShapeNode = {
        let node = SKShapeNode()
        node.strokeColor = Self.ropeColor
        node.glowWidth = 0.6
        node.lineWidth = 0.8
        node.lineCap = .round
        node.zPosition = 19
        return node
    }()
    /// Full-reach target preview for a ready pilot.
    var aimReady = false
    /// The pilot's beam pad is down: the preview lights up.
    var beamOn = false
    /// What the beam would grab right now: a ship (big) or a wall.
    var aimCatch: (at: SIMD2<Double>, big: Bool)?
    /// How far the drawn beam reaches this frame, for the 3D view; nil with no cone up.
    var aimEnd: SIMD2<Double>?

    // MARK: - LED shells

    /// Berm (left, right), slope and inside-berm cells light where a ship
    /// rides them and fade behind it, a comet trail. Per sample, 0...1.
    enum LED: Int, CaseIterable { case bermLeft, bermRight, slope, centre, spine }
    var ledField = LEDField(kinds: LED.allCases.count, count: 0)
    /// [kind][bucket][raised]: one node each for the whole track, rebuilt
    /// from the few cells alight, so it never grows with the race.
    var ledNodes: [[[SKShapeNode]]] = []
    var ledWasLit = false
    /// Where across the road a slope ship last lit each sample, so its trail follows it.
    var ledOffset: [Double] = []
    /// Which inside berm lit each sample's centre LEDs.
    var ledLane: [Int] = []
    static let ledBuckets = 4
    /// Berm LEDs are dots in a row under the face, this far apart along the
    /// lap, this far up the face (a share of the bank) and this big.
    var ledDots: [Bool] = []
    nonisolated static let ledDotSpacing = 0.07
    nonisolated static let ledDotDepth = 0.18
    nonisolated static let ledDotRadius = 0.011
    /// Lit, not dimmed: darkened off the stock berm violet the berm LEDs
    /// were all but invisible (Ian, 2026-10-29: "berms should be reactive").
    static var ledColours: [SKColor] {
        let berm = FeatureInk.lifted(FeatureInk.berm, by: 0.45)
        let coping = FeatureInk.lifted(Self.bermBankColor, by: 0.55)
        return [berm, berm, FeatureInk.lifted(FeatureInk.slope, by: -0.15),
                FeatureInk.lifted(FeatureInk.inside, by: 0.3), coping]
    }
    lazy var aimNode: SKShapeNode = {
        let node = SKShapeNode()
        node.lineWidth = 1
        node.zPosition = 19
        return node
    }()
    /// Every ship's targeting laser: the bolt's a solid red line, the beam's
    /// a dashed cyan one, so a pilot can tell which is on them.
    lazy var boltLaser: SKShapeNode = {
        let node = SKShapeNode()
        node.lineWidth = 0.7
        node.strokeColor = UIColor(red: 1, green: 0.22, blue: 0.15, alpha: 0.8)
        node.glowWidth = 0.5
        node.zPosition = 19
        return node
    }()
    lazy var beamLaser: SKShapeNode = {
        let node = SKShapeNode()
        node.lineWidth = 0.7
        node.strokeColor = UIColor(red: 0.1, green: 0.8, blue: 1, alpha: 0.8)
        node.zPosition = 19
        return node
    }()
    lazy var aimMark: SKShapeNode = {
        let node = SKShapeNode(circleOfRadius: 1)
        node.fillColor = .clear
        node.zPosition = 19
        return node
    }()
    var pointsPerUnit: CGFloat = 90
    var naturalPoints: CGFloat = 90
    var appliedIanMazeCoverage: CGFloat = 0.8
    var panOffset: CGPoint = .zero
    var boundsMaxPan: CGPoint = .zero
    /// The lap's rail envelope on the glass at race zoom (turned with the
    /// map), and the play area it is framed in.
    var lapOnGlass: CGSize = .zero
    var playArea: CGSize = .zero
    /// The rail envelope on the scene, for the spectator camera's bounds.
    var sceneTrackBounds: CGRect = .zero

    /// Once the pilot's own race is over -- wrecked or flagged -- the camera
    /// is theirs: it follows any ship they pick, or goes where they drag it,
    /// and zooms out as far as the whole lap.
    var spectating = false {
        didSet {
            guard spectating != oldValue else { return }
            focusCar = 0
            freeLook = false
            targetScale = 1
            // Out of the race the whole lap is the view (Ian 2026-11-06:
            // "so you don't need to follow everybody"); tap a ship to close in.
            if spectating { toggleOverview() }
        }
    }
    /// The ship the camera follows while spectating.
    private(set) var focusCar = 0
    /// Dragged off any ship: holds where the pilot left it.
    private(set) var freeLook = false
    /// The camera's zoom: 1 is the race view, larger shows more of the lap.
    var viewScale: CGFloat = 1
    var targetScale: CGFloat = 1
    var isBuilt = false
    /// Online loading cover: the track, ships and effects all stay hidden
    /// under it (`TrackReveal`).
    var coverUp = false {
        didSet {
            guard coverUp != oldValue, coverUp else { return }
            trackLayer.isHidden = true
            actorLayer.isHidden = true
            effectLayer.isHidden = true
        }
    }
    /// The first build after a fresh grid waits for the layout to stop
    /// moving. SwiftUI measures the HUD and the SKView resizes over the first
    /// few hundred ms, and each used to rebuild and repaint the whole track:
    /// the map showed, vanished and showed again before the lights.
    var builtSinceReset = false
    /// Walks track chunks across display frames so the first race frame
    /// after GO cannot spend 150–280 ms in `build()` (build 119).
    var buildProgress = IncrementalBuild()
    /// Bakes from a previous grid must not land on this one, or keep it alive.
    var bakeGeneration: UInt64 = 0
    var buildDeformation: RailDeformation?
    static let chunksPerBuildFrame = IncrementalBuild.defaultLimit
    static let buildFrameSeconds: CFTimeInterval = 0.004
    var layoutQuietAt: CFTimeInterval = CACurrentMediaTime() + layoutQuietSeconds
    static let layoutQuietSeconds: CFTimeInterval = 0.3
    var lastRenderTime: CFTimeInterval?
    var shake: CGFloat = 0
    /// The chunk the next frame's scan starts from, so a long track's
    /// chunks take turns. The grid sits on the last chunk, and with ruts
    /// carving four chunks a frame ahead of it in the scan, it never got
    /// a bake on Itzakadoozie.
    var bakeCursor = 0

    static let chunkSize = 24
    /// How far up the draw order a bridge deck and its ships sit: past the
    /// ships on the road below (actorLayer, 20-ish), under the effects.
    static let deckLift: CGFloat = 30
    /// How far, in track units, a bridge's shadow is pushed away from the
    /// star that lights it. One direction for the whole deck.
    static let bridgeShadowReach = 0.30
    /// World-space push of that shadow, set when the sky is built.
    var bridgeShadowFall = SIMD2<Double>(0.24, -0.18)
    static var tarmac: SKColor { FeatureInk.road }
    static var railColor: SKColor { FeatureInk.rails }
    /// A dent: the gunmetal gone pale, only warmed as it gets deep.
    static let dentPale = SKColor(red: 0.80, green: 0.83, blue: 0.88, alpha: 1)
    static let dentWarm = SKColor(red: 0.95, green: 0.62, blue: 0.38, alpha: 1)
    static let guideLineColor = SKColor(red: 0.35, green: 0.85, blue: 0.95, alpha: 0.22)
    /// Bumps (alternating kickers, whoops) are yellow, bunker teeth red,
    /// and a rhythm section's jumps green.
    static var kickerColor: SKColor { FeatureInk.kicker }
    static var teethColor: SKColor { FeatureInk.teeth }
    static var jumpColor: SKColor { FeatureInk.jumps }
    static let dentColor = SKColor(red: 1.0, green: 0.42, blue: 0.14, alpha: 1)
    static let kerbColor = SKColor(red: 1.0, green: 0.33, blue: 0.30, alpha: 1)
    static let arcColor = SKColor(red: 0.72, green: 0.92, blue: 1.0, alpha: 1)
    static var bermLipColor: SKColor { FeatureInk.lifted(FeatureInk.berm) }
    /// How far a berm's mound heaps up behind its rail at its middle.
    static let bermMoundDepth = 0.12
    static var bermBankColor: SKColor { FeatureInk.berm }
    /// A hairpin's outside hill: orange, never the violet of a plain berm.
    static var hairpinColor: SKColor { FeatureInk.hairpin }
    /// A bank turn's banked way in: gold.
    static var bankColor: SKColor { FeatureInk.bank }
    static var slopeColor: SKColor { FeatureInk.slope }
    /// A bridge deck: a road you can still see the crossing through.
    static var deckColor: SKColor { deckColor(tier: 1) }
    /// Each deck up is a shade lighter than the one it crosses.
    static func deckColor(tier: Int) -> SKColor {
        FeatureInk.lifted(FeatureInk.bridge, by: -0.12 + 0.14 * CGFloat(max(0, tier - 1))).withAlphaComponent(0.62 + 0.1 * CGFloat(max(0, tier - 1)))
    }
    /// How far up the draw order a level sits: `deckLift` per tier.
    static func lift(_ tier: Int) -> CGFloat { deckLift * CGFloat(max(0, min(tier, TrackGeometry.tierLimit - 1))) }

    static var deckLatticeColor: SKColor { FeatureInk.bridge }
    /// Seconds for the light to run once down a slope's chevrons.
    nonisolated static let flowPeriod: TimeInterval = 0.9
    /// Arc length between rows of a slope's marks, and between the marks
    /// across a row. Sparse on purpose: a mark says which way a slope
    /// pushes and how hard, nothing more (Ian, 2026-11-19).
    nonisolated static let slopeMarkSpacing = 0.28
    /// A pull weaker than this draws no mark: flat ground stays bare.
    nonisolated static let slopeMarkFloor = 0.05
    /// How hard a pull is, as a count of chevrons: one, two or three.
    nonisolated static func slopeMarkLevel(_ felt: Double) -> Int { felt < 0.7 ? 1 : felt < 1.4 ? 2 : 3 }
    /// A slope mark's chevrons, one frame per level (`slopeMarkLevel`),
    /// pointing along +x. All three are rows of one image, so every mark
    /// on the glass shares a texture and SpriteKit draws them in one batch;
    /// each frame spans the image's full width, so `x` runs uphill (0) to
    /// downhill (1) in every frame and the flow shader needs no per-mark
    /// data.
    static let slopeMarkFrames: [SKTexture] = {
        let width: CGFloat = 128, row: CGFloat = 64
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: CGSize(width: width, height: row * 3), format: format).image { context in
            let cg = context.cgContext
            cg.setStrokeColor(UIColor.white.cgColor)
            cg.setLineWidth(9)
            cg.setLineCap(.round)
            cg.setLineJoin(.round)
            // Row 0 (top, in UIKit's y-down) is one chevron, row 2 three.
            for level in 1 ... 3 {
                let middle = row * (CGFloat(level) - 0.5)
                let step: CGFloat = 30, deep: CGFloat = 22, half: CGFloat = 22
                let first = width / 2 - step * CGFloat(level - 1) / 2
                for k in 0 ..< level {
                    let tip = first + step * CGFloat(k) + deep / 2
                    cg.move(to: CGPoint(x: tip - deep, y: middle - half))
                    cg.addLine(to: CGPoint(x: tip, y: middle))
                    cg.addLine(to: CGPoint(x: tip - deep, y: middle + half))
                }
            }
            cg.strokePath()
        }
        let atlas = SKTexture(image: image)
        // SpriteKit's texture rects put y up: level 1 is the top third.
        return (1 ... 3).map { level in
            SKTexture(rect: CGRect(x: 0, y: CGFloat(3 - level) / 3, width: 1, height: 1.0 / 3), in: atlas)
        }
    }()

    /// The one shader every slope mark wears: a soft light that runs from
    /// the uphill end of the mark to the downhill end every `flowPeriod`,
    /// so a mark of three chevrons lights back to front, the way it pushes.
    /// One shader and `u_time`, no per-node actions.
    static let slopeMarkShader = SKShader(source: """
    void main() {
        vec4 ink = texture2D(u_texture, v_tex_coord);
        float head = fract(u_time / \(flowPeriod));
        float behind = fract(head - v_tex_coord.x);
        float glow = 0.55 + 0.45 * (1.0 - smoothstep(0.0, 0.4, behind));
        gl_FragColor = ink * v_color_mix * glow;
    }
    """)
    /// How many chunks' grooves are redrawn in one frame at most.
    static let rutRedrawsPerFrame = 4
    static let rutRedrawInterval: TimeInterval = 0.25
    /// The same for dented rails, kept short so a dent shows within a few
    /// frames of the hit.
    static let railRedrawsPerFrame = 3
    static let railRedrawInterval: TimeInterval = 0.1

    /// A `side`-wide square at every grid line crossing, in premultiplied
    /// white at 6%: `u_cells` is the grid's size in cells, `u_half` half a
    /// square in cells.
    static let dotShaderSource = """
    void main() {
        vec2 p = fract(v_tex_coord * u_cells);
        vec2 d = min(p, 1.0 - p);
        float on = step(d.x, u_half) * step(d.y, u_half) * 0.06;
        gl_FragColor = vec4(on, on, on, on);
    }
    """

    /// A white pixel for sprites a shader paints.
    static let blankTexture: SKTexture = {
        let image = UIGraphicsImageRenderer(size: CGSize(width: 2, height: 2)).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 2, height: 2))
        }
        return SKTexture(image: image)
    }()
    static let arcPoolSize = 6
    static let heatPoolSize = 20
    /// Sim ticks between one ship's rail flashes.
    static let heatEveryTicks: UInt64 = 5
    static let smokePoolSize = 10
    static var centerBermColor: SKColor { FeatureInk.inside }
    static var centerBermGlow: SKColor { FeatureInk.lifted(FeatureInk.inside, by: -0.1).withAlphaComponent(0.55) }
    static let ropeColor = SKColor(red: 0.72, green: 0.45, blue: 1.0, alpha: 1)

    /// The share of Ian's Maze visible at rest. Its resulting world scale is
    /// shared by every course; other maps deliberately do not normalize to it.
    /// Key 2: the default zoomed in from 80% to 50% (Ian, 2026-10-30: "way higher").
    /// Key 3: a phone zooms in further, to 20% (Ian, 2026-12-03, at 35% on his
    /// iPhone: "the zoom in on the iPhone is way too little").
    /// Key 3 default, 2026-12-10: 37% on a phone, the value Ian settled on.
    static let coverageKey = "ianMazeCoverage3"
    static var coverageDefault: CGFloat { CGFloat(PreferenceDefaults.mapCoverage(isPhone: UIDevice.current.userInterfaceIdiom == .phone)) }
    static let coverageRange: ClosedRange<CGFloat> = 0.12 ... 0.95

    var ianMazeCoverage: CGFloat {
        cameraPreference(Self.coverageKey, default: Self.coverageDefault, in: Self.coverageRange)
    }

    var cameraFollowAmount: CGFloat {
        cameraPreference("cameraFollowAmount", default: 1, in: 0 ... 1)
    }

    var cameraFollowSpeed: CGFloat {
        cameraPreference("cameraFollowSpeed", default: CGFloat(PreferenceDefaults.cameraFollowSpeed), in: 1 ... 12)
    }

    func cameraPreference(_ key: String, default defaultValue: CGFloat, in range: ClosedRange<CGFloat>) -> CGFloat {
        guard let number = UserDefaults.standard.object(forKey: key) as? NSNumber else { return defaultValue }
        return min(max(CGFloat(number.doubleValue), range.lowerBound), range.upperBound)
    }

    @MainActor
    final class Chunk {
        let tarmac = SKShapeNode()
        let sidewall = SKShapeNode()
        let footing = SKShapeNode()
        let facets = SKShapeNode()
        let reliefShade = SKShapeNode()
        let reliefLight = SKShapeNode()
        let dashes = SKShapeNode()
        let guideLines = SKShapeNode()
        let laneDividers = SKShapeNode()
        /// Bright direction chevrons across the road make a U-turn readable
        /// before a pilot reaches the hairpin's outside wall.
        let hairpinMarks = SKShapeNode()
        /// A bank turn's marks: chevrons shoving toward the exit, hooks
        /// swinging the nose up the bank.
        let bankMarks = SKShapeNode()
        /// The inside berm's mound: a fill that swells in the middle.
        let centerBermMound = SKShapeNode()
        let centerBermGlow = SKShapeNode()
        let centerBerm = SKShapeNode()
        let centreSpineMound = SKShapeNode()
        let centreSpineContours = SKShapeNode()
        let centreSpineCrest = SKShapeNode()
        let rutLips = SKShapeNode()
        let ruts = SKShapeNode()
        /// A berm's glow, deepening toward its rail in three overlapping
        /// bands; it lights when a ship rides it, so it stays live.
        let bermBands = (0 ..< 3).map { _ in SKShapeNode() }
        /// A slope's glow toward the rail it pulls to, in three bands, the
        /// harder the pull the more of them. Still paint: baked into
        /// `ground` with the tarmac.
        let slopeBands = (0 ..< 3).map { _ in SKShapeNode() }
        /// A slope's or pad's chevron marks (`drawSlopeMarks`): sprites that
        /// share one texture and one shader. Joins the tree only when the
        /// chunk has any.
        let slopeMarks = SKNode()
        let bermLip = SKShapeNode()
        /// A berm's mound of dirt, heaped up behind its rail.
        let bermMound = SKShapeNode()
        /// The ridge along the top of a berm's mound.
        let bermCrest = SKShapeNode()
        /// An outside berm drawn as a wall that rises off the screen: a
        /// shadow cast on the road at its foot, one dropped beyond its
        /// lip, a face that brightens as it climbs (four nested bands), faint
        /// contour lines across it, and a bright edge where the lip
        /// catches the light.
        let bermFoot = SKShapeNode()
        let bermDrop = SKShapeNode()
        let bermRamp = (0 ..< 4).map { _ in SKShapeNode() }
        let bermContours = SKShapeNode()
        let bermEdge = SKShapeNode()
        /// A hairpin's outside berm, in its own colour so the U-turn reads
        /// before the pilot is in it.
        let hairpinLip = SKShapeNode()
        let hairpinMound = SKShapeNode()
        let bankLip = SKShapeNode()
        let bankMound = SKShapeNode()
        /// Only a deck's: the weave across it.
        let lattice = SKShapeNode()
        let kerbRed = SKShapeNode()
        let kerbWhite = SKShapeNode()
        let halo = SKShapeNode()
        let core = SKShapeNode()
        let kickers = SKShapeNode()
        let teeth = SKShapeNode()
        let jumps = SKShapeNode()
        let dents = SKShapeNode()
        /// Only a deck's, and only while it is on the scene.
        let shadow = SKShapeNode()

        var all: [SKShapeNode] {
            [sidewall, footing, facets, reliefShade, reliefLight, tarmac, lattice, guideLines, dashes, laneDividers, hairpinMarks, bankMarks, centerBermMound, centerBermGlow, centerBerm, centreSpineMound, centreSpineContours, centreSpineCrest, rutLips, ruts]
                + slopeBands + bermBands
                + [bermFoot, bermDrop, bermContours, bermEdge] + bermRamp
                + [bermMound, hairpinMound, bankMound, bermCrest, bermLip, hairpinLip, bankLip, kerbRed, kerbWhite, halo, core, kickers, teeth, jumps, dents]
        }

        /// Still paint, stroked once into a texture and drawn as a sprite
        /// until a path in it changes. SpriteKit re-tessellates every
        /// stroked shape node on every frame it draws, so a whole track of
        /// round-capped lines cost the main thread most of a frame on a Mac
        /// window, and the bill grew with every groove carved. The shape
        /// nodes never join the scene: `TrackScene.bakePaintings` copies
        /// their paths and paint out as `Brush`es and strokes them with
        /// Core Graphics off the main thread. (`SKView.texture(from:)` did
        /// it on the GPU, but every call blocked the main thread until the
        /// frame in flight was done, and ruts carve a few chunks a frame;
        /// `SKEffectNode.shouldRasterize` drew each texture a second time,
        /// shrunk, in the middle of its chunk on Mac Catalyst.)
        @MainActor
        final class Painting {
            let nodes: [SKShapeNode]
            let sprite = SKSpriteNode()
            var dirty = true
            /// A bake is on the queue; the next look waits for it.
            var baking = false
            var painted = false
            /// The smooth shading of the outside berm faces in this chunk
            /// (`TrackSceneBermWall`), painted under the nodes' strokes.
            var bermWall: BermWallWash?
            init(z: CGFloat, _ nodes: [SKShapeNode]) {
                self.nodes = nodes
                sprite.zPosition = z
            }
        }

        /// Three paintings a chunk, split where the pulsing nodes (`loose`)
        /// sit in z: the lattice between the tarmac and the lines, the berm
        /// bands between the kerbs and the rails. Those animate every
        /// frame, so they stay shape nodes.
        let ground: Painting
        let lines: Painting
        let rails: Painting
        var paintings: [Painting] { [ground, lines, rails] }
        var loose: [SKShapeNode] { [lattice] + bermBands }

        init() {
            ground = Painting(z: 0, [sidewall, footing, facets, tarmac, reliefShade, reliefLight] + slopeBands)
            lines = Painting(z: 1, [guideLines, laneDividers, dashes, rutLips, ruts, kerbRed, kerbWhite, hairpinMarks, bankMarks,
                                      centreSpineMound, centreSpineContours, centreSpineCrest])
            rails = Painting(z: 3, [bermDrop, bermFoot, bermMound] + bermRamp + [bermContours, hairpinMound, bankMound, centerBermMound, centerBermGlow, centerBerm, halo, core, bermCrest, bermEdge, bermLip, hairpinLip, bankLip, kickers, teeth, jumps, dents])
        }
    }

    @MainActor
    final class Ship {
        let body: SKShapeNode
        /// Projected vertical faces beneath the deck.
        let bodySide: SKShapeNode
        let glow: SKShapeNode
        /// One plume per nozzle, each with its hot core, from the hull's look.
        let flame: SKNode
        let retro: SKShapeNode
        let ring: SKShapeNode?
        let tag: SKLabelNode
        var bermLabel: SKLabelNode?
        let velocityLine: SKShapeNode
        var drawnDamage = -1.0
        /// Last frame's hull wear, to see it drop, and the repair banked
        /// since this ship last sparkled (-1: not seen yet).
        var damageSeen = -1.0
        var mended = 0.0
        /// The tick this ship last left heat on a rail.
        var heatTick: UInt64 = 0
        /// Which level it is up on, drawn over the roads and ships below it.
        var tier = 0
        var bodyScale: CGFloat = 1
        var flatPath: CGPath?
        var drawnSlope = SIMD2<Double>.zero
        var bank = SIMD2<Double>.zero
        var bankTick: UInt64?
        var nozzleOrigins: [SIMD2<Double>] = []
        /// How far the plumes' length jumps frame to frame, from the look.
        var flicker: CGFloat = 0.1
        /// Last frame's counter-burn arm, so the frame it is spent flares.
        var counterBurnArmed = false
        var charged = false
        /// The engine's counter-burn shove is running on this ship.
        var bursting = false
        /// When the last counter-burn fired, for the flare's fade.
        var counterBurnAt: CFTimeInterval = -1
        var airShadow: SKShapeNode?
        var airStem: SKShapeNode?
        var bermLipPeak = 0.0

        init(
            body: SKShapeNode,
            bodySide: SKShapeNode,
            glow: SKShapeNode,
            flame: SKNode,
            retro: SKShapeNode,
            ring: SKShapeNode?,
            tag: SKLabelNode,
            velocityLine: SKShapeNode
        ) {
            self.tag = tag
            self.body = body
            self.bodySide = bodySide
            self.glow = glow
            self.flame = flame
            self.retro = retro
            self.ring = ring
            self.velocityLine = velocityLine
        }
    }

    init(
        track: TrackGeometry,
        configuration: TrackConfiguration,
        fieldSize: Int,
        size: CGSize = CGSize(width: 960, height: 540)
    ) {
        self.track = track
        self.roadRelief = RoadRelief.profile(track)
        self.configuration = configuration
        self.fieldSize = fieldSize
        super.init(size: size)
        scaleMode = .resizeFill
        backgroundColor = SKColor(red: 0.015, green: 0.02, blue: 0.055, alpha: 1)
        anchorPoint = CGPoint(x: 0.5, y: 0.5)
        starLayer.zPosition = -20
        trackLayer.zPosition = 0
        actorLayer.zPosition = 20
        // Above the top bridge deck (+deckLift a tier) and the ships on it.
        effectLayer.zPosition = 60 + Self.lift(TrackGeometry.tierLimit - 1) - Self.deckLift
        // Fixed to the glass: it rides the camera, so a zoomed-out spectator
        // never sees past its edges.
        cameraNode.addChild(starLayer)
        if TrackHUD.statsBehindTrack { cameraNode.addChild(backdropStats.node) }
        worldLayer.addChild(trackLayer)
        worldLayer.addChild(actorLayer)
        worldLayer.addChild(effectLayer)
        impactMeter.zPosition = 21
        effectLayer.addChild(impactMeter)
        addChild(worldLayer)
        addChild(cameraNode)
        camera = cameraNode
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// Drops every node and cancels in-flight bakes so a finished race
    /// cannot keep this scene (and its textures) alive into the next one.
    /// Build 139's LOAD SCN frame grew from 64 ms to 104 ms across a series.
    func teardown() {
        bakeGeneration &+= 1
        isBuilt = false
        builtSinceReset = false
        buildProgress.reset()
        buildDeformation = nil
        starLayer.removeAllChildren()
        trackLayer.removeAllChildren()
        actorLayer.removeAllChildren()
        effectLayer.removeAllChildren()
        chunks = []
        chunkBounds = []
        chunkShown = []
        ships = []
        resetEngineSmoke()
        heatPool = []
        kickerFlashes = []
        ghosts = []
        ledField = LEDField(kinds: LED.allCases.count, count: 0)
    }

    /// A fresh grid: possibly a different track, a different field. The new
    /// state comes in with it, so the rails are never built from the old
    /// track's dents.
    func reset(track: TrackGeometry, configuration: TrackConfiguration, state: TrackState) {
        stage3D?.invalidate()
        self.track = track
        self.roadRelief = RoadRelief.profile(track)
        self.configuration = configuration
        fieldSize = state.cars.count
        isBuilt = false
        builtSinceReset = false
        buildProgress.reset()
        buildDeformation = nil
        bakeGeneration &+= 1
        layoutMoved()
        lastRenderTime = nil
        shake = 0
        spectating = false
        viewScale = 1
        drawnRutRevision = 0
        drawnWear = []
        rutDirty = []
        rutDrawnAt = [:]
        railDirty = []
        railDrawnAt = [:]
        effectLayer.removeAllChildren()
        resetSlowMotion()
        impactMeter.removeAllChildren()
        effectLayer.addChild(impactMeter)
        pullArrow.isHidden = true
        effectLayer.addChild(pullArrow)
        resetEngineSmoke()
        snapshot = state
    }

    /// Live update of physics configuration without tearing down the track.
    func updateConfiguration(_ configuration: TrackConfiguration) {
        let old = self.configuration
        if old.bermBowlSlope != configuration.bermBowlSlope || old.bermBowlCurve != configuration.bermBowlCurve ||
           old.bermBowlWidth != configuration.bermBowlWidth || old.bermBowlSpeed != configuration.bermBowlSpeed ||
           old.terminalSpeed != configuration.terminalSpeed || old.glideEnabled != configuration.glideEnabled ||
           old.shipRadius != configuration.shipRadius {
            railDirty.formUnion(chunks.indices)
        }
        self.configuration = configuration
        let radius = CGFloat(configuration.shipRadius) * pointsPerUnit
        for (index, ship) in ships.enumerated() {
            let path = hull(forCar: index).spec.outline.cgPath
            let box = path.boundingBoxOfPath
            let extent = max(abs(box.minX), abs(box.maxX), abs(box.minY), abs(box.maxY), 1)
            ship.bodyScale = radius * HullBank.visualScale / extent
            ship.body.lineWidth = 0.6 / ship.bodyScale
            ship.bodySide.lineWidth = 0.35 / ship.bodyScale
            shapeFlame(ship, hull: hull(forCar: index))
        }
    }

    /// Where a world point sits across the glass: -1 at the left edge, 1 at
    /// the right. The view is fixed but may be turned, so world x is not it.
    func pan(at world: SIMD2<Double>) -> Double {
        let onGlass = worldLayer.convert(point(world), to: self)
        return Double(max(-1, min(1, onGlass.x / max(1, size.width / 2))))
    }

    /// Kicker flashes, from a fixed pool so a pack bouncing through a
    /// rhythm section never grows the scene.
    var kickerFlashes: [SKShapeNode] = []
    var nextKickerFlash = 0

    /// Lights up the kicker a ship was just thrown off, then fades it.
    func flashKicker(at position: SIMD2<Double>) {
        let count = track.samples.count
        guard isBuilt, kickerMask.count == 2, kickerMask[0].count == count else { return }
        func wrap(_ i: Int) -> Int { (i % count + count) % count }
        let index = track.placement(of: position).sampleIndex
        let deformation = snapshot?.deformation
        let side = RailSide.allCases.min {
            simd_length(track.railPoint($0, index: index, deformation: deformation) - position)
                < simd_length(track.railPoint($1, index: index, deformation: deformation) - position)
        } ?? .left
        let mask = kickerMask[side.rawValue]
        // The bump it hit: the unbroken run of kicker either side of it.
        guard let hit = (-3 ... 3).map({ wrap(index + $0) }).first(where: { mask[$0] }) else { return }
        var low = hit, high = hit
        while mask[wrap(low - 1)], hit - low < 30 { low -= 1 }
        while mask[wrap(high + 1)], high - hit < 30 { high += 1 }
        let path = CGMutablePath()
        path.move(to: point(track.railPoint(side, index: wrap(low), deformation: deformation)))
        for i in low ... high + 1 { path.addLine(to: point(track.railPoint(side, index: wrap(i), deformation: deformation))) }
        if let effects3D {
            let points = (low ... high + 1).map { track.railPoint(side, index: wrap($0), deformation: deformation) }
            return effects3D.rail(points, near: low, side: side, colour: FeatureInk.lifted(Self.kickerColor, by: 0.3), wide: 0.4, life: 0.45)
        }

        if kickerFlashes.isEmpty {
            kickerFlashes = (0 ..< 6).map { _ in
                let node = SKShapeNode()
                node.lineCap = .round
                node.lineJoin = .round
                node.isHidden = true
                return node
            }
        }
        let node = kickerFlashes[nextKickerFlash]
        nextKickerFlash = (nextKickerFlash + 1) % kickerFlashes.count
        node.removeAllActions()
        if node.parent == nil { trackLayer.addChild(node) }
        node.path = path
        node.strokeColor = FeatureInk.lifted(Self.kickerColor, by: 0.3)
        node.lineWidth = stroke(0.05 * Self.weight(.kicker), atLeast: 3)
        node.glowWidth = stroke(0.03, atLeast: 2)
        node.zPosition = 5.5 + Self.lift(track.tier(hit))
        node.alpha = 1
        node.isHidden = false
        node.run(.sequence([.fadeOut(withDuration: 0.45), .hide()]))
    }

    /// Repaints every feature in the pilot's current look (`FeatureInk`).
    func restyle() {
        isBuilt = false
        buildProgress.reset()
        buildDeformation = nil
        build()
        render()
    }

    override func didChangeSize(_ oldSize: CGSize) {
        super.didChangeSize(oldSize)
        // A 1-point SwiftUI flicker used to throw away a finished track and
        // bake the backdrop again. Less than a point is not a new layout.
        if abs(size.width - oldSize.width) < 1, abs(size.height - oldSize.height) < 1 { return }
        isBuilt = false
        buildProgress.reset()
        buildDeformation = nil
        bakeGeneration &+= 1
        layoutMoved()
        build()
        render()
    }

    override func didMove(to view: SKView) {
        build()
        render()
    }

    /// Pixels per point of the display the scene is on. `UIScreen.main` is
    /// retired and cannot know which of a foldable's two displays the window
    /// is on, so this reads the view's traits; `didChangeSize` rebuilds the
    /// chunks, so a fold re-bakes at the new display's scale on its own.
    var displayScale: CGFloat {
        let scale = view?.traitCollection.displayScale ?? UITraitCollection.current.displayScale
        return scale > 0 ? scale : 2
    }

    // MARK: - Frame

    /// Smooth the surface normal in world space. Steering on the wall
    /// changes pitch and roll together, even when travelling sideways.
    private func updateBank(_ ship: Ship, outline: @autoclosure () -> HullOutline,
                            turn: Double, slope: SIMD2<Double>, tick: UInt64) {
        let elapsed = tick &- (ship.bankTick ?? (tick &+ 1))
        ship.bankTick = tick
        if elapsed > 24 {
            ship.bank = slope
        } else if elapsed > 0 {
            let blend = 1 - exp(-Double(elapsed) * configuration.stepDuration / 0.045)
            ship.bank += (slope - ship.bank) * blend
        }
        let flat = simd_length_squared(ship.bank) < 0.0001
        if flat && ship.drawnSlope == .zero { return }
        let c = cos(turn), s = sin(turn)
        let local = flat ? SIMD2<Double>.zero : SIMD2(ship.bank.x * c + ship.bank.y * s,
                                                       ship.bank.y * c - ship.bank.x * s)
        if !flat && simd_length_squared(local - ship.drawnSlope) < 0.0001 { return }
        ship.drawnSlope = local
        let bank = HullBank(slope: local)
        ship.bodySide.isHidden = flat
        if flat {
            ship.body.path = ship.flatPath
        } else {
            let paths = outline().bankedPaths(bank)
            ship.body.path = paths.deck
            ship.bodySide.path = paths.walls
        }
        for (plume, origin) in zip(ship.flame.children, ship.nozzleOrigins) {
            let p = bank.project(origin, z: HullBank.nozzleHeight)
            plume.position = CGPoint(x: p.y * ship.bodyScale, y: -p.x * ship.bodyScale)
        }
    }

    /// The name under a ship: a pilot's, or nothing for a bot.
    func tagName(_ car: Int) -> String? {
        if let name = tags[car] { return name }
        guard car == 0 else { return nil }
        let raw = (UserDefaults.standard.string(forKey: "pilotCallsign") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return raw.isEmpty ? "YOU" : raw.uppercased()
    }

    func render() {
        guard let snapshot else { return }
        if abs(ianMazeCoverage - appliedIanMazeCoverage) > 0.001 {
            isBuilt = false
        }
        build()
        guard isBuilt else { return }
        phases?.begin(.track)
        cullChunks()
        if snapshot.deformation.revision != drawnRevision {
            refreshRails(snapshot.deformation)
        }
        if !railDirty.isEmpty { drainRailRedraws(snapshot.deformation) }
        // Ruts deepen slowly; a look every few frames is plenty, and only
        // the chunks that changed are redrawn, a few a frame.
        rutFrame &+= 1
        if snapshot.rutMap.revision != drawnRutRevision, rutFrame % 6 == 0 || drawnRutRevision == 0 {
            refreshRuts(snapshot.rutMap)
        }
        if !rutDirty.isEmpty { drainRutRedraws(snapshot.rutMap) }
        bakePaintings()
        if TrackReveal.reveals(hidden: trackLayer.isHidden, paintReady: paintReady, coverUp: coverUp) {
            trackLayer.isHidden = false
            actorLayer.isHidden = false
            effectLayer.isHidden = false
        }
        phases?.end()
        phases?.begin(.weapons)
        if !turnWarps.isEmpty { showTurnWarps(lap: max(0, (snapshot.cars.indices.contains(focusCar) ? snapshot.cars[focusCar] : snapshot.cars.first)?.lapsCompleted ?? 0)) }
        drawWeapons(snapshot)
        drawAim(snapshot)
        phases?.end()
        if let pilot = snapshot.cars.first { impactMeter.position = point(pilot.position) }
        let now = CACurrentMediaTime()
        var dt = 1.0 / 60
        if let lastRenderTime {
            dt = min(0.1, now - lastRenderTime)
        }
        lastRenderTime = now

        updateSlowMotion(snapshot, dt: dt)
        phases?.begin(.led)
        updateLEDs(snapshot, dt: dt)
        phases?.end()
        phases?.begin(.ships)
        let radius = CGFloat(configuration.shipRadius) * pointsPerUnit
        // A worn field used to spawn arcs and smoke without limit: a few a
        // frame, on ships in view, keeps the effects from reading as lag.
        var arcsLeft = 2
        var puffsLeft = 1
        for (index, car) in snapshot.cars.enumerated() where index < ships.count {
            let ship = ships[index]
            let heading = CGFloat(car.heading)
            let groundPosition = point(car.position)
            let lipH = car.bermAirborne?.height ?? 0
            // Project height along screen-up even when the world is quarter-turned.
            let rise = CGFloat(lipH) * pointsPerUnit
            let turn = worldLayer.zRotation
            let drawPosition = CGPoint(x: groundPosition.x + rise * sin(turn),
                                       y: groundPosition.y + rise * cos(turn))
            // In 3D the road's height and the ship's are put back on there.
            let effectPosition = stage3D == nil ? drawPosition : groundPosition
            let seen = stage3D?.sees(car.position) ?? cameraNode.contains(ship.body)
            if car.bermAirborne != nil {
                ship.bermLipPeak = max(ship.bermLipPeak, lipH)
            } else if ship.bermLipPeak > 0 {
                bermLipTouchdown(at: groundPosition, world: car.position, peakHeight: ship.bermLipPeak, player: index == 0)
                ship.bermLipPeak = 0
            }
            ship.body.position = drawPosition
            ship.bodySide.position = drawPosition
            // Hull outlines point up; the engine's heading points right.
            let hullTurn = heading - .pi / 2
            ship.body.zRotation = hullTurn
            ship.bodySide.zRotation = hullTurn
            ship.glow.position = drawPosition
            ship.ring?.position = drawPosition
            ship.flame.position = drawPosition
            ship.flame.zRotation = heading
            // A counter-burn's burst: the jet runs for as long as the engine
            // is shoving (`counterTurnBoostSeconds` rides the wire for every
            // ship, so a guest sees rivals' too), stretched to 2.8x its
            // length, and the flame shows for it even off the gas.
            let bursting = car.counterTurnBoostSeconds > 0 && !car.wrecked
            if bursting, !ship.bursting {
                ship.counterBurnAt = now
                flareCounterBurn(at: effectPosition, heading: heading, tint: ship.glow.fillColor, radius: radius)
                SoundBank.shared.play(.burstFire, positionX: Float(pan(at: car.position)), volume: index == focusCar ? 1 : 0.45)
            }
            ship.bursting = bursting
            ship.counterBurnArmed = car.counterBurnArmed
            // A held flip glows as an ember at the nozzle until the gas fires it.
            let charged = car.counterBurnHeld && !car.thrusting && !bursting
            if car.counterBurnHeld, !ship.charged {
                SoundBank.shared.play(.burstCharge, positionX: Float(pan(at: car.position)), volume: index == focusCar ? 0.8 : 0.3)
            }
            ship.charged = car.counterBurnHeld
            ship.flame.isHidden = !(car.thrusting || bursting || charged) || car.wrecked
            // Full stretch through the burst, eased back over the last 0.15 s.
            let flare = bursting ? min(1, car.counterTurnBoostSeconds / 0.15) : 0
            let flameStretchX = charged ? 0.35 : 1 + (Self.counterBurnStretch - 1) * CGFloat(flare)
            let flameStretchY = 1 + 0.35 * CGFloat(flare)
            // A wreck stays where it blew up, a dark shell for the field to
            // steer round.
            // One over the edge shrinks away into the void instead.
            let voidScale = car.adrift != nil ? CGFloat(VoidFall.scale(voidSeconds: car.voidSeconds)) : 1
            let hullAlpha = car.adrift != nil ? CGFloat(max(0, 1 - car.voidSeconds / 4)) * voidScale : car.wrecked ? CGFloat(0.3) : 1
            ship.body.setScale(voidScale)
            ship.bodySide.setScale(voidScale)
            ship.glow.alpha = car.wrecked ? 0 : 1
            ship.ring?.alpha = car.wrecked ? 0 : 1
            if car.thrusting {
                // At the Javelin's 0.1 this is the old 0.75...1.2 jump.
                for plume in ship.flame.children {
                    plume.xScale = .random(in: (1 - 2.5 * ship.flicker) ... (1 + 2 * ship.flicker))
                }
            }
            ship.retro.position = drawPosition
            ship.retro.zRotation = heading
            ship.retro.isHidden = !car.retroing
            // The name sits under the ship on the glass whichever way the lap
            // is turned, and always reads upright.
            let name = tagName(index)
            ship.tag.isHidden = name == nil
            if let name {
                if ship.tag.text != name { ship.tag.text = name }
                let turn = worldLayer.zRotation
                let drop = radius * 1.3 + 5
                ship.tag.position = CGPoint(x: drawPosition.x - drop * sin(turn), y: drawPosition.y - drop * cos(turn))
                ship.tag.zRotation = -turn
            }
            
            // Ghost Line (Velocity Telemetry)
            if car.speed > 0.05, !car.wrecked {
                let velocityAngle = CGFloat(atan2(car.velocity.y, car.velocity.x))
                let lineLength = CGFloat(car.speed) * 20.0
                // One unit line set when the ship is made, stretched to
                // length: a new path on a shape node every frame, for every
                // ship, is a re-stroke of it.
                ship.velocityLine.xScale = lineLength
                ship.velocityLine.position = drawPosition
                ship.velocityLine.zRotation = velocityAngle
                ship.velocityLine.isHidden = false
            } else {
                ship.velocityLine.isHidden = true
            }

            // Up a ramp the hull grows a touch, and over the crest it moves
            // above the road it is crossing.
            let sample = min(max(0, car.sampleIndex), track.samples.count - 1)
            let tier = track.tier(sample)
            if tier != ship.tier {
                let shift = Self.lift(tier) - Self.lift(ship.tier)
                ship.tier = tier
                for node in [ship.body, ship.bodySide, ship.glow, ship.flame, ship.retro, ship.velocityLine] + (ship.ring.map { [$0] } ?? []) {
                    node.zPosition += shift
                }
                ship.airShadow?.zPosition += shift
                ship.airStem?.zPosition += shift
            }
            let surface = TrackEngine.bowlSurface(of: car, track: track, configuration: configuration)
            let climb = CGFloat(surface?.height ?? 0)
            let airCap = configuration.shipRadius * TrackEngine.bermLipAirCap
            let airborne = CGFloat(min(airCap, car.bermAirborne?.height ?? 0) / max(0.01, configuration.shipRadius))
            let airNorm = min(1, airborne / CGFloat(TrackEngine.bermLipAirCap))
            let side = car.bermAirborne?.side ?? surface?.side
            let outward = track.samples[sample].normal * (side?.sign ?? 0)
            let faceAngle = 84 * BermQuarterPipe.smoothstep(0.08, 1, Double(climb))
            let angle = max(faceAngle, 86 * Double(airNorm)) * Double.pi / 180
            let grade = roadRelief[sample].uphill
            let slope = grade * (1 - min(1, angle / 1.4)) + outward * angle
            updateBank(ship, outline: hull(forCar: index).spec.outline, turn: Double(hullTurn),
                       slope: slope, tick: snapshot.tick)
            ship.body.alpha = hullAlpha
            ship.bodySide.alpha = hullAlpha
            let grow = 1 + 0.08 * CGFloat(track.height[sample])
            if let shadow = ship.airShadow, let stem = ship.airStem {
                if airNorm > 0.05 {
                    let scale = max(0.4, 1 - 0.45 * airNorm)
                    shadow.position = groundPosition
                    shadow.zRotation = heading
                    shadow.xScale = scale
                    shadow.yScale = scale * 0.85
                    shadow.alpha = 1 - 0.5 * airNorm
                    shadow.isHidden = false
                    let stemPath = CGMutablePath()
                    stemPath.move(to: groundPosition)
                    stemPath.addLine(to: drawPosition)
                    stem.path = stemPath
                    stem.isHidden = airNorm < 0.2
                } else {
                    shadow.isHidden = true
                    stem.isHidden = true
                }
            }
            ship.body.setScale(ship.bodyScale * grow)
            ship.bodySide.setScale(ship.bodyScale * grow)
            // A bolt's tumble reads as a roll: while the hull spins fast
            // (a fresh bolt hit; bumps and whips spin slower), it narrows
            // and widens across its beam twice a turn, as if rolling over.
            let rollSpin = abs(car.spin)
            var rollFactor: CGFloat = 1
            if rollSpin > 12, !car.wrecked {
                rollFactor = 0.45 + 0.55 * abs(cos(heading * 2))
                ship.body.xScale = ship.body.xScale * rollFactor
                ship.bodySide.xScale = ship.bodySide.xScale * rollFactor
            }
            // Loading into a berm's soft top squashes the hull: flatter and
            // wider while it sinks in, back to shape as it springs out.
            let squash = CGFloat(TrackEngine.bowlSquish(of: car, track: track, configuration: configuration,
                                                         deformation: snapshot.deformation))
            var grindGlowPulse: CGFloat = 1
            if index == 0, let ring = ship.ring, let label = ship.bermLabel {
                let mint = SKColor(red: 0.33, green: 1, blue: 0.74, alpha: 1)
                let blue = SKColor(red: 0.30, green: 0.86, blue: 1, alpha: 0.9)
                if airNorm > 0.05, !car.wrecked {
                    label.isHidden = true
                    ring.strokeColor = mint.withAlphaComponent(0.75)
                    ring.lineWidth = 2.4
                    ring.fillColor = .clear
                } else {
                    let side: RailSide = car.railOffset >= 0 ? .left : .right
                    let contact = car.railContact && track.berm(side, at: sample) > 0
                    let holding = TrackEngine.bermPullActive(car, track: track, configuration: configuration,
                                                            deformation: snapshot.deformation)
                    let boosting = car.grind.balanced
                    let grinding = boosting || abs(car.grind.tilt) > 0.12
                    let text = boosting ? "GRIND" : holding ? "HOLD" : contact ? "RAIL" : grinding ? "RAIL" : ""
                    label.isHidden = text.isEmpty || car.wrecked
                    if label.text != text { label.text = text }
                    label.fontColor = boosting ? mint : holding ? mint : contact || grinding ? .white : blue
                    ring.strokeColor = boosting ? mint : holding ? mint : grinding ? mint.withAlphaComponent(0.55) : blue
                    ring.lineWidth = boosting ? 3.5 : holding ? 3.5 : grinding ? 2.6 : 1.8
                    ring.fillColor = blue.withAlphaComponent(boosting ? 0.2 : grinding ? 0.14 : 0.08)
                    if boosting {
                        let pulse = 0.85 + 0.15 * CGFloat(cos(Double(snapshot.tick) * 0.22 + Double(car.grind.tilt) * 4))
                        grindGlowPulse = 1 + 0.1 * pulse
                    }
                }
            }
            if squash > 0.01 {
                let topG = ship.bodyScale * grow
                let sideG = ship.bodyScale * grow
                ship.body.xScale = topG * (1 - 0.22 * squash) * rollFactor
                ship.body.yScale = topG * (1 + 0.16 * squash)
                ship.bodySide.xScale = sideG * (1 - 0.22 * squash) * rollFactor
                ship.bodySide.yScale = sideG * (1 + 0.16 * squash)
            }
            ship.glow.setScale(grow * grindGlowPulse)
            ship.ring?.setScale(grow)
            ship.flame.xScale = flameStretchX * grow
            ship.flame.yScale = flameStretchY * grow
            ship.retro.setScale(grow)
            if car.railContact, snapshot.tick >= ship.heatTick &+ Self.heatEveryTicks, seen {
                ship.heatTick = snapshot.tick
                heat(under: car, deformation: snapshot.deformation)
            }
            // Damage never recolours the ship -- its colour is who flies it.
            // It arcs more the worse it gets, and smokes past half.
            // Stunned hulls spit sparks, so everyone can see who has lost the wheel.
            if car.stunSeconds > 0, arcsLeft > 0, seen, Bool.random() {
                arcsLeft -= 1
                arc(at: effectPosition, reach: radius * 3)
            }
            // A hull knitting back sparkles green: a ring and a plus as each
            // point of hull returns, a bigger one when a lap's repair lands.
            if ship.damageSeen >= 0, !car.wrecked, car.damage < ship.damageSeen - 0.0002 {
                ship.mended += ship.damageSeen - car.damage
                let big = ship.damageSeen - car.damage >= 0.015
                if (big || ship.mended >= 0.01), seen {
                    mend(at: effectPosition, radius: radius, big: big)
                    ship.mended = 0
                }
            } else if car.damage > ship.damageSeen {
                ship.mended = 0
            }
            ship.damageSeen = car.damage
            let damage = CGFloat(car.damage)
            if damage > 0.05, arcsLeft + puffsLeft > 0, seen {
                if arcsLeft > 0, CGFloat.random(in: 0 ... 1) < damage * 0.32 {
                    arcsLeft -= 1
                    arc(at: effectPosition, reach: radius * 2.2)
                }
                if puffsLeft > 0, damage > 0.32, CGFloat.random(in: 0 ... 1) < (damage - 0.32) * 0.4 {
                    puffsLeft -= 1
                    smoke(at: effectPosition, radius: radius)
                }
            }
        }
        if let pilot = snapshot.cars.first { showPull(under: pilot) }
        phases?.end()
        updateEngineSmoke(dt: dt, snapshot: snapshot)
        updateShake(dt: dt)
    }

    /// The view holds still, except to flinch when the pilot hits something.
    func updateShake(dt: Double) {
        shake *= CGFloat(exp(-dt * 14))
        if spectating {
            updateSpectatorCamera(dt: dt)
        } else if let car = snapshot?.cars.first {
            // Lean in first, then frame at the scale the glass will show:
            // the pan leeway shrinks as the view leans in, and the view
            // scales about the play area's middle, not the camera's.
            let lean = 1.0 - CGFloat(exp(-dt * 6))
            viewScale += (1 - Self.slowZoom * CGFloat(slowDepth) - viewScale) * lean
            let along = followTarget(car)
            let slackX = max(0, lapOnGlass.width - playArea.width * viewScale) / 2
            let slackY = max(0, lapOnGlass.height - playArea.height * viewScale) / 2
            let mid = areaMid
            let goal = CGPoint(
                x: min(max(along.x, -slackX), slackX) * cameraFollowAmount + mid.x * (1 - viewScale),
                y: min(max(along.y, -slackY), slackY) * cameraFollowAmount + mid.y * (1 - viewScale)
            )
            let smooth = 1.0 - CGFloat(exp(-dt * Double(cameraFollowSpeed)))
            panOffset = CGPoint(
                x: panOffset.x * (1 - smooth) + goal.x * smooth,
                y: panOffset.y * (1 - smooth) + goal.y * smooth
            )
        } else {
            let smooth = 1.0 - CGFloat(exp(-dt * Double(cameraFollowSpeed) * 0.58))
            panOffset = CGPoint(
                x: panOffset.x * (1 - smooth),
                y: panOffset.y * (1 - smooth)
            )
        }

        cameraNode.setScale(viewScale)
        cameraNode.position = shake > 0.2
            ? CGPoint(x: panOffset.x + .random(in: -shake ... shake), y: panOffset.y + .random(in: -shake ... shake))
            : panOffset
    }

    /// The middle of the play area, on the glass.
    var areaMid: CGPoint {
        let playWidth = max(1, size.width - playInsets.left - playInsets.right)
        let playHeight = max(1, size.height - playInsets.top - playInsets.bottom)
        return CGPoint(x: -size.width / 2 + playInsets.left + playWidth / 2, y: -size.height / 2 + playInsets.bottom + playHeight / 2)
    }

    /// Where the camera sits to put a ship's stretch of road in the middle
    /// of the play area, at the race zoom.
    func followTarget(_ car: CarState) -> CGPoint {
        // Extract the perfect centerline position so the camera ignores the car's side-to-side swerving
        let sample = min(max(0, car.sampleIndex), track.samples.count - 1)
        let centerWorld = car.position - track.samples[sample].normal * car.railOffset
        let sceneCenterPos = worldLayer.convert(point(centerWorld), to: self)
        return CGPoint(x: sceneCenterPos.x - areaMid.x, y: sceneCenterPos.y - areaMid.y)
    }

    /// The world spot a spectator's camera is over.
    var watchedPlace: SIMD2<Double> {
        let middle = CGPoint(x: panOffset.x + areaMid.x * viewScale, y: panOffset.y + areaMid.y * viewScale)
        return world(worldLayer.convert(middle, from: self))
    }

    /// Most a spectator can zoom out: the whole lap and a little sky.
    var maximumViewScale: CGFloat {
        max(1.6, pointsPerUnit / max(1, naturalPoints) * 1.1)
    }

    func updateSpectatorCamera(dt: Double) {
        let zoom = 1.0 - CGFloat(exp(-dt * 8))
        viewScale += (targetScale - viewScale) * zoom
        if !freeLook, let cars = snapshot?.cars, cars.indices.contains(focusCar) {
            let target = followTarget(cars[focusCar])
            // Seen from further out, the middle of the play area is further
            // from the camera.
            let goal = CGPoint(x: target.x + areaMid.x - areaMid.x * viewScale, y: target.y + areaMid.y - areaMid.y * viewScale)
            let smooth = 1.0 - CGFloat(exp(-dt * Double(cameraFollowSpeed)))
            panOffset = CGPoint(x: panOffset.x + (goal.x - panOffset.x) * smooth, y: panOffset.y + (goal.y - panOffset.y) * smooth)
        }
        panOffset = clampedToTrack(panOffset)
    }

    /// Keeps the camera over the lap: the glass may run off one edge of the
    /// rail envelope but never lose it entirely.
    func clampedToTrack(_ camera: CGPoint) -> CGPoint {
        guard sceneTrackBounds.width > 0 else { return camera }
        let bounds = sceneTrackBounds
        let halfWidth = size.width * viewScale / 2
        let halfHeight = size.height * viewScale / 2
        func clamp(_ value: CGFloat, _ low: CGFloat, _ high: CGFloat, _ half: CGFloat) -> CGFloat {
            low + half > high - half ? (low + high) / 2 : min(max(value, low + half), high - half)
        }
        return CGPoint(
            x: clamp(camera.x, bounds.minX - size.width * 0.15, bounds.maxX + size.width * 0.15, halfWidth),
            y: clamp(camera.y, bounds.minY - size.height * 0.15, bounds.maxY + size.height * 0.15, halfHeight)
        )
    }

    /// Spectating: put the camera on a ship and keep it there.
    func watch(car: Int) {
        guard spectating else { return }
        focusCar = car
        freeLook = false
        targetScale = 1
    }

    /// Spectating: a one-finger drag moves the camera with the finger.
    func look(by move: CGSize) {
        guard spectating else { return }
        freeLook = true
        // The 3D view is never turned and its road leans away, so the finger
        // drags its own size of world there.
        if let drag = stage3D?.drag(move) {
            let turn = worldLayer.zRotation, step = point(drag)
            panOffset = clampedToTrack(CGPoint(x: panOffset.x + step.x * cos(turn) - step.y * sin(turn),
                                               y: panOffset.y + step.x * sin(turn) + step.y * cos(turn)))
            return
        }
        panOffset = clampedToTrack(CGPoint(x: panOffset.x - move.width * viewScale, y: panOffset.y + move.height * viewScale))
    }

    /// Spectating: pinch in (factor above 1) to come closer, out to see more.
    func zoomView(by factor: CGFloat) {
        guard spectating, factor > 0 else { return }
        targetScale = min(max(targetScale / factor, 0.8), maximumViewScale)
        viewScale = targetScale
    }

    /// Spectating: flips between the race zoom and the whole lap.
    func toggleOverview() {
        guard spectating else { return }
        if targetScale > 1.05 {
            targetScale = 1
        } else {
            targetScale = maximumViewScale
            freeLook = true
            panOffset = CGPoint(x: sceneTrackBounds.midX, y: sceneTrackBounds.midY)
        }
    }

    var isOverview: Bool { targetScale > 1.05 }

    // MARK: - Helpers

    func point(_ world: SIMD2<Double>) -> CGPoint {
        CGPoint(x: CGFloat(world.x) * pointsPerUnit, y: CGFloat(world.y) * pointsPerUnit)
    }

    static func blend(_ a: SKColor, _ b: SKColor, _ t: CGFloat) -> SKColor {
        var ar: CGFloat = 0, ag: CGFloat = 0, ab: CGFloat = 0, aa: CGFloat = 0
        var br: CGFloat = 0, bg: CGFloat = 0, bb: CGFloat = 0, ba: CGFloat = 0
        a.getRed(&ar, green: &ag, blue: &ab, alpha: &aa)
        b.getRed(&br, green: &bg, blue: &bb, alpha: &ba)
        let t = max(0, min(1, t))
        return SKColor(red: ar + (br - ar) * t, green: ag + (bg - ag) * t, blue: ab + (bb - ab) * t, alpha: aa + (ba - aa) * t)
    }
}
