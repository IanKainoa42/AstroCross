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
    var snapshot: TrackState? { didSet { render() } }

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

    private var track: TrackGeometry
    private var configuration: TrackConfiguration
    private var fieldSize: Int
    private var shipScale: CGFloat

    private let cameraNode = SKCameraNode()
    private let starLayer = SKNode()
    /// Track, ships and effects, turned and placed as one.
    private let worldLayer = SKNode()
    private let trackLayer = SKNode()
    private let actorLayer = SKNode()
    private let effectLayer = SKNode()
    /// Crash Out's near-miss gauge, riding on the pilot's ship.
    private let impactMeter = SKNode()

    private var chunks: [Chunk] = []
    /// The samples each chunk draws, and the chunk each sample is in.
    private var spans: [Range<Int>] = []
    private var chunkOf: [Int] = []
    private var ships: [Ship] = []
    private var kickerMask: [[Bool]] = [[], []]
    private var teethMask: [[Bool]] = [[], []]
    private var jumpMask: [[Bool]] = [[], []]
    private var drawnLeft: [Double] = []
    private var drawnRight: [Double] = []
    private var drawnRevision: UInt64 = 0
    private var drawnRutRevision: UInt64 = 0
    private var rutFrame = 0
    /// The rut map's wear as the chunks last drew it, bin for bin, so a
    /// fresh revision redraws only the chunks a ship has just worn.
    private var drawnWear: [Float] = []
    /// Chunks whose grooves have changed since they were drawn.
    private var rutDirty: Set<Int> = []
    private var rutDrawnAt: [Int: TimeInterval] = [:]
    /// Chunks whose rails a dent has moved since they were drawn.
    private var railDirty: Set<Int> = []
    private var railDrawnAt: [Int: TimeInterval] = [:]
    /// Damage arcs and smoke are drawn from these, never from fresh nodes.
    private var arcPool: [SKShapeNode] = []
    private var smokePool: [SKShapeNode] = []
    private var smokeRadius: CGFloat = 0
    /// Which way the slope under the pilot pulls, drawn on the ship.
    private let pullArrow = SKShapeNode()
    /// Bolts in flight, one node per hull so each burns its shooter's colour.
    private var boltNodes: [Hull: SKShapeNode] = [:]
    private lazy var ropeNode: SKShapeNode = {
        let node = SKShapeNode()
        node.strokeColor = Self.ropeColor
        node.glowWidth = 2
        node.zPosition = 19
        return node
    }()
    /// Full-reach target preview for a ready pilot.
    var aimReady = false
    /// The pilot's beam pad is down: the preview lights up.
    var beamOn = false

    // MARK: - LED shells

    /// Berm (left, right), slope and inside-berm cells light where a ship
    /// rides them and fade behind it, a comet trail. Per sample, 0...1.
    private enum LED: Int, CaseIterable { case bermLeft, bermRight, slope, centre }
    private var ledLevel: [[Float]] = []
    /// [kind][bucket][raised]: one node each for the whole track, rebuilt
    /// from the few cells alight, so it never grows with the race.
    private var ledNodes: [[[SKShapeNode]]] = []
    private var ledWasLit = false
    /// Where across the road a slope ship last lit each sample, so its trail follows it.
    private var ledOffset: [Double] = []
    /// Which inside berm lit each sample's centre LEDs.
    private var ledLane: [Int] = []
    private static let ledBuckets = 4
    private static var ledColours: [SKColor] {
        let berm = FeatureInk.lifted(FeatureInk.berm, by: -0.1)
        return [berm, berm, FeatureInk.lifted(FeatureInk.slope, by: -0.15), FeatureInk.lifted(FeatureInk.inside, by: -0.15)]
    }
    private lazy var aimNode: SKShapeNode = {
        let node = SKShapeNode()
        node.lineWidth = 1
        node.zPosition = 19
        return node
    }()
    private lazy var aimMark: SKShapeNode = {
        let node = SKShapeNode(circleOfRadius: 1)
        node.fillColor = .clear
        node.zPosition = 19
        return node
    }()
    private var pointsPerUnit: CGFloat = 90
    private var naturalPoints: CGFloat = 90
    private var appliedIanMazeCoverage: CGFloat = 0.8
    private var panOffset: CGPoint = .zero
    private var boundsMaxPan: CGPoint = .zero
    /// The rail envelope on the scene, for the spectator camera's bounds.
    private var sceneTrackBounds: CGRect = .zero

    /// Once the pilot's own race is over -- wrecked or flagged -- the camera
    /// is theirs: it follows any ship they pick, or goes where they drag it,
    /// and zooms out as far as the whole lap.
    var spectating = false {
        didSet {
            guard spectating != oldValue else { return }
            focusCar = 0
            freeLook = false
            targetScale = 1
        }
    }
    /// The ship the camera follows while spectating.
    private(set) var focusCar = 0
    /// Dragged off any ship: holds where the pilot left it.
    private(set) var freeLook = false
    /// The camera's zoom: 1 is the race view, larger shows more of the lap.
    private var viewScale: CGFloat = 1
    private var targetScale: CGFloat = 1
    private var isBuilt = false
    /// The first build after a fresh grid waits for the layout to stop
    /// moving. SwiftUI measures the HUD and the SKView resizes over the first
    /// few hundred ms, and each used to rebuild and repaint the whole track:
    /// the map showed, vanished and showed again before the lights.
    private var builtSinceReset = false
    private var layoutQuietAt: CFTimeInterval = CACurrentMediaTime() + layoutQuietSeconds
    private static let layoutQuietSeconds: CFTimeInterval = 0.3
    private var lastRenderTime: CFTimeInterval?
    private var shake: CGFloat = 0

    private static let chunkSize = 24
    /// How far up the draw order a bridge deck and its ships sit: past the
    /// ships on the road below (actorLayer, 20-ish), under the effects.
    private static let deckLift: CGFloat = 30
    private static var tarmac: SKColor { FeatureInk.road }
    private static var railColor: SKColor { FeatureInk.rails }
    /// A dent: the gunmetal gone pale, only warmed as it gets deep.
    private static let dentPale = SKColor(red: 0.80, green: 0.83, blue: 0.88, alpha: 1)
    private static let dentWarm = SKColor(red: 0.95, green: 0.62, blue: 0.38, alpha: 1)
    private static let guideLineColor = SKColor(red: 0.35, green: 0.85, blue: 0.95, alpha: 0.22)
    /// Bumps (alternating kickers, whoops) are yellow, bunker teeth red,
    /// and a rhythm section's jumps green.
    private static var kickerColor: SKColor { FeatureInk.kicker }
    private static var teethColor: SKColor { FeatureInk.teeth }
    private static var jumpColor: SKColor { FeatureInk.jumps }
    private static let dentColor = SKColor(red: 1.0, green: 0.42, blue: 0.14, alpha: 1)
    private static let kerbColor = SKColor(red: 1.0, green: 0.33, blue: 0.30, alpha: 1)
    private static let arcColor = SKColor(red: 0.72, green: 0.92, blue: 1.0, alpha: 1)
    private static var bermLipColor: SKColor { FeatureInk.lifted(FeatureInk.berm) }
    /// How far a berm's mound heaps up behind its rail at its middle.
    private static let bermMoundDepth = 0.12
    private static var bermBankColor: SKColor { FeatureInk.berm }
    /// A hairpin's outside berm: amber, not the violet of a plain berm.
    private static var hairpinColor: SKColor { FeatureInk.hairpin }
    private static var slopeColor: SKColor { FeatureInk.slope }
    /// A bridge deck is a force field: see-through, lit from inside.
    private static var deckColor: SKColor { FeatureInk.lifted(FeatureInk.bridge, by: -0.35).withAlphaComponent(0.26) }
    private static var deckLatticeColor: SKColor { FeatureInk.bridge }
    /// Seconds for a pull's chevrons to march one full step.
    private static let flowPeriod: TimeInterval = 0.9
    /// Arc length between rows of a slope's chevrons, and between the
    /// chevrons across a row.
    private static let slopeArrowSpacing = 0.11
    /// How many chunks' grooves are redrawn in one frame at most.
    private static let rutRedrawsPerFrame = 4
    private static let rutRedrawInterval: TimeInterval = 0.25
    /// The same for dented rails, kept short so a dent shows within a few
    /// frames of the hit.
    private static let railRedrawsPerFrame = 3
    private static let railRedrawInterval: TimeInterval = 0.1

    /// A `side`-wide square at every grid line crossing, in premultiplied
    /// white at 6%: `u_cells` is the grid's size in cells, `u_half` half a
    /// square in cells.
    private static let dotShaderSource = """
    void main() {
        vec2 p = fract(v_tex_coord * u_cells);
        vec2 d = min(p, 1.0 - p);
        float on = step(d.x, u_half) * step(d.y, u_half) * 0.06;
        gl_FragColor = vec4(on, on, on, on);
    }
    """

    /// A white pixel for sprites a shader paints.
    private static let blankTexture: SKTexture = {
        let image = UIGraphicsImageRenderer(size: CGSize(width: 2, height: 2)).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 2, height: 2))
        }
        return SKTexture(image: image)
    }()
    private static let arcPoolSize = 6
    private static let smokePoolSize = 10
    private static var centerBermColor: SKColor { FeatureInk.inside }
    private static var centerBermGlow: SKColor { FeatureInk.lifted(FeatureInk.inside, by: -0.1).withAlphaComponent(0.55) }

    /// The share of Ian's Maze visible at rest. Its resulting world scale is
    /// shared by every course; other maps deliberately do not normalize to it.
    private var ianMazeCoverage: CGFloat {
        cameraPreference("ianMazeCoverage", default: 0.8, in: 0.6 ... 0.95)
    }

    private var cameraFollowAmount: CGFloat {
        cameraPreference("cameraFollowAmount", default: 1, in: 0 ... 1)
    }

    private var cameraFollowSpeed: CGFloat {
        cameraPreference("cameraFollowSpeed", default: 6, in: 1 ... 12)
    }

    private func cameraPreference(_ key: String, default defaultValue: CGFloat, in range: ClosedRange<CGFloat>) -> CGFloat {
        guard let number = UserDefaults.standard.object(forKey: key) as? NSNumber else { return defaultValue }
        return min(max(CGFloat(number.doubleValue), range.lowerBound), range.upperBound)
    }

    @MainActor
    private final class Chunk {
        let tarmac = SKShapeNode()
        let dashes = SKShapeNode()
        let guideLines = SKShapeNode()
        let laneDividers = SKShapeNode()
        /// The inside berm's mound: a fill that swells in the middle.
        let centerBermMound = SKShapeNode()
        let centerBermGlow = SKShapeNode()
        let centerBerm = SKShapeNode()
        let rutLips = SKShapeNode()
        let ruts = SKShapeNode()
        /// A pull painted as a glow that deepens toward where it pulls, in
        /// three overlapping bands, and chevrons that march that way: one
        /// node per beat of the march.
        let bermBands = (0 ..< 3).map { _ in SKShapeNode() }
        let slopeBands = (0 ..< 3).map { _ in SKShapeNode() }
        /// A slope's chevrons, pointing the way it pulls: one node per beat
        /// of the march, so they flow that way too.
        let slopeArrows = (0 ..< 3).map { _ in SKShapeNode() }
        /// The downhill half of each ring mark, filled: light, mid or deep
        /// by how hard the slope pulls there.
        let slopeShades = (0 ..< 3).map { _ in SKShapeNode() }
        let bermLip = SKShapeNode()
        /// A berm's mound of dirt, heaped up behind its rail.
        let bermMound = SKShapeNode()
        /// The ridge along the top of a berm's mound.
        let bermCrest = SKShapeNode()
        /// A hairpin's outside berm, in its own colour so the U-turn reads
        /// before the pilot is in it.
        let hairpinLip = SKShapeNode()
        let hairpinMound = SKShapeNode()
        /// Only a deck's: the force field's lattice.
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
            [tarmac, lattice, guideLines, dashes, laneDividers, centerBermMound, centerBermGlow, centerBerm, rutLips, ruts]
                + slopeBands + slopeShades + slopeArrows + bermBands
                + [bermMound, hairpinMound, bermCrest, bermLip, hairpinLip, kerbRed, kerbWhite, halo, core, kickers, teeth, jumps, dents]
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
            init(z: CGFloat, _ nodes: [SKShapeNode]) {
                self.nodes = nodes
                sprite.zPosition = z
            }
        }

        /// Three paintings a chunk, split where the pulsing nodes (`loose`)
        /// sit in z: the lattice and slope bands between the tarmac and the
        /// lines, the berm bands between the kerbs and the rails. Those
        /// animate every frame, so they stay shape nodes.
        let ground: Painting
        let lines: Painting
        let rails: Painting
        var paintings: [Painting] { [ground, lines, rails] }
        var loose: [SKShapeNode] { [lattice] + slopeBands + slopeShades + slopeArrows + bermBands }

        init() {
            ground = Painting(z: 0, [tarmac])
            lines = Painting(z: 1, [guideLines, laneDividers, dashes, rutLips, ruts, centerBermMound, centerBermGlow, centerBerm, kerbRed, kerbWhite])
            rails = Painting(z: 3, [bermMound, hairpinMound, halo, core, bermCrest, bermLip, hairpinLip, kickers, teeth, jumps, dents])
        }
    }

    @MainActor
    private final class Ship {
        let body: SKShapeNode
        let glow: SKShapeNode
        /// One plume per nozzle, each with its hot core, from the hull's look.
        let flame: SKNode
        let retro: SKShapeNode
        let ring: SKShapeNode?
        let tag: SKLabelNode
        let velocityLine: SKShapeNode
        var drawnDamage = -1.0
        /// The tick this ship last left heat on a rail.
        var heatTick: UInt64 = 0
        /// Up on a bridge, drawn over the road and ships below it.
        var raised = false
        var bodyScale: CGFloat = 1
        /// How far the plumes' length jumps frame to frame, from the look.
        var flicker: CGFloat = 0.1

        init(
            body: SKShapeNode,
            glow: SKShapeNode,
            flame: SKNode,
            retro: SKShapeNode,
            ring: SKShapeNode?,
            tag: SKLabelNode,
            velocityLine: SKShapeNode
        ) {
            self.tag = tag
            self.body = body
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
        shipScale: Double,
        size: CGSize = CGSize(width: 960, height: 540)
    ) {
        self.track = track
        self.configuration = configuration
        self.fieldSize = fieldSize
        self.shipScale = CGFloat(shipScale)
        super.init(size: size)
        scaleMode = .resizeFill
        backgroundColor = SKColor(red: 0.015, green: 0.02, blue: 0.055, alpha: 1)
        anchorPoint = CGPoint(x: 0.5, y: 0.5)
        starLayer.zPosition = -20
        trackLayer.zPosition = 0
        actorLayer.zPosition = 20
        // Above a bridge deck (+deckLift) and the ships on it.
        effectLayer.zPosition = 60
        // Fixed to the glass: it rides the camera, so a zoomed-out spectator
        // never sees past its edges.
        cameraNode.addChild(starLayer)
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

    /// A fresh grid: possibly a different track, a different field. The new
    /// state comes in with it, so the rails are never built from the old
    /// track's dents.
    func reset(track: TrackGeometry, configuration: TrackConfiguration, state: TrackState, shipScale: Double) {
        self.track = track
        self.configuration = configuration
        fieldSize = state.cars.count
        self.shipScale = CGFloat(shipScale)
        isBuilt = false
        builtSinceReset = false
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
        impactMeter.removeAllChildren()
        effectLayer.addChild(impactMeter)
        pullArrow.isHidden = true
        effectLayer.addChild(pullArrow)
        snapshot = state
    }

    /// Live update of physics configuration without tearing down the track.
    func updateConfiguration(_ configuration: TrackConfiguration, shipScale: Double) {
        self.configuration = configuration
        self.shipScale = CGFloat(shipScale)
        let radius = CGFloat(configuration.shipRadius) * pointsPerUnit
        for (index, ship) in ships.enumerated() {
            let path = hull(forCar: index).spec.outline.cgPath
            let box = path.boundingBoxOfPath
            let extent = max(abs(box.minX), abs(box.maxX), abs(box.minY), abs(box.maxY), 1)
            let scaleMultiplier: CGFloat = index == 0 ? 1.25 : 1.0
            ship.bodyScale = radius * CGFloat(shipScale) * scaleMultiplier / extent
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
    private var kickerFlashes: [SKShapeNode] = []
    private var nextKickerFlash = 0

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
        node.zPosition = 5.5 + (track.isRaised(hit) ? Self.deckLift : 0)
        node.alpha = 1
        node.isHidden = false
        node.run(.sequence([.fadeOut(withDuration: 0.45), .hide()]))
    }

    /// Repaints every feature in the pilot's current look (`FeatureInk`).
    func restyle() {
        isBuilt = false
        build()
        render()
    }

    override func didChangeSize(_ oldSize: CGSize) {
        super.didChangeSize(oldSize)
        isBuilt = false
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
    private var displayScale: CGFloat {
        let scale = view?.traitCollection.displayScale ?? UITraitCollection.current.displayScale
        return scale > 0 ? scale : 2
    }

    // MARK: - Building

    private func layoutMoved() {
        layoutQuietAt = CACurrentMediaTime() + Self.layoutQuietSeconds
    }

    private func build() {
        guard !isBuilt, size.width > 1, size.height > 1 else { return }
        if !builtSinceReset, CACurrentMediaTime() < layoutQuietAt { return }
        isBuilt = true
        builtSinceReset = true
        frameTrack()
        starLayer.removeAllChildren()
        trackLayer.removeAllChildren()
        actorLayer.removeAllChildren()
        chunks = []
        ships = []

        let deformation = snapshot?.deformation ?? RailDeformation(sampleCount: track.samples.count)
        (kickerMask, teethMask, jumpMask) = Self.kickers(on: track)
        buildBackdrop()
        let count = track.samples.count
        spans = Self.spans(count: count, raised: track.isRaised)
        chunkOf = Array(repeating: 0, count: count)
        for (index, span) in spans.enumerated() {
            for i in span { chunkOf[i] = index }
        }
        for (index, span) in spans.enumerated() {
            let chunk = Chunk()
            style(chunk)
            chunk.paintings.forEach { trackLayer.addChild($0.sprite) }
            chunk.loose.forEach { trackLayer.addChild($0) }
            chunks.append(chunk)
            // A chunk up on a bridge draws over the road and ships beneath
            // it, and throws a shadow down onto them. No chunk is part deck
            // and part ground: one that was drew ground over the deck.
            if track.isRaised(span.lowerBound) {
                chunk.paintings.forEach { $0.sprite.zPosition += Self.deckLift }
                chunk.loose.forEach { $0.zPosition += Self.deckLift }
                // A field throws light, not shade, down onto the road.
                chunk.shadow.fillColor = Self.deckLatticeColor.withAlphaComponent(0.10)
                chunk.shadow.strokeColor = .clear
                chunk.shadow.zPosition = Self.deckLift - 1
                trackLayer.addChild(chunk.shadow)
                chunk.tarmac.fillColor = Self.deckColor
                chunk.halo.strokeColor = Self.deckLatticeColor.withAlphaComponent(0.40 * FeatureInk.glow)
                chunk.halo.lineWidth = stroke(0.06, atLeast: 3)
                chunk.lattice.run(.repeatForever(.sequence([
                    .fadeAlpha(to: 1, duration: 1.1),
                    .fadeAlpha(to: 0.45, duration: 1.1),
                ])))
            }
            // Shells sit dark; only a ship riding them lights them (`ledGlow`).
            chunk.bermBands.forEach { $0.alpha = 0.3 }
            chunk.slopeBands.forEach { $0.alpha = 0.4 }
            // The rings cascade: outer, middle, inner, then rest, so the
            // light runs downhill through every mark at once.
            for (k, node) in chunk.slopeArrows.enumerated() {
                node.alpha = 0.25
                node.run(.repeatForever(.sequence([
                    .wait(forDuration: 0.22 * Double(k)),
                    .fadeAlpha(to: 0.95, duration: 0.18),
                    .fadeAlpha(to: 0.25, duration: 0.5),
                    .wait(forDuration: 0.22 * Double(2 - k) + 0.25),
                ])))
            }
            draw(chunk: index, deformation: deformation)
        }
        buildLEDs()
        drawnLeft = deformation.left
        drawnRight = deformation.right
        drawnRevision = deformation.revision
        drawnWear = snapshot?.rutMap.wear ?? []
        rutDirty = []
        rutDrawnAt = [:]
        railDirty = []
        railDrawnAt = [:]
        buildPullArrow()
        addIslands()
        addStartLine()
        buildShips()
    }

    private func buildLEDs() {
        let count = track.samples.count
        ledLevel = LED.allCases.map { _ in Array(repeating: 0, count: count) }
        ledOffset = Array(repeating: 0, count: count)
        ledLane = Array(repeating: 0, count: count)
        ledNodes = LED.allCases.map { kind in
            (0 ..< Self.ledBuckets).map { bucket in
                (0 ..< 2).map { raised in
                    let node = SKShapeNode()
                    let colour = Self.ledColours[kind.rawValue]
                    let level = CGFloat(bucket + 1) / CGFloat(Self.ledBuckets)
                    // Plain alpha, not additive: stacked glow washed to white.
                    node.fillColor = colour.withAlphaComponent(0.25 + 0.4 * level)
                    node.strokeColor = colour.withAlphaComponent(0.35 + 0.65 * level)
                    node.lineWidth = stroke(0.006 + 0.004 * Double(level), atLeast: 0.8 + level)
                    node.lineJoin = .round
                    let base: CGFloat = kind == .slope ? 0.75 : kind == .centre ? 1.6 : 4.3
                    node.zPosition = base + CGFloat(bucket) * 0.001 + (raised == 1 ? Self.deckLift : 0)
                    node.isHidden = true
                    trackLayer.addChild(node)
                    return node
                }
            }
        }
        ledWasLit = false
    }

    /// Lights what each ship is riding, fades the rest, and redraws the lit
    /// cells. Intensity is the push the ship is getting: berm strength near
    /// the rail, slope pull, inside-berm height, all scaled by speed.
    private func updateLEDs(_ snapshot: TrackState, dt: Double) {
        let count = track.samples.count
        guard ledLevel.count == LED.allCases.count, ledLevel[0].count == count, !ledNodes.isEmpty else { return }
        let fade = Float(dt * 1.7)
        var lit = false
        for k in 0 ..< ledLevel.count {
            for i in 0 ..< count where ledLevel[k][i] > 0 {
                ledLevel[k][i] = max(0, ledLevel[k][i] - fade)
                lit = lit || ledLevel[k][i] > 0.04
            }
        }
        let top = max(configuration.terminalSpeed, 1e-6)
        // Just the cells under the ship and the one behind it; the fade
        // behind it does the trailing.
        func inject(_ kind: LED, _ centre: Int, _ amount: Double, ahead: Int, offset: Double = 0, lane: Int = 0) {
            guard amount > 0.03 else { return }
            for (d, w) in [(0, Float(1)), (-ahead, Float(0.6))] {
                let i = (centre + d + count) % count
                ledLevel[kind.rawValue][i] = max(ledLevel[kind.rawValue][i], Float(min(1, amount)) * w)
                if kind == .slope { ledOffset[i] = offset }
                if kind == .centre { ledLane[i] = lane }
            }
        }
        for (carIndex, car) in snapshot.cars.enumerated() where !car.wrecked {
            let i = min(max(0, car.sampleIndex), count - 1)
            let s = track.samples[i]
            let offset = simd_dot(car.position - s.point, s.normal)
            let speed = min(1, car.speed / top)
            let ahead = simd_dot(car.velocity, s.tangent) >= 0 ? 1 : -1
            for side in RailSide.allCases {
                let strength = track.berm(side, at: i)
                guard strength > 0.05 else { continue }
                let near = (offset * side.sign) / max(track.halfWidth(side, index: i), 1e-6)
                let reach = max(0, min(1, (near - 0.45) / 0.5))
                inject(side == .left ? .bermLeft : .bermRight, i, strength * reach * (0.35 + 0.65 * speed), ahead: ahead)
            }
            let pull = simd_length(track.slopeVector(at: i))
            if pull > 0.05 { inject(.slope, i, min(1, pull) * (0.45 + 0.55 * speed), ahead: ahead, offset: offset) }
            if let lane = track.insideLane(near: offset, at: i) {
                let ridge = lane.strength
                let gap = abs(offset - lane.offset)
                let reach = max(0, 1 - gap / (0.1 * ridge + 0.06))
                inject(.centre, i, ridge * reach * (0.35 + 0.65 * speed), ahead: ahead, lane: lane.lane)
                if carIndex == 0, !spectating, reach > 0 {
                    FeedbackCenter.shared.ridgeBump(strength: ridge * reach * (0.4 + 0.6 * speed))
                }
            }
        }
        guard lit || ledWasLit else { return }
        ledWasLit = lit
        let deformation = snapshot.deformation
        func wrap(_ i: Int) -> Int { (i % count + count) % count }
        func rail(_ side: RailSide, _ i: Int) -> CGPoint {
            point(track.railPoint(side, index: wrap(i), deformation: deformation))
        }
        var paths = LED.allCases.map { _ in (0 ..< Self.ledBuckets).map { _ in [CGMutablePath(), CGMutablePath()] } }
        for kind in LED.allCases {
            for i in 0 ..< count {
                let level = max(ledLevel[kind.rawValue][i], ledLevel[kind.rawValue][wrap(i + 1)])
                guard level > 0.04 else { continue }
                let bucket = min(Self.ledBuckets - 1, Int(level * Float(Self.ledBuckets)))
                let path = paths[kind.rawValue][bucket][track.isRaised(i) ? 1 : 0]
                let j = wrap(i + 1)
                switch kind {
                case .bermLeft, .bermRight:
                    let side: RailSide = kind == .bermLeft ? .left : .right
                    guard track.berm(side, at: i) > 0.05, track.berm(side, at: j) > 0.05 else { continue }
                    func edge(_ k: Int, _ share: Double) -> CGPoint {
                        let inward = -track.samples[k].normal * side.sign
                        let bank = 0.4 * track.halfWidth(side, index: k) * track.berm(side, at: k)
                        return point(track.railPoint(side, index: k, deformation: deformation) + inward * (bank * share))
                    }
                    path.addLines(between: [edge(i, 0), edge(j, 0), edge(j, 0.3), edge(i, 0.3)])
                    path.closeSubpath()
                case .slope:
                    guard simd_length(track.slopeVector(at: i)) > 0.05 else { continue }
                    let half = configuration.shipRadius * 0.18
                    func lane(_ k: Int, _ sign: Double) -> CGPoint {
                        point(track.samples[wrap(k)].point + track.samples[wrap(k)].normal * (ledOffset[i] + sign * half))
                    }
                    path.addLines(between: [lane(i, 1), lane(i + 1, 1), lane(i + 1, -1), lane(i, -1)])
                    path.closeSubpath()
                    // The pull itself, pointing the way it pushes the hull.
                    let pull = track.slopeVector(at: i)
                    let felt = simd_length(pull)
                    let middle = track.samples[i].point + track.samples[i].normal * ledOffset[i]
                    chevron(into: path, at: middle, pointing: pull / felt, size: configuration.shipRadius * (0.9 + 0.5 * min(1, felt)))
                case .centre:
                    let lane = ledLane[i]
                    let strength = track.insideLanes[lane].strength
                    guard strength[i] > 0.05, strength[j] > 0.05 else { continue }
                    func side(_ k: Int, _ sign: Double) -> CGPoint {
                        let along = track.insideBermDirection(lane: lane, at: k)
                        let across = SIMD2(-along.y, along.x)
                        return point(track.insideBermPoint(lane: lane, at: k) + across * (sign * 0.025 * strength[k]))
                    }
                    path.addLines(between: [side(i, 1), side(j, 1), side(j, -1), side(i, -1)])
                    path.closeSubpath()
                }
            }
        }
        for k in 0 ..< paths.count {
            for b in 0 ..< Self.ledBuckets {
                for r in 0 ..< 2 {
                    let node = ledNodes[k][b][r]
                    node.path = paths[k][b][r]
                    node.isHidden = paths[k][b][r].isEmpty
                }
            }
        }
    }

    /// Islands: solid blocks on the road, rimmed like the rails so they
    /// read as something to go round.
    private func addIslands() {
        for block in track.blocks where !block.spine.isEmpty {
            let path = CGMutablePath()
            path.move(to: point(block.spine[0]))
            for spot in block.spine.dropFirst() { path.addLine(to: point(spot)) }
            if block.spine.count == 1 { path.addLine(to: point(block.spine[0])) }
            let width = CGFloat(block.radius * 2) * pointsPerUnit
            let lift: CGFloat = block.raised ? Self.deckLift : 0
            let rim = SKShapeNode(path: path)
            rim.strokeColor = Self.railColor.withAlphaComponent(0.95)
            rim.lineWidth = width + stroke(0.02, atLeast: 2)
            rim.lineCap = .round
            rim.lineJoin = .round
            rim.zPosition = 3.5 + lift
            let body = SKShapeNode(path: path)
            body.strokeColor = FeatureInk.island
            body.lineWidth = width
            body.lineCap = .round
            body.lineJoin = .round
            body.zPosition = 3.6 + lift
            trackLayer.addChild(rim)
            trackLayer.addChild(body)
        }
    }

    /// Scales and turns the lap to fill the play area. The bounds take in a
    /// fully bent rail on both sides, so a dent never pushes the track off
    /// the glass mid-race.
    private func frameTrack() {
        let bounds = railBounds(for: track)
        let low = bounds.low
        let high = bounds.high
        let area = CGRect(
            x: -size.width / 2 + playInsets.left,
            y: -size.height / 2 + playInsets.bottom,
            width: max(1, size.width - playInsets.left - playInsets.right),
            height: max(1, size.height - playInsets.top - playInsets.bottom)
        )
        let extent = high - low
        let upright = min(area.width / CGFloat(extent.x), area.height / CGFloat(extent.y))
        let turned = min(area.width / CGFloat(extent.y), area.height / CGFloat(extent.x))
        let quarterTurn = turned > upright
        // This is the current track's fit scale, used only to determine how
        // much of it needs follow-pan once we apply the shared reference zoom.
        naturalPoints = max(1, max(upright, turned) * 0.985)
        let reference = railBounds(for: TrackCatalog.track(id: "iansmaze"))
        let referenceExtent = reference.high - reference.low
        let referenceUpright = min(area.width / CGFloat(referenceExtent.x), area.height / CGFloat(referenceExtent.y))
        let referenceTurned = min(area.width / CGFloat(referenceExtent.y), area.height / CGFloat(referenceExtent.x))
        // Ian's Maze fills 80% at rest. That exact points-per-unit value—not
        // each map's own bounds—is the camera scale for every course.
        appliedIanMazeCoverage = ianMazeCoverage
        pointsPerUnit = max(1, max(referenceUpright, referenceTurned) * 0.985 / appliedIanMazeCoverage)
        
        let centre = point((low + high) / 2)
        let placed = quarterTurn ? CGPoint(x: -centre.y, y: centre.x) : centre
        worldLayer.zRotation = quarterTurn ? .pi / 2 : 0
        worldLayer.position = CGPoint(x: area.midX - placed.x, y: area.midY - placed.y)
        
        if pointsPerUnit > naturalPoints {
            // The coverage rule is zoomed in, so calculate the pan leeway.
            let scaledExtentX = CGFloat(extent.x) * pointsPerUnit
            let scaledExtentY = CGFloat(extent.y) * pointsPerUnit
            let widthSlack = max(0, (quarterTurn ? scaledExtentY : scaledExtentX) - area.width) / 2
            let heightSlack = max(0, (quarterTurn ? scaledExtentX : scaledExtentY) - area.height) / 2
            boundsMaxPan = CGPoint(x: widthSlack, y: heightSlack)
        } else {
            boundsMaxPan = .zero
        }
        panOffset = .zero
        let corners = [low, SIMD2(low.x, high.y), high, SIMD2(high.x, low.y)].map { worldLayer.convert(point($0), to: self) }
        let xs = corners.map(\.x), ys = corners.map(\.y)
        sceneTrackBounds = CGRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!)
    }

    /// The fully bendable rail envelope, shared by live and reference tracks.
    private func railBounds(for geometry: TrackGeometry) -> (low: SIMD2<Double>, high: SIMD2<Double>) {
        var low = SIMD2<Double>(repeating: .greatestFiniteMagnitude)
        var high = -low
        for index in geometry.samples.indices {
            let sample = geometry.samples[index]
            for side in RailSide.allCases {
                let reach = geometry.halfWidth(side, index: index) + configuration.bendCap
                let rail = sample.point + sample.normal * (side.sign * reach)
                low = simd_min(low, rail)
                high = simd_max(high, rail)
            }
        }
        return (low, high)
    }

    /// Chunks of at most `chunkSize` samples, cut again wherever the track
    /// goes up onto a deck or comes down off one.
    private static func spans(count: Int, raised: (Int) -> Bool) -> [Range<Int>] {
        guard count > 0 else { return [] }
        var spans: [Range<Int>] = []
        var start = 0
        for i in 1 ... count where i == count || i - start == chunkSize || raised(i) != raised(i - 1) {
            spans.append(start ..< i)
            start = i
        }
        return spans
    }

    /// Where each rail is pressed in: bumps (kickers), bunker teeth, and the
    /// pockets of a rhythm section's jumps -- each marked in its own colour.
    private static func kickers(on track: TrackGeometry) -> (bumps: [[Bool]], teeth: [[Bool]], jumps: [[Bool]]) {
        let count = track.samples.count
        let empty = [[Bool]](repeating: [Bool](repeating: false, count: count), count: 2)
        var bumps = empty, teeth = empty, jumps = empty
        // Read the pieces off the track being drawn. Looking the blueprint
        // back up by id used to hand back a stock track's pieces — or nothing
        // at all — so a custom track's teeth and kickers went unmarked.
        for (piece, span) in zip(track.blueprint.pieces, track.pieceSpans) {
            guard let warble = piece.warble else { continue }
            if case .berm = warble { continue }
            var isTeeth = false
            if case .teeth = warble { isTeeth = true }
            let length = span.upperBound - span.lowerBound
            for index in 0 ..< count where span.contains(track.samples[index].arcLength) {
                let kick = TrackGeometry.kick(warble, at: track.samples[index].arcLength - span.lowerBound, along: length)
                if kick.left > 0.006 {
                    if isTeeth { teeth[RailSide.left.rawValue][index] = true } else { bumps[RailSide.left.rawValue][index] = true }
                }
                if kick.right > 0.006 {
                    if isTeeth { teeth[RailSide.right.rawValue][index] = true } else { bumps[RailSide.right.rawValue][index] = true }
                }
            }
        }
        // A jump is a rhythm pocket: the run of its rail the pocket bulges.
        let lap = track.totalLength
        for pocket in track.rhythmPockets where track.blueprint.rhythms.indices.contains(pocket.rhythm) {
            let half = max(0.05, track.blueprint.rhythms[pocket.rhythm].width / 2)
            let at = track.samples[pocket.sampleIndex].arcLength
            for index in 0 ..< count {
                var gap = abs(track.samples[index].arcLength - at)
                gap = min(gap, lap - gap)
                if gap <= half { jumps[pocket.side.rawValue][index] = true }
            }
        }
        return (bumps, teeth, jumps)
    }

    /// A line that keeps its share of the road at any scale, never thinner
    /// than `floor` points.
    private func stroke(_ units: CGFloat, atLeast floor: CGFloat) -> CGFloat {
        max(floor, units * pointsPerUnit)
    }

    private static func weight(_ feature: FeatureLook.Feature) -> CGFloat { feature.weight }

    private func style(_ chunk: Chunk) {
        for node in chunk.all {
            node.fillColor = .clear
            node.strokeColor = .clear
            node.lineJoin = .round
        }
        chunk.tarmac.fillColor = Self.tarmac
        chunk.tarmac.zPosition = 0

        // Guide lines along lane boundaries
        chunk.guideLines.strokeColor = Self.guideLineColor
        chunk.guideLines.lineWidth = stroke(0.008, atLeast: 0.6)
        chunk.guideLines.zPosition = 1

        // Centerline dashes - distinct, high-visibility track dashes
        chunk.dashes.strokeColor = SKColor(white: 1, alpha: 0.35)
        chunk.dashes.lineWidth = stroke(0.012, atLeast: 1.0)
        chunk.dashes.zPosition = 1.2

        // Motocross split-lane center dividers
        chunk.laneDividers.strokeColor = SKColor(white: 1.0, alpha: 0.35)
        chunk.laneDividers.lineWidth = stroke(0.012, atLeast: 1.1)
        chunk.laneDividers.lineCap = .round
        chunk.laneDividers.zPosition = 1.1

        // Motocross center berm ridges for inside banking
        chunk.centerBermMound.fillColor = Self.centerBermGlow.withAlphaComponent(0.10)
        chunk.centerBermMound.strokeColor = Self.centerBermGlow.withAlphaComponent(0.14)
        chunk.centerBermMound.lineWidth = stroke(0.006, atLeast: 0.6)
        chunk.centerBermMound.zPosition = 1.45

        chunk.centerBermGlow.strokeColor = Self.centerBermGlow.withAlphaComponent(0.55 * FeatureInk.glow)
        chunk.centerBermGlow.lineWidth = stroke(0.055 * Self.weight(.inside), atLeast: 4.5 * Self.weight(.inside))
        chunk.centerBermGlow.lineCap = .round
        chunk.centerBermGlow.zPosition = 1.5

        chunk.centerBerm.strokeColor = Self.centerBermColor
        chunk.centerBerm.lineWidth = stroke(0.024 * Self.weight(.inside), atLeast: 2.2 * Self.weight(.inside))
        chunk.centerBerm.lineCap = .round
        chunk.centerBerm.zPosition = 1.6

        // Dynamic Gravity Ruts: dark charcoal tarmac grooves that get darker and darker
        chunk.ruts.strokeColor = SKColor(red: 0.012, green: 0.016, blue: 0.028, alpha: 0.85)
        chunk.ruts.lineWidth = stroke(0.022, atLeast: 2.0)
        chunk.ruts.lineCap = .round
        chunk.ruts.lineJoin = .round
        chunk.ruts.zPosition = 1.4

        // 3D rut trench lip highlights
        chunk.rutLips.strokeColor = SKColor(white: 0.45, alpha: 0.22)
        chunk.rutLips.lineWidth = stroke(0.008, atLeast: 0.8)
        chunk.rutLips.lineCap = .round
        chunk.rutLips.lineJoin = .round
        chunk.rutLips.zPosition = 1.3

        // The force field's lattice, on a deck only.
        chunk.lattice.strokeColor = Self.deckLatticeColor.withAlphaComponent(0.30)
        chunk.lattice.lineWidth = stroke(0.008 * Self.weight(.bridge), atLeast: 0.7 * Self.weight(.bridge))
        chunk.lattice.zPosition = 0.5

        // Gravity slopes under everything painted on the road; berms over
        // them, since a berm's rail is where a slope may pull a ship to.
        for (band, node) in chunk.slopeBands.enumerated() {
            node.fillColor = Self.slopeColor.withAlphaComponent([0.15, 0.25, 0.35][band])
            node.zPosition = 0.6 + CGFloat(band) * 0.01
        }
        for (level, node) in chunk.slopeShades.enumerated() {
            node.fillColor = Self.slopeColor.withAlphaComponent([0.25, 0.45, 0.7][level])
            node.zPosition = 0.65
        }
        for node in chunk.slopeArrows {
            node.strokeColor = Self.slopeColor.withAlphaComponent(0.9)
            node.lineWidth = stroke(0.008, atLeast: 1.0)
            node.lineCap = .round
            node.lineJoin = .round
            node.zPosition = 0.7
        }
        for (band, node) in chunk.bermBands.enumerated() {
            node.fillColor = Self.bermBankColor.withAlphaComponent([0.15, 0.25, 0.35][band])
            node.zPosition = 2.5 + CGFloat(band) * 0.01
        }

        chunk.bermMound.fillColor = Self.bermBankColor.withAlphaComponent(0.16)
        chunk.bermMound.strokeColor = Self.bermBankColor.withAlphaComponent(0.12)
        chunk.bermMound.lineWidth = stroke(0.006, atLeast: 0.6)
        chunk.bermMound.lineJoin = .round

        chunk.bermCrest.strokeColor = Self.bermLipColor.withAlphaComponent(0.22)
        chunk.bermCrest.lineWidth = stroke(0.014 * Self.weight(.berm), atLeast: 1.3 * Self.weight(.berm))
        chunk.bermCrest.lineCap = .round
        chunk.bermCrest.lineJoin = .round
        chunk.bermCrest.zPosition = 4.1

        chunk.bermLip.strokeColor = Self.bermLipColor.withAlphaComponent(0.4)
        chunk.bermLip.lineWidth = stroke(0.024 * Self.weight(.berm), atLeast: 2.2 * Self.weight(.berm))
        chunk.bermLip.lineCap = .round
        chunk.bermLip.zPosition = 4.2

        chunk.hairpinLip.strokeColor = Self.hairpinColor.withAlphaComponent(0.85)
        chunk.hairpinLip.lineWidth = stroke(0.03 * Self.weight(.hairpin), atLeast: 2.6 * Self.weight(.hairpin))
        chunk.hairpinLip.lineCap = .round
        chunk.hairpinLip.zPosition = 4.3
        chunk.hairpinMound.fillColor = Self.hairpinColor.withAlphaComponent(0.22)
        chunk.hairpinMound.strokeColor = Self.hairpinColor.withAlphaComponent(0.3)
        chunk.hairpinMound.lineWidth = stroke(0.006, atLeast: 0.6)
        chunk.hairpinMound.lineJoin = .round

        let kerbWidth = 0.016 * pointsPerUnit
        chunk.kerbRed.strokeColor = Self.kerbColor.withAlphaComponent(0.85)
        chunk.kerbRed.lineWidth = kerbWidth
        chunk.kerbRed.lineCap = .butt
        chunk.kerbRed.zPosition = 2
        chunk.kerbWhite.strokeColor = SKColor(white: 1, alpha: 0.8)
        chunk.kerbWhite.lineWidth = kerbWidth
        chunk.kerbWhite.lineCap = .butt
        chunk.kerbWhite.zPosition = 2

        chunk.halo.strokeColor = Self.railColor.withAlphaComponent(0.22 * FeatureInk.glow)
        chunk.halo.lineWidth = stroke(0.036, atLeast: 1.5)
        chunk.halo.zPosition = 3
        chunk.core.strokeColor = Self.railColor.withAlphaComponent(0.95)
        chunk.core.lineWidth = stroke(0.013, atLeast: 0.8)
        chunk.core.zPosition = 4

        chunk.kickers.strokeColor = Self.kickerColor
        chunk.kickers.lineWidth = stroke(0.022 * Self.weight(.kicker), atLeast: 1.2 * Self.weight(.kicker))
        chunk.kickers.lineCap = .round
        chunk.kickers.zPosition = 5
        chunk.teeth.strokeColor = Self.teethColor
        chunk.teeth.lineWidth = stroke(0.022 * Self.weight(.teeth), atLeast: 1.2 * Self.weight(.teeth))
        chunk.teeth.lineCap = .round
        chunk.teeth.zPosition = 5.05
        chunk.jumps.strokeColor = Self.jumpColor
        chunk.jumps.lineWidth = stroke(0.026 * Self.weight(.jumps), atLeast: 1.4 * Self.weight(.jumps))
        chunk.jumps.lineCap = .round
        chunk.jumps.zPosition = 5.1

        chunk.dents.lineWidth = stroke(0.026, atLeast: 1.4)
        chunk.dents.lineCap = .round
        chunk.dents.zPosition = 6
    }

    private func draw(chunk index: Int, deformation: RailDeformation) {
        drawRails(chunk: index, deformation: deformation)
        let chunk = chunks[index]
        let count = track.samples.count
        let start = spans[index].lowerBound
        let end = spans[index].upperBound
        func wrap(_ i: Int) -> Int { (i % count + count) % count }

        // Guide lines and motocross split-lane center dividers
        let guidePath = CGMutablePath()
        let dividerPath = CGMutablePath()

        for i in start ..< end {
            let next = wrap(i + 1)
            let s1 = track.samples[i]
            let s2 = track.samples[next]
            let gL1 = point(s1.point + s1.normal * (track.leftWidth[i] * 0.50))
            let gL2 = point(s2.point + s2.normal * (track.leftWidth[next] * 0.50))
            guidePath.move(to: gL1)
            guidePath.addLine(to: gL2)

            let gR1 = point(s1.point - s1.normal * (track.rightWidth[i] * 0.50))
            let gR2 = point(s2.point - s2.normal * (track.rightWidth[next] * 0.50))
            guidePath.move(to: gR1)
            guidePath.addLine(to: gR2)

            // Motocross split-lane center divider on wide corners / hairpins
            let totalWidth = track.leftWidth[i] + track.rightWidth[i]
            if totalWidth > 0.72 || abs(track.curvature[i]) > 0.75 {
                if (i / 3).isMultiple(of: 2) {
                    dividerPath.move(to: point(s1.point))
                    dividerPath.addLine(to: point(s2.point))
                }
            }
        }
        chunk.guideLines.path = guidePath
        chunk.laneDividers.path = dividerPath

        // Ring marks across the road in rows, each tipped the exact way the
        // slope pulls there -- across, onward, back, or on a slant -- and
        // bunched tighter the harder it pulls (`rings`).
        let slopeArrows = (0 ..< 3).map { _ in CGMutablePath() }
        let slopeShades = (0 ..< 3).map { _ in CGMutablePath() }
        for (i, _) in marks(start ..< end, every: Self.slopeArrowSpacing) {
            let index = wrap(i)
            let pull = track.slopeVector(at: index)
            let felt = simd_length(pull)
            guard felt > 0.05 else { continue }
            let direction = pull / felt
            let leftRail = track.railPoint(.left, index: index)
            let rightRail = track.railPoint(.right, index: index)
            let road = simd_length(leftRail - rightRail)
            let columns = max(1, Int(road / Self.slopeArrowSpacing))
            for column in 0 ..< columns {
                let centre = rightRail + (leftRail - rightRail) * ((Double(column) + 0.5) / Double(columns))
                rings(into: slopeArrows, shading: slopeShades, at: centre, pointing: direction, felt: felt, size: min(Self.slopeArrowSpacing * 0.42, road * 0.25))
            }
        }
        // Slope pads: the same ring marks, only on the patch.
        for (i, _) in marks(start ..< end, every: Self.slopeArrowSpacing) {
            let index = wrap(i)
            for pad in track.pads.indices {
                guard let edges = track.padEdges(pad, at: index) else { continue }
                let direction = track.padDirection(pad, at: index)
                let road = simd_length(edges.left - edges.right)
                let columns = max(1, Int(road / Self.slopeArrowSpacing))
                for column in 0 ..< columns {
                    let centre = edges.right + (edges.left - edges.right) * ((Double(column) + 0.5) / Double(columns))
                    rings(into: slopeArrows, shading: slopeShades, at: centre, pointing: direction, felt: track.pads[pad].depth, size: min(Self.slopeArrowSpacing * 0.42, road * 0.3))
                }
            }
        }
        for (node, path) in zip(chunk.slopeArrows, slopeArrows) { node.path = path }
        for (node, path) in zip(chunk.slopeShades, slopeShades) { node.path = path }

        // Motocross center berm ridges for inside lines
        let centerGlowPath = CGMutablePath()
        let centerLinePath = CGMutablePath()
        // The inside berm's mound, as wide as the berm is tall, so it swells
        // in the middle and thins to nothing at its ends.
        let moundPath = CGMutablePath()
        // Each lane on its own, so two side by side both draw.
        for lane in track.insideLanes.indices {
            let strength = track.insideLanes[lane].strength
            for i in start ..< end {
                let next = wrap(i + 1)
                guard strength[i] > 0.05 else { continue }
                let p1 = point(track.insideBermPoint(lane: lane, at: i))
                let p2 = point(track.insideBermPoint(lane: lane, at: next))
                centerGlowPath.move(to: p1)
                centerGlowPath.addLine(to: p2)
                centerLinePath.move(to: p1)
                centerLinePath.addLine(to: p2)
            }
            let ridged = (start ..< end).filter { strength[wrap($0)] > 0.05 }
            for stretch in Self.runs(of: ridged) {
                func side(_ i: Int, _ sign: Double) -> CGPoint {
                    let index = wrap(i)
                    let along = track.insideBermDirection(lane: lane, at: index)
                    let across = SIMD2(-along.y, along.x)
                    return point(track.insideBermPoint(lane: lane, at: index) + across * (sign * 0.1 * strength[index]))
                }
                moundPath.addLines(between: stretch.map { side($0, 1) } + stretch.reversed().map { side($0, -1) })
                moundPath.closeSubpath()
            }
        }
        chunk.centerBermMound.path = moundPath
        chunk.centerBermGlow.path = centerGlowPath
        chunk.centerBerm.path = centerLinePath

        let dashes = CGMutablePath()
        for i in start ..< end where (i / 6).isMultiple(of: 2) {
            dashes.move(to: point(track.samples[i].point))
            dashes.addLine(to: point(track.samples[wrap(i + 1)].point))
        }
        chunk.dashes.path = dashes

        // Render dynamic gravity ruts into tarmac
        let rutMap = snapshot?.rutMap ?? TrackRutMap(sampleCount: track.samples.count)
        drawRuts(chunk: index, rutMap: rutMap)
        chunk.paintings.forEach { $0.dirty = true }
    }

    /// Everything that follows the rails' dents: the tarmac's edge, the
    /// rails, the berms and slopes laid against them, kerbs, kickers and
    /// the hot dents. A dent redraws only this, not the guide lines,
    /// chevrons, inside berms or ruts, and bakes the lines painting only
    /// when the chunk has kerbs in it.
    private func drawRails(chunk index: Int, deformation: RailDeformation) {
        let chunk = chunks[index]
        let count = track.samples.count
        let start = spans[index].lowerBound
        let end = spans[index].upperBound
        func wrap(_ i: Int) -> Int { (i % count + count) % count }
        func rail(_ side: RailSide, _ i: Int) -> CGPoint {
            point(track.railPoint(side, index: wrap(i), deformation: deformation))
        }

        // The tarmac overlaps its neighbours by a sample so no seam shows --
        // the ground's slips under a deck, but a deck stops at its own edge,
        // or it would lap over the road past it.
        let raised = track.isRaised(start)
        let before = !raised || track.isRaised(wrap(start - 1)) ? 1 : 0
        let after = !raised || track.isRaised(wrap(end)) ? 1 : 0
        let tarmac = CGMutablePath()
        let span = Array((start - before) ... (end + after))
        tarmac.addLines(between: span.map { rail(.left, $0) } + span.reversed().map { rail(.right, $0) })
        tarmac.closeSubpath()
        chunk.tarmac.path = tarmac

        if raised {
            // The deck's shadow falls off to the side, never along the road:
            // shifted down the road too, it laid a dark bar across the ground
            // where the deck ends.
            let light = SIMD2<Double>(0.03, -0.04)
            func shaded(_ side: RailSide, _ i: Int) -> CGPoint {
                let normal = track.samples[wrap(i)].normal
                return point(track.railPoint(side, index: wrap(i), deformation: deformation) + normal * simd_dot(light, normal))
            }
            let shadow = CGMutablePath()
            let own = Array(start ... end)
            shadow.addLines(between: own.map { shaded(.left, $0) } + own.reversed().map { shaded(.right, $0) })
            shadow.closeSubpath()
            chunk.shadow.path = shadow
        }

        let rails = CGMutablePath()
        rails.addLines(between: (start ... end).map { rail(.left, $0) })
        rails.addLines(between: (start ... end).map { rail(.right, $0) })
        chunk.halo.path = rails
        chunk.core.path = rails

        if raised {
            // Diamonds rail to rail, the field's weave.
            let lattice = CGMutablePath()
            let road = track.leftWidth[start] + track.rightWidth[start]
            let knots = marks(start ..< end, every: road * 0.7).map(\.index) + [end]
            for (i, j) in zip(knots, knots.dropFirst()) {
                lattice.move(to: rail(.left, i))
                lattice.addLine(to: rail(.right, j))
                lattice.move(to: rail(.right, i))
                lattice.addLine(to: rail(.left, j))
            }
            chunk.lattice.path = lattice
        }

        // Gravity berms: a glow that deepens up to the rail, and chevrons
        // marching along it and into it -- the way a berm carries a ship.
        let bermLipPath = CGMutablePath()
        let bermCrestPath = CGMutablePath()
        let bermMoundPath = CGMutablePath()
        let hairpinLipPath = CGMutablePath()
        let hairpinMoundPath = CGMutablePath()
        let bermBands = (0 ..< 3).map { _ in CGMutablePath() }
        for side in RailSide.allCases {
            // Only where it is painted: the hold eases on past the ends.
            let run = (start ... end).filter { track.isBermed(side, at: wrap($0)) }
            func hairpin(_ i: Int) -> Bool { track.inHairpin[wrap(i)] }
            for i in run where i < end && track.isBermed(side, at: wrap(i + 1)) {
                let path = hairpin(i) ? hairpinLipPath : bermLipPath
                path.move(to: rail(side, i))
                path.addLine(to: rail(side, i + 1))
            }
            func inward(_ i: Int) -> SIMD2<Double> { -track.samples[wrap(i)].normal * side.sign }
            func bank(_ i: Int) -> Double { 0.4 * track.halfWidth(side, index: wrap(i)) * track.berm(side, at: wrap(i)) }
            // A mound of dirt heaped behind the rail, off the road: thin at
            // the ends of the whole painted run, swelling in its middle.
            // Drawn only -- the road and the hold are untouched.
            for stretch in Self.runs(of: run.filter(hairpin)) + Self.runs(of: run.filter { !hairpin($0) }) {
                var first = stretch[0], last = stretch[stretch.count - 1]
                while first > stretch[0] - count, track.isBermed(side, at: wrap(first - 1)) { first -= 1 }
                while last < stretch[stretch.count - 1] + count, track.isBermed(side, at: wrap(last + 1)) { last += 1 }
                let span = Double(max(1, last - first))
                func heap(_ i: Int) -> Double {
                    Self.bermMoundDepth * (0.25 + 0.75 * pow(sin(Double.pi * Double(i - first) / span), 0.7))
                }
                func behind(_ i: Int, _ share: Double) -> CGPoint {
                    point(track.railPoint(side, index: wrap(i), deformation: deformation) - inward(i) * (heap(i) * share))
                }
                let mound = stretch.allSatisfy(hairpin) ? hairpinMoundPath : bermMoundPath
                mound.addLines(between: stretch.map { rail(side, $0) } + stretch.reversed().map { behind($0, 1) })
                mound.closeSubpath()
                bermCrestPath.addLines(between: stretch.map { behind($0, 0.5) })
                for (band, path) in bermBands.enumerated() {
                    let share = Double(3 - band) / 3
                    let outer = stretch.map { rail(side, $0) }
                    let inner = stretch.reversed().map { i in
                        point(track.railPoint(side, index: wrap(i), deformation: deformation) + inward(i) * (bank(i) * share))
                    }
                    path.addLines(between: outer + inner)
                    path.closeSubpath()
                }
            }
        }
        chunk.bermLip.path = bermLipPath
        chunk.bermCrest.path = bermCrestPath
        chunk.bermMound.path = bermMoundPath
        chunk.hairpinLip.path = hairpinLipPath
        chunk.hairpinMound.path = hairpinMoundPath
        for (node, path) in zip(chunk.bermBands, bermBands) { node.path = path }

        // Gravity slopes: the pull is the same across the whole road, so the
        // glow always covers it edge to edge. Strength shows as intensity:
        // each band is laid only where the pull clears its threshold, so a
        // weak slope is one faint layer and a hard one stacks all three.
        // One pulling down the road, or back up it, tips to neither rail
        // and gets no glow -- the chevrons below say which way it pulls.
        let slopeBands = (0 ..< 3).map { _ in CGMutablePath() }
        func tilt(_ i: Int) -> Double { abs(track.slope(at: wrap(i))) }
        let bandFloor = [0.02, 0.5, 1.0]
        for low in RailSide.allCases {
            let high: RailSide = low == .left ? .right : .left
            for (band, path) in slopeBands.enumerated() {
                let run = (start ... end).filter { tilt($0) >= bandFloor[band] && (track.slope(at: wrap($0)) >= 0 ? RailSide.left : .right) == low }
                for stretch in Self.runs(of: run) {
                    let outer = stretch.map { rail(low, $0) }
                    let inner = stretch.reversed().map { i in
                        point(track.railPoint(high, index: wrap(i), deformation: deformation))
                    }
                    path.addLines(between: outer + inner)
                    path.closeSubpath()
                }
            }
        }
        // A pad is a faint patch under its chevrons.
        for pad in track.pads.indices {
            for i in start ..< end {
                guard let a = track.padEdges(pad, at: wrap(i)), let b = track.padEdges(pad, at: wrap(i + 1)) else { continue }
                slopeBands[0].addLines(between: [point(a.right), point(a.left), point(b.left), point(b.right)])
                slopeBands[0].closeSubpath()
            }
        }
        for (node, path) in zip(chunk.slopeBands, slopeBands) { node.path = path }

        // Kerbs on the inside of the tight stuff only.
        let red = CGMutablePath()
        let white = CGMutablePath()
        for side in RailSide.allCases {
            for i in start ..< end where track.curvature[i] * side.sign > 1.3 {
                let next = wrap(i + 1)
                let inset = side.sign * 0.012
                let a = track.railPoint(side, index: i, deformation: deformation) - track.samples[i].normal * inset
                let b = track.railPoint(side, index: next, deformation: deformation) - track.samples[next].normal * inset
                let stripe = (i / 4).isMultiple(of: 2) ? red : white
                stripe.move(to: point(a))
                stripe.addLine(to: point(b))
            }
        }
        chunk.kerbRed.path = red
        chunk.kerbWhite.path = white

        func marked(_ masks: [[Bool]]) -> CGMutablePath {
            let path = CGMutablePath()
            for side in RailSide.allCases {
                let mask = masks[side.rawValue]
                for i in start ..< end where mask[i] && mask[wrap(i + 1)] {
                    path.move(to: rail(side, i))
                    path.addLine(to: rail(side, i + 1))
                }
            }
            return path
        }
        chunk.kickers.path = marked(kickerMask)
        chunk.teeth.path = marked(teethMask)
        chunk.jumps.path = marked(jumpMask)

        // Bent rail glows hot, brighter the further it has gone.
        let dents = CGMutablePath()
        var deepest = 0.0
        for side in RailSide.allCases {
            for i in start ..< end {
                let depth = max(deformation.amount(side, at: i), deformation.amount(side, at: wrap(i + 1)))
                guard depth > 0.002 else { continue }
                deepest = max(deepest, depth)
                dents.move(to: rail(side, i))
                dents.addLine(to: rail(side, i + 1))
            }
        }
        chunk.dents.path = dents
        let heat = CGFloat(min(1, deepest / max(configuration.bendCap, 1e-6)))
        chunk.dents.strokeColor = Self.blend(Self.dentPale, Self.dentWarm, heat * 0.55).withAlphaComponent(0.6 + 0.4 * heat)
        chunk.ground.dirty = true
        chunk.rails.dirty = true
        if !red.isEmpty || !white.isEmpty { chunk.lines.dirty = true }
    }

    /// One shape node's path and paint, as a value a bake can carry off
    /// the main thread while the scene moves on.
    private struct Brush: @unchecked Sendable {
        let path: CGPath
        let fill: CGColor?
        let stroke: CGColor?
        let lineWidth: CGFloat
        let lineCap: CGLineCap
        let lineJoin: CGLineJoin
    }

    private static let bakesPerFrame = 3

    /// Every chunk's still paint is on the glass: nothing waiting to bake.
    var paintReady: Bool {
        isBuilt && chunks.allSatisfy { $0.paintings.allSatisfy { !$0.dirty && !$0.baking } }
    }
    /// The chunk the next frame's scan starts from, so a long track's
    /// chunks take turns. The grid sits on the last chunk, and with ruts
    /// carving four chunks a frame ahead of it in the scan, it never got
    /// a bake on Itzakadoozie.
    private var bakeCursor = 0

    /// Sends every painting whose paths changed since it was last drawn
    /// off to be stroked, a few a frame, and hangs each one on its sprite
    /// as it comes back. Paintings never yet baked go first, the rest in
    /// turn from `bakeCursor`.
    private func bakePaintings() {
        guard !chunks.isEmpty else { return }
        var due: [(chunk: Int, painting: Chunk.Painting)] = []
        for (index, chunk) in chunks.enumerated() {
            for painting in chunk.paintings where painting.dirty && !painting.baking && painting.sprite.texture == nil {
                due.append((index, painting))
            }
        }
        for step in chunks.indices {
            let index = (bakeCursor + step) % chunks.count
            for painting in chunks[index].paintings where painting.dirty && !painting.baking && painting.sprite.texture != nil {
                due.append((index, painting))
            }
        }
        let scale = displayScale
        for (index, painting) in due.prefix(Self.bakesPerFrame) {
            bake(painting, scale: scale)
            bakeCursor = (index + 1) % chunks.count
        }
    }

    /// The frame is the paths' bounds plus their line width, so round caps
    /// and joins fit; the bitmap is at the glass's pixel density and the
    /// sprite is sized in points, so the paint sits exactly where the
    /// shapes were.
    private func bake(_ painting: Chunk.Painting, scale: CGFloat) {
        painting.dirty = false
        let sprite = painting.sprite
        var frame = CGRect.null
        let brushes: [Brush] = painting.nodes.compactMap { node in
            guard let path = node.path, !path.isEmpty else { return nil }
            let fill = node.fillColor.cgColor
            let stroke = node.strokeColor.cgColor
            let brush = Brush(
                path: path,
                fill: fill.alpha > 0 ? fill : nil,
                stroke: stroke.alpha > 0 && node.lineWidth > 0 ? stroke : nil,
                lineWidth: node.lineWidth, lineCap: node.lineCap, lineJoin: node.lineJoin
            )
            guard brush.fill != nil || brush.stroke != nil else { return nil }
            frame = frame.union(path.boundingBoxOfPath.insetBy(dx: -node.lineWidth, dy: -node.lineWidth))
            return brush
        }
        guard !frame.isNull, frame.width.isFinite, frame.height.isFinite, frame.width < 8192, frame.height < 8192 else {
            sprite.texture = nil
            sprite.size = .zero
            return
        }
        frame = frame.insetBy(dx: -2, dy: -2).integral
        painting.baking = true
        Task.detached(priority: .userInitiated) {
            let image = Self.paint(brushes, in: frame, scale: scale)
            await MainActor.run {
                painting.baking = false
                guard let image else { return }
                sprite.texture = SKTexture(cgImage: image)
                sprite.size = frame.size
                sprite.position = CGPoint(x: frame.midX, y: frame.midY)
            }
        }
    }

    /// Strokes and fills `brushes` in order into a bitmap covering `frame`,
    /// `scale` pixels to the point. Core Graphics and SpriteKit both put y
    /// up, so the image lands on the sprite the way it was drawn.
    private nonisolated static func paint(_ brushes: [Brush], in frame: CGRect, scale: CGFloat) -> CGImage? {
        let width = Int((frame.width * scale).rounded(.up))
        let height = Int((frame.height * scale).rounded(.up))
        guard width > 0, height > 0,
              let context = CGContext(
                  data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                  space: CGColorSpaceCreateDeviceRGB(),
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              )
        else { return nil }
        context.scaleBy(x: scale, y: scale)
        context.translateBy(x: -frame.minX, y: -frame.minY)
        context.setAllowsAntialiasing(true)
        context.setShouldAntialias(true)
        for brush in brushes {
            if let fill = brush.fill {
                context.setFillColor(fill)
                context.addPath(brush.path)
                context.fillPath()
            }
            if let stroke = brush.stroke {
                context.setStrokeColor(stroke)
                context.setLineWidth(brush.lineWidth)
                context.setLineCap(brush.lineCap)
                context.setLineJoin(brush.lineJoin)
                context.addPath(brush.path)
                context.strokePath()
            }
        }
        return context.makeImage()
    }

    /// Consecutive indices split into unbroken runs, each at least two long.
    private static func runs(of indices: [Int]) -> [[Int]] {
        var runs: [[Int]] = []
        for i in indices {
            if let last = runs.last?.last, last + 1 == i { runs[runs.count - 1].append(i) } else { runs.append([i]) }
        }
        return runs.filter { $0.count >= 2 }
    }

    /// The samples in `range` where the lap crosses a multiple of `every`
    /// arc length, each with its beat in a three-beat march. Measured on
    /// the lap, not per chunk, so marks run on evenly across chunk seams.
    private func marks(_ range: Range<Int>, every: Double) -> [(index: Int, beat: Int)] {
        guard every > 1e-6 else { return [] }
        let count = track.samples.count
        return range.compactMap { i in
            let here = Int(track.samples[(i % count + count) % count].arcLength / every)
            let before = Int(track.samples[((i - 1) % count + count) % count].arcLength / every)
            return here != before ? (i, here % 3) : nil
        }
    }

    /// A slope's mark: three nested hexagons, one vertex pointing downhill,
    /// each smaller ring slid further downhill, so they bunch on the low
    /// side like the contour lines of a tilted bowl -- the harder the pull,
    /// the tighter they bunch. Ring k goes in `paths[k]`, so the cascade
    /// (outer ring lit first, then inward) runs downhill. The outer ring's
    /// downhill half is filled into `shading[level]`, deeper the harder it
    /// pulls, so a glance gives both the way and the strength.
    private func rings(into paths: [CGMutablePath], shading: [CGMutablePath], at centre: SIMD2<Double>, pointing direction: SIMD2<Double>, felt: Double, size: Double) {
        let side = SIMD2(-direction.y, direction.x)
        let bunch = 0.35 + 0.45 * min(1, felt / 2)
        switch FeatureInk.look.slopeMarks {
        case .rings: break
        case .chevrons:
            // Three chevrons in a file, the downhill one lit last.
            for k in 0 ..< 3 {
                let along = (Double(k) - 1) * size * (0.75 - 0.25 * bunch)
                chevron(into: paths[k], at: centre + direction * along, pointing: direction, size: size * 0.7)
            }
            return
        case .dots:
            // A row of dots downhill, each smaller than the last.
            for k in 0 ..< 3 {
                let along = (Double(k) - 1) * size * (0.8 - 0.3 * bunch)
                let radius = size * [0.26, 0.19, 0.12][k]
                let middle = point(centre + direction * along)
                let r = CGFloat(radius) * pointsPerUnit
                paths[k].addEllipse(in: CGRect(x: middle.x - r, y: middle.y - r, width: r * 2, height: r * 2))
            }
            return
        case .stripes:
            // Bars square to the pull, closing up downhill.
            for k in 0 ..< 3 {
                let along = (Double(k) - 1) * size * (0.7 - 0.3 * bunch)
                let middle = centre + direction * along
                let half = size * [0.9, 0.7, 0.5][k]
                paths[k].move(to: point(middle + side * half))
                paths[k].addLine(to: point(middle - side * half))
            }
            return
        }
        let level = felt < 0.7 ? 0 : felt < 1.4 ? 1 : 2
        // Edge middle at 90°, the three downhill corners, edge middle at -90°.
        let edge = cos(Double.pi / 6)
        let corners: [(Double, Double)] = [(.pi / 2, edge), (.pi / 3, 1), (0, 1), (-.pi / 3, 1), (-.pi / 2, edge)]
        let half: [CGPoint] = corners.map { angle, reach in
            let along: SIMD2<Double> = direction * cos(angle) + side * sin(angle)
            return point(centre + along * (size * reach))
        }
        shading[level].addLines(between: half)
        shading[level].closeSubpath()
        for (k, share) in [1.0, 0.64, 0.3].enumerated() {
            let radius = size * share
            let middle = centre + direction * (size - radius) * bunch
            let corners = (0 ..< 6).map { n -> CGPoint in
                let a = Double(n) * .pi / 3
                return point(middle + (direction * cos(a) + side * sin(a)) * radius)
            }
            paths[k].addLines(between: corners)
            paths[k].closeSubpath()
        }
    }

    /// A chevron, point first, `size` units long, added to `path`.
    private func chevron(into path: CGMutablePath, at centre: SIMD2<Double>, pointing direction: SIMD2<Double>, size: Double) {
        let side = SIMD2(-direction.y, direction.x)
        let tip = centre + direction * (size * 0.5)
        let back = centre - direction * (size * 0.5)
        path.move(to: point(back + side * (size * 0.6)))
        path.addLine(to: point(tip))
        path.addLine(to: point(back - side * (size * 0.6)))
    }

    /// Marks the chunks whose rails a new dent moved. A chunk draws its
    /// samples and the one past its end, and its tarmac laps a sample
    /// either side, so a sample on a seam marks the chunk across it too;
    /// one in the middle marks only its own. With ten ships grinding the
    /// rails, redrawing every dent's chunk and both neighbours in full on
    /// every revision was a tenth of a Mac host's main thread.
    private func refreshRails(_ deformation: RailDeformation) {
        let count = track.samples.count
        drawnRevision = deformation.revision
        guard drawnLeft.count == count, deformation.left.count == count, chunkOf.count == count, !chunks.isEmpty else { return }
        for i in 0 ..< count where deformation.left[i] != drawnLeft[i] || deformation.right[i] != drawnRight[i] {
            railDirty.insert(chunkOf[i])
            railDirty.insert(chunkOf[(i - 1 + count) % count])
            railDirty.insert(chunkOf[(i + 1) % count])
        }
        drawnLeft = deformation.left
        drawnRight = deformation.right
    }

    /// Redraws a few of the chunks waiting on dented rails, each at most
    /// `railRedrawInterval` apart, from the latest deformation -- a dent
    /// made since it was marked is drawn with it, and one made after
    /// marks it again.
    private func drainRailRedraws(_ deformation: RailDeformation) {
        var budget = Self.railRedrawsPerFrame
        let now = CACurrentMediaTime()
        for index in railDirty.sorted() {
            guard budget > 0 else { break }
            if let last = railDrawnAt[index], now - last < Self.railRedrawInterval { continue }
            railDirty.remove(index)
            if chunks.indices.contains(index) { drawRails(chunk: index, deformation: deformation) }
            railDrawnAt[index] = now
            budget -= 1
        }
    }

    /// Draws dynamic gravity ruts that get progressively darker and deeper from ship traffic.
    private func drawRuts(chunk index: Int, rutMap: TrackRutMap) {
        let chunk = chunks[index]
        let count = track.samples.count
        let start = spans[index].lowerBound
        let end = spans[index].upperBound
        func wrap(_ i: Int) -> Int { (i % count + count) % count }

        let rutPath = CGMutablePath()
        let lipPath = CGMutablePath()
        var maxWearInChunk = 0.0

        for i in start ..< end {
            let next = wrap(i + 1)
            let s1 = track.samples[i]
            let s2 = track.samples[next]
            for bin in 0 ..< TrackRutMap.binCount {
                let wear = (rutMap.wear(at: i, bin: bin) + rutMap.wear(at: next, bin: bin)) * 0.5
                guard wear > 0.025 else { continue }
                maxWearInChunk = max(maxWearInChunk, wear)
                let offset = TrackRutMap.normalizedOffset(forBin: bin)
                let width1 = offset >= 0 ? track.leftWidth[i] : track.rightWidth[i]
                let width2 = offset >= 0 ? track.leftWidth[next] : track.rightWidth[next]
                let p1 = point(s1.point + s1.normal * (offset * width1))
                let p2 = point(s2.point + s2.normal * (offset * width2))
                rutPath.move(to: p1)
                rutPath.addLine(to: p2)
                if wear > 0.12 {
                    let lip1 = CGPoint(x: p1.x + CGFloat(s1.normal.x) * 1.6, y: p1.y + CGFloat(s1.normal.y) * 1.6)
                    let lip2 = CGPoint(x: p2.x + CGFloat(s2.normal.x) * 1.6, y: p2.y + CGFloat(s2.normal.y) * 1.6)
                    lipPath.move(to: lip1)
                    lipPath.addLine(to: lip2)
                }
            }
        }

        chunk.ruts.path = rutPath
        chunk.rutLips.path = lipPath

        // Fine track-bin grooves preserve the old readable racing lines. They
        // are slightly wider than before, but never smear into a hull-wide band.
        let wearFactor = CGFloat(min(1.0, maxWearInChunk))
        chunk.ruts.lineWidth = stroke(0.020 + 0.024 * wearFactor, atLeast: 2.0)
        let alpha = min(0.88, 0.22 + 0.58 * wearFactor)
        chunk.ruts.strokeColor = SKColor(red: 0.010, green: 0.014, blue: 0.024, alpha: alpha)
        chunk.rutLips.lineWidth = stroke(0.008, atLeast: 0.8)
        chunk.rutLips.strokeColor = SKColor(white: 0.45, alpha: min(0.35, 0.10 + 0.25 * wearFactor))
        chunk.lines.dirty = true
    }

    /// Marks the chunks whose grooves changed since they were drawn. The
    /// map's revision moves on every tick a ship is rolling, and redrawing
    /// every chunk on each one rebuilt the whole lap's grooves ten times a
    /// second, at a cost that grew with every lap carved -- the race got
    /// laggier the longer it ran. The rails diff per sample the same way.
    private func refreshRuts(_ rutMap: TrackRutMap) {
        drawnRutRevision = rutMap.revision
        let count = track.samples.count
        let bins = TrackRutMap.binCount
        guard !chunks.isEmpty, chunkOf.count == count, rutMap.sampleCount == count, rutMap.wear.count == count * bins else { return }
        let wear = rutMap.wear
        guard drawnWear.count == wear.count else {
            rutDirty.formUnion(chunks.indices)
            drawnWear = wear
            return
        }
        for i in 0 ..< count {
            let base = i * bins
            var changed = false
            for b in base ..< base + bins where wear[b] != drawnWear[b] {
                changed = true
                break
            }
            guard changed else { continue }
            // A chunk's grooves run on to the sample past its end, so a
            // change there redraws the chunk before it as well.
            rutDirty.insert(chunkOf[i])
            rutDirty.insert(chunkOf[(i - 1 + count) % count])
        }
        drawnWear = wear
    }

    /// Redraws a few of the chunks waiting on new grooves. A chunk drawn
    /// late draws the latest map, and anything carved since the last look
    /// marks it again, so nothing is lost by spreading the work out.
    /// A chunk is redrawn at most `rutRedrawInterval` apart: every carve
    /// under every ship marks its chunk, and redrawing (and re-baking) a
    /// chunk per carve cost ~110 bakes a second late in a race.
    private func drainRutRedraws(_ rutMap: TrackRutMap) {
        var budget = Self.rutRedrawsPerFrame
        let now = CACurrentMediaTime()
        for index in rutDirty.sorted() {
            guard budget > 0 else { break }
            if let last = rutDrawnAt[index], now - last < Self.rutRedrawInterval { continue }
            rutDirty.remove(index)
            if chunks.indices.contains(index) { drawRuts(chunk: index, rutMap: rutMap) }
            rutDrawnAt[index] = now
            budget -= 1
        }
    }

    private func buildBackdrop() {
        var low = SIMD2<Double>(repeating: .greatestFiniteMagnitude)
        var high = -low
        for sample in track.samples {
            low = simd_min(low, sample.point)
            high = simd_max(high, sample.point)
        }

        // A faint dot grid fixed to the ground, out past the glass's edges.
        // One sprite with a fragment shader: as a shape node of thousands of
        // squares, the renderer copied every square's vertices again on
        // every frame, a tenth of a Mac's frame budget.
        let pad = 3.0
        let step = 0.25
        let side = max(1, 0.009 * pointsPerUnit)
        let x0 = ((low.x - pad) / step).rounded(.down) * step
        let y0 = ((low.y - pad) / step).rounded(.down) * step
        let cells = SIMD2(((high.x + pad - x0) / step).rounded(.up), ((high.y + pad - y0) / step).rounded(.up))
        let origin = point(SIMD2(x0, y0))
        let far = point(SIMD2(x0 + cells.x * step, y0 + cells.y * step))
        let ground = SKSpriteNode(texture: Self.blankTexture, size: CGSize(width: far.x - origin.x, height: far.y - origin.y))
        ground.anchorPoint = .zero
        ground.position = origin
        ground.zPosition = -5
        ground.shader = SKShader(source: Self.dotShaderSource, uniforms: [
            SKUniform(name: "u_cells", vectorFloat2: vector_float2(Float(cells.x), Float(cells.y))),
            SKUniform(name: "u_half", float: Float(side / (CGFloat(step) * pointsPerUnit) / 2)),
        ])
        if FeatureInk.look.grid { trackLayer.addChild(ground) }

        // The track's sky: its colour, its glow, and its landmarks hung
        // behind the road, dim enough that every ship still reads.
        let scenery = track.scenery
        backgroundColor = SceneryArt.background(scenery.theme)
        if let sky = SceneryArt.sky(scenery, size: size) {
            let wash = SKSpriteNode(texture: SKTexture(image: sky), size: size)
            wash.zPosition = -1
            starLayer.addChild(wash)
        }
        let scale = displayScale
        for landmark in scenery.landmarks {
            let side = CGFloat(landmark.size) * SceneryArt.scale(landmark.kind) * pointsPerUnit * SceneryArt.extent(landmark.kind) * 2
            guard side > 2 else { continue }
            let image = SceneryArt.image(landmark.kind, hue: landmark.hue, pixels: side * scale)
            let node = SKSpriteNode(texture: SKTexture(image: image), size: CGSize(width: side, height: side))
            node.position = point(landmark.position)
            node.zRotation = CGFloat(landmark.turn)
            node.alpha = SceneryArt.alpha(landmark.kind)
            node.zPosition = -8
            trackLayer.addChild(node)
        }

        // Stars across the glass itself; the view never moves, so neither do they.
        var seed: UInt64 = 0x9E37_79B9_7F4A_7C15
        func random() -> CGFloat {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return CGFloat(Double(seed >> 11) / Double(UInt64(1) << 53))
        }
        let stars = CGMutablePath()
        for _ in 0 ..< SceneryArt.starCount(scenery) {
            let x = (random() - 0.5) * size.width
            let y = (random() - 0.5) * size.height
            let r = 0.4 + random() * 0.7
            stars.addEllipse(in: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2))
        }
        let field = SKShapeNode(path: stars)
        field.fillColor = SceneryArt.starTint(scenery.theme)
        field.strokeColor = .clear
        starLayer.addChild(field)
    }

    private func addStartLine() {
        let sample = track.samples[0]
        let left = track.halfWidth(.left, index: 0)
        let right = track.halfWidth(.right, index: 0)
        let square = 0.022
        let checks = CGMutablePath()
        var lateral = -right
        var column = 0
        while lateral < left - 1e-9 {
            let next = min(left, lateral + square)
            for row in 0 ..< 2 where (column + row).isMultiple(of: 2) {
                let back = Double(row) * square - square
                let corners = [(lateral, back), (next, back), (next, back + square), (lateral, back + square)]
                checks.addLines(between: corners.map {
                    point(sample.point + sample.normal * $0.0 + sample.tangent * $0.1)
                })
                checks.closeSubpath()
            }
            lateral = next
            column += 1
        }
        let line = SKShapeNode(path: checks)
        line.fillColor = SKColor(white: 1, alpha: 0.9)
        line.strokeColor = .clear
        // Over the rails, berms and kickers, so nothing painted up to the
        // line runs across it; and up on the deck if the line is on one.
        line.zPosition = 6.5 + (track.isRaised(0) ? Self.deckLift : 0)
        trackLayer.addChild(line)
    }

    private func buildShips() {
        let radius = CGFloat(configuration.shipRadius) * pointsPerUnit
        for car in 0 ..< fieldSize {
            let hostCar = OnlineSeating.localCar(car, seat: colorSeat)
            let tint = ShipPalette.sk(hostCar)
            let path = hull(forCar: car).spec.outline.cgPath
            let box = path.boundingBoxOfPath
            let extent = max(abs(box.minX), abs(box.maxX), abs(box.minY), abs(box.maxY), 1)
            let scaleMultiplier: CGFloat = car == 0 ? 1.25 : 1.0
            let scale = radius * shipScale * scaleMultiplier / extent

            let body = SKShapeNode(path: path)
            body.setScale(scale)
            body.lineWidth = 0.6 / scale
            body.fillColor = tint.withAlphaComponent(0.95)
            body.strokeColor = .white
            body.zPosition = 3

            let glow = SKShapeNode(circleOfRadius: radius * (car == 0 ? 1.8 : 1.5))
            glow.fillColor = tint.withAlphaComponent(car == 0 ? 0.22 : 0.12)
            glow.strokeColor = .clear
            glow.zPosition = 1

            let flame = SKNode()
            flame.zPosition = 2

            let retroPath = CGMutablePath()
            for side in [1.0, -1.0] {
                retroPath.addLines(between: [
                    CGPoint(x: radius * 0.6, y: side * radius * 0.45),
                    CGPoint(x: radius * 1.6, y: side * radius * 0.95),
                    CGPoint(x: radius * 0.9, y: side * radius * 0.2),
                ])
                retroPath.closeSubpath()
            }
            let retro = SKShapeNode(path: retroPath)
            retro.fillColor = Self.arcColor.withAlphaComponent(0.75)
            retro.strokeColor = .clear
            retro.zPosition = 2

            // A prominent pulsing beacon ring so the pilot immediately recognizes their craft.
            var ring: SKShapeNode?
            if car == 0 {
                let marker = SKShapeNode(circleOfRadius: radius * 2.3)
                marker.strokeColor = SKColor(red: 0.30, green: 0.86, blue: 1.00, alpha: 0.9)
                marker.lineWidth = 1.8
                marker.fillColor = SKColor(red: 0.30, green: 0.86, blue: 1.00, alpha: 0.08)
                marker.zPosition = 0.5

                let pulseUp = SKAction.scale(to: 1.15, duration: 0.65)
                pulseUp.timingMode = .easeInEaseOut
                let pulseDown = SKAction.scale(to: 0.95, duration: 0.65)
                pulseDown.timingMode = .easeInEaseOut
                marker.run(SKAction.repeatForever(SKAction.sequence([pulseUp, pulseDown])))
                ring = marker
            }

            // The pilot's name, in the ship's colour, over everything on track.
            let tag = SKLabelNode(fontNamed: "AvenirNext-Heavy")
            tag.fontSize = 9
            tag.fontColor = tint
            tag.verticalAlignmentMode = .center
            tag.horizontalAlignmentMode = .center
            tag.zPosition = 55
            tag.isHidden = true
            actorLayer.addChild(tag)

            let velocityLine = SKShapeNode()
            velocityLine.strokeColor = tint.withAlphaComponent(0.4)
            velocityLine.lineWidth = 1.0
            velocityLine.zPosition = 10
            velocityLine.isHidden = true
            actorLayer.addChild(velocityLine)
            
            for node in [glow, flame, retro, body] + (ring.map { [$0] } ?? []) {
                actorLayer.addChild(node)
            }
            // Rivals sit under the pilot, so the pilot's hull is never lost in a pack.
            let lift = CGFloat(fieldSize - car) * 0.01
            for node in [glow, flame, retro, body, velocityLine] { node.zPosition += lift }
            let ship = Ship(
                body: body, glow: glow, flame: flame, retro: retro,
                ring: ring, tag: tag, velocityLine: velocityLine
            )
            ship.bodyScale = scale
            shapeFlame(ship, hull: hull(forCar: car))
            ships.append(ship)
        }
    }

    /// A guest's snapshot bolts carry owner -1 (the wire drops it), so `car`
    /// can be negative -- `hulls[-1]` crashed every guest at the first shot (b64).
    private func hull(forCar car: Int) -> Hull {
        hulls.indices.contains(car) ? hulls[car] : Hull.forCar(OnlineSeating.localCar(car, seat: colorSeat))
    }

    /// Swap hull outlines on the ships already on the track, keeping every
    /// other node: a guest's profile landing after the grid was drawn must
    /// not rebuild the rails under a race in progress.
    private func reshapeShips() {
        guard isBuilt else { return }
        let radius = CGFloat(configuration.shipRadius) * pointsPerUnit
        for (car, ship) in ships.enumerated() {
            let path = hull(forCar: car).spec.outline.cgPath
            guard ship.body.path != path else { continue }
            let box = path.boundingBoxOfPath
            let extent = max(abs(box.minX), abs(box.maxX), abs(box.minY), abs(box.maxY), 1)
            let scaleMultiplier: CGFloat = car == 0 ? 1.25 : 1.0
            ship.body.path = path
            ship.bodyScale = radius * shipScale * scaleMultiplier / extent
            ship.body.lineWidth = 0.6 / ship.bodyScale
            shapeFlame(ship, hull: hull(forCar: car))
        }
    }

    /// The hull's own engine from `Ships.json`: a plume at each nozzle on the
    /// tail, in its flame colour round a hot core, as long and as wide as the
    /// Ship Workshop drew it. Flame space has +x toward the nose, so a hull
    /// point (x, y) lands at (y, -x).
    private func shapeFlame(_ ship: Ship, hull: Hull) {
        let look = hull.look
        let scale = ship.bodyScale
        let length = 9 * CGFloat(look.flameLength) * scale
        let halfWidth = 3.5 * CGFloat(hull.spec.exhaustWidth) / CGFloat(look.nozzles) * scale
        func plume(_ length: CGFloat, _ halfWidth: CGFloat, _ colour: SIMD3<Double>, alpha: CGFloat) -> SKShapeNode {
            let path = CGMutablePath()
            path.addLines(between: [CGPoint(x: 0, y: halfWidth), CGPoint(x: -length, y: 0), CGPoint(x: 0, y: -halfWidth)])
            path.closeSubpath()
            let node = SKShapeNode(path: path)
            node.fillColor = SKColor(red: colour.x, green: colour.y, blue: colour.z, alpha: alpha)
            node.strokeColor = .clear
            return node
        }
        ship.flame.removeAllChildren()
        ship.flicker = CGFloat(look.flicker)
        for offset in look.nozzleOffsets {
            let outer = plume(length, halfWidth, look.flame, alpha: 0.95)
            outer.position = CGPoint(x: CGFloat(look.nozzleY) * scale, y: -CGFloat(offset) * scale)
            let core = plume(length * 0.55, halfWidth * 0.45, look.flameCore, alpha: 1)
            core.zPosition = 0.01
            outer.addChild(core)
            ship.flame.addChild(outer)
        }
    }

    // MARK: - Frame

    private func render() {
        guard let snapshot else { return }
        if abs(ianMazeCoverage - appliedIanMazeCoverage) > 0.001 {
            isBuilt = false
        }
        build()
        guard isBuilt else { return }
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
        drawWeapons(snapshot)
        drawAim(snapshot)
        if let pilot = snapshot.cars.first { impactMeter.position = point(pilot.position) }
        let now = CACurrentMediaTime()
        var dt = 1.0 / 60
        if let lastRenderTime {
            dt = min(0.1, now - lastRenderTime)
        }
        lastRenderTime = now

        updateLEDs(snapshot, dt: dt)
        let radius = CGFloat(configuration.shipRadius) * pointsPerUnit
        // A worn field used to spawn arcs and smoke without limit: a few a
        // frame, on ships in view, keeps the effects from reading as lag.
        var arcsLeft = 2
        var puffsLeft = 1
        for (index, car) in snapshot.cars.enumerated() where index < ships.count {
            let ship = ships[index]
            let position = point(car.position)
            let heading = CGFloat(car.heading)
            ship.body.position = position
            // Hull outlines point up; the engine's heading points right.
            ship.body.zRotation = heading - .pi / 2
            ship.glow.position = position
            ship.ring?.position = position
            ship.flame.position = position
            ship.flame.zRotation = heading
            ship.flame.isHidden = !car.thrusting || car.wrecked
            // A wreck stays where it blew up, a dark shell for the field to
            // steer round.
            ship.body.alpha = car.wrecked ? 0.3 : 1
            ship.glow.alpha = car.wrecked ? 0 : 1
            ship.ring?.alpha = car.wrecked ? 0 : 1
            if car.thrusting {
                // At the Lancet's 0.1 this is the old 0.75...1.2 jump.
                for plume in ship.flame.children {
                    plume.xScale = .random(in: (1 - 2.5 * ship.flicker) ... (1 + 2 * ship.flicker))
                }
            }
            ship.retro.position = position
            ship.retro.zRotation = heading
            ship.retro.isHidden = !car.retroing
            // The name sits under the ship on the glass whichever way the lap
            // is turned, and always reads upright.
            let defaultName = (UserDefaults.standard.string(forKey: "pilotCallsign") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let playerName = defaultName.isEmpty ? "YOU" : defaultName.uppercased()
            let name = tags[index] ?? (index == 0 ? playerName : nil)
            ship.tag.isHidden = name == nil
            if let name {
                if ship.tag.text != name { ship.tag.text = name }
                let turn = worldLayer.zRotation
                let drop = radius * shipScale * 1.3 + 5
                ship.tag.position = CGPoint(x: position.x - drop * sin(turn), y: position.y - drop * cos(turn))
                ship.tag.zRotation = -turn
            }
            
            // Ghost Line (Velocity Telemetry)
            if car.speed > 0.05, !car.wrecked {
                let velocityAngle = CGFloat(atan2(car.velocity.y, car.velocity.x))
                let lineLength = CGFloat(car.speed) * 20.0
                let path = CGMutablePath()
                path.move(to: .zero)
                path.addLine(to: CGPoint(x: lineLength, y: 0))
                ship.velocityLine.path = path
                ship.velocityLine.position = position
                ship.velocityLine.zRotation = velocityAngle
                ship.velocityLine.isHidden = false
            } else {
                ship.velocityLine.isHidden = true
            }

            // Up a ramp the hull grows a touch, and over the crest it moves
            // above the road it is crossing.
            let sample = min(max(0, car.sampleIndex), track.samples.count - 1)
            let raised = track.isRaised(sample)
            if raised != ship.raised {
                ship.raised = raised
                let shift = raised ? Self.deckLift : -Self.deckLift
                for node in [ship.body, ship.glow, ship.flame, ship.retro, ship.velocityLine] + (ship.ring.map { [$0] } ?? []) {
                    node.zPosition += shift
                }
            }
            let grow = 1 + 0.2 * CGFloat(track.height[sample])
            ship.body.setScale(ship.bodyScale * grow)
            ship.glow.setScale(grow)
            ship.ring?.setScale(grow)
            if car.railContact, snapshot.tick >= ship.heatTick &+ 3 {
                ship.heatTick = snapshot.tick
                heat(under: car, deformation: snapshot.deformation)
            }
            // Damage never recolours the ship -- its colour is who flies it.
            // It arcs more the worse it gets, and smokes past half.
            let damage = CGFloat(car.damage)
            if damage > 0.05, arcsLeft + puffsLeft > 0, cameraNode.contains(ship.body) {
                if arcsLeft > 0, CGFloat.random(in: 0 ... 1) < damage * 0.22 {
                    arcsLeft -= 1
                    arc(at: position, reach: radius * 2.2)
                }
                if puffsLeft > 0, damage > 0.5, CGFloat.random(in: 0 ... 1) < (damage - 0.5) * 0.35 {
                    puffsLeft -= 1
                    smoke(at: position, radius: radius)
                }
            }
        }
        if let pilot = snapshot.cars.first { showPull(under: pilot) }
        updateShake(dt: dt)
    }

    /// The view holds still, except to flinch when the pilot hits something.
    private func updateShake(dt: Double) {
        shake *= CGFloat(exp(-dt * 14))
        if spectating {
            updateSpectatorCamera(dt: dt)
        } else if pointsPerUnit > naturalPoints, let car = snapshot?.cars.first {
            let target = followTarget(car)
            let clampedX = min(max(target.x, -boundsMaxPan.x), boundsMaxPan.x) * cameraFollowAmount
            let clampedY = min(max(target.y, -boundsMaxPan.y), boundsMaxPan.y) * cameraFollowAmount

            // A gentle smooth on the centerline tracking. Because it ignores side-to-side car movement,
            // the camera will glide perfectly along the track like a progress meter.
            let smooth = 1.0 - CGFloat(exp(-dt * Double(cameraFollowSpeed)))
            panOffset = CGPoint(
                x: panOffset.x * (1 - smooth) + clampedX * smooth,
                y: panOffset.y * (1 - smooth) + clampedY * smooth
            )
        } else {
            let smooth = 1.0 - CGFloat(exp(-dt * Double(cameraFollowSpeed) * 0.58))
            panOffset = CGPoint(
                x: panOffset.x * (1 - smooth),
                y: panOffset.y * (1 - smooth)
            )
        }
        if !spectating {
            let smooth = 1.0 - CGFloat(exp(-dt * 6))
            viewScale += (1 - viewScale) * smooth
        }

        cameraNode.setScale(viewScale)
        cameraNode.position = shake > 0.2
            ? CGPoint(x: panOffset.x + .random(in: -shake ... shake), y: panOffset.y + .random(in: -shake ... shake))
            : panOffset
    }

    /// The middle of the play area, on the glass.
    private var areaMid: CGPoint {
        let playWidth = max(1, size.width - playInsets.left - playInsets.right)
        let playHeight = max(1, size.height - playInsets.top - playInsets.bottom)
        return CGPoint(x: -size.width / 2 + playInsets.left + playWidth / 2, y: -size.height / 2 + playInsets.bottom + playHeight / 2)
    }

    /// Where the camera sits to put a ship's stretch of road in the middle
    /// of the play area, at the race zoom.
    private func followTarget(_ car: CarState) -> CGPoint {
        // Extract the perfect centerline position so the camera ignores the car's side-to-side swerving
        let sample = min(max(0, car.sampleIndex), track.samples.count - 1)
        let centerWorld = car.position - track.samples[sample].normal * car.railOffset
        let sceneCenterPos = worldLayer.convert(point(centerWorld), to: self)
        return CGPoint(x: sceneCenterPos.x - areaMid.x, y: sceneCenterPos.y - areaMid.y)
    }

    /// Most a spectator can zoom out: the whole lap and a little sky.
    private var maximumViewScale: CGFloat {
        max(1.6, pointsPerUnit / max(1, naturalPoints) * 1.1)
    }

    private func updateSpectatorCamera(dt: Double) {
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
    private func clampedToTrack(_ camera: CGPoint) -> CGPoint {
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
    }

    /// Spectating: a one-finger drag moves the camera with the finger.
    func look(by move: CGSize) {
        guard spectating else { return }
        freeLook = true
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

    // MARK: - Effects

    func present(_ events: [TrackEvent]) {
        for event in events {
            switch event {
            case let .railStrike(car, position, severity, angle, impactSpeed):
                // Yellow means a kicker threw the ship. Only a kicker's
                // launch reports angle 0; a berm or a soft glance never does.
                if angle == 0 && impactSpeed > 0.4 {
                    kickerLaunchRing(at: point(position), heading: 0)
                }
                // A glance throws hot sparks and leaves the view alone; only
                // a real hit is red and makes the camera flinch.
                let impact = severity > FeedbackCenter.impactSeverity
                burst(at: point(position), intensity: severity, colour: impact ? Self.kerbColor : Self.dentColor)
                let shakeEnabled = UserDefaults.standard.object(forKey: "screenShake") as? Bool ?? true
                if car == 0, impact, shakeEnabled { shake = max(shake, 0.8 + 2.4 * CGFloat(severity)) }
            case let .shipContact(first, second, position, severity):
                burst(at: point(position), intensity: min(1, severity * 1.3), colour: .white)
                let shakeEnabled = UserDefaults.standard.object(forKey: "screenShake") as? Bool ?? true
                if (first == 0 || second == 0), shakeEnabled { shake = max(shake, 1 + 2.6 * CGFloat(severity)) }
            case let .boltFired(car, position):
                burst(at: point(position), intensity: 0.25, colour: boltColor(forCar: car))
            case let .boltHit(car, target, position):
                burst(at: point(position), intensity: 0.9, colour: boltColor(forCar: car))
                let shakeEnabled = UserDefaults.standard.object(forKey: "screenShake") as? Bool ?? true
                if target == 0, shakeEnabled { shake = max(shake, 2.2) }
            case let .ropeCast(_, target, from, to):
                // A beam switched on over nothing flashes once; a catch is
                // drawn every frame from the ropes in the snapshot.
                if target == nil { ropeFlash(from: point(from), to: point(to)) }
            case let .carWrecked(car, position, velocity, _):
                explode(at: point(position), velocity: point(velocity), colour: ShipPalette.sk(car))
                let shakeEnabled = UserDefaults.standard.object(forKey: "screenShake") as? Bool ?? true
                if car == 0, shakeEnabled { shake = max(shake, 5) }
            case let .impact(car, share) where car == 0:
                showImpact(share: share)
            case .ropeSnapped, .lapCompleted, .carFinished, .raceFinished, .impact, .launch, .relit:
                break
            }
        }
    }

    /// The shooter's hull colour from `Ships.json`, as the Ship Workshop set it.
    private func boltColor(forCar car: Int) -> SKColor {
        let primary = hull(forCar: car).look.primary
        return SKColor(red: primary.x, green: primary.y, blue: primary.z, alpha: 1)
    }
    private static let ropeColor = SKColor(red: 0.72, green: 0.45, blue: 1.0, alpha: 1)

    private func ropeFlash(from: CGPoint, to: CGPoint) {
        let path = CGMutablePath()
        path.move(to: from)
        path.addLine(to: to)
        let line = SKShapeNode(path: path)
        line.strokeColor = Self.ropeColor.withAlphaComponent(0.8)
        line.lineWidth = 1.5
        line.zPosition = 19
        effectLayer.addChild(line)
        line.run(.sequence([.fadeOut(withDuration: 0.18), .removeFromParent()]))
    }

    /// Bolts in flight and ropes holding, redrawn whole every frame: there
    /// are never more than a handful.
    private func drawWeapons(_ snapshot: TrackState) {
        // A rebuilt scene empties the effect layer.
        if ropeNode.parent == nil { effectLayer.addChild(ropeNode) }
        var bolts: [Hull: CGMutablePath] = [:]
        // Fast, narrow Star-Wars-style laser rods. Their heading is their
        // flight velocity, so a turned-around ship visibly fires backward.
        let length = max(12, 0.20 * pointsPerUnit)
        for bolt in snapshot.bolts {
            let at = point(bolt.position)
            let speed = simd_length(bolt.velocity)
            guard speed > 1e-6 else { continue }
            let direction = CGPoint(x: CGFloat(bolt.velocity.x / speed), y: CGFloat(bolt.velocity.y / speed))
            let tail = CGPoint(x: at.x - direction.x * length * 0.5, y: at.y - direction.y * length * 0.5)
            let tip = CGPoint(x: at.x + direction.x * length * 0.5, y: at.y + direction.y * length * 0.5)
            let path = bolts[hull(forCar: bolt.owner), default: CGMutablePath()]
            path.move(to: tail)
            path.addLine(to: tip)
            bolts[hull(forCar: bolt.owner)] = path
        }
        for hull in Set(bolts.keys).union(boltNodes.keys) {
            let node = boltNodes[hull] ?? {
                let node = SKShapeNode()
                node.glowWidth = 3
                node.zPosition = 19
                boltNodes[hull] = node
                return node
            }()
            // A rebuilt scene empties the effect layer.
            if node.parent == nil { effectLayer.addChild(node) }
            let primary = hull.look.primary
            node.strokeColor = SKColor(red: primary.x, green: primary.y, blue: primary.z, alpha: 1)
            node.path = bolts[hull]
            node.lineWidth = max(2, CGFloat(configuration.boltRadius) * pointsPerUnit * 0.8)
        }
        let ropes = CGMutablePath()
        for rope in snapshot.ropes where snapshot.cars.indices.contains(rope.owner) {
            ropes.move(to: point(snapshot.cars[rope.owner].position))
            switch rope.target {
            case .car(let target):
                guard snapshot.cars.indices.contains(target) else { continue }
                ropes.addLine(to: point(snapshot.cars[target].position))
            case .wall(let anchor):
                ropes.addLine(to: point(anchor))
            }
        }
        ropeNode.path = ropes
        ropeNode.lineWidth = .random(in: 1.5 ... 2.5)
    }

    /// While ready: the tractor beam's exact catch volume off the nose -- a
    /// thin tube opening into its narrow cone, cut short by the rail ahead --
    /// and a ring on what it would grab. Faint while the pad is up, lit
    /// while the beam is on and sweeping.
    private func drawAim(_ snapshot: TrackState) {
        for node in [aimNode, aimMark] where node.parent == nil { effectLayer.addChild(node) }
        guard aimReady, let car = snapshot.cars.first, !car.wrecked, car.finishSeconds == nil else {
            aimNode.isHidden = true
            aimMark.isHidden = true
            return
        }
        let cast = TrackEngine.castRope(from: 0, charge: 1, state: snapshot, track: track, configuration: configuration)
        let nose = SIMD2(cos(car.heading), sin(car.heading))
        let side = SIMD2(-nose.y, nose.x)
        let length = max(0.01, simd_dot(cast.end - car.position, nose))
        let tube = configuration.shipRadius * configuration.ropeCatch
        let spread = tan(configuration.beamHalfAngle)
        let opens = min(length, tube / max(spread, 1e-6))
        let far = max(tube, length * spread)
        let wedge = CGMutablePath()
        wedge.move(to: point(car.position + side * tube))
        wedge.addLine(to: point(car.position + nose * opens + side * tube))
        wedge.addLine(to: point(car.position + nose * length + side * far))
        wedge.addLine(to: point(car.position + nose * length - side * far))
        wedge.addLine(to: point(car.position + nose * opens - side * tube))
        wedge.addLine(to: point(car.position - side * tube))
        wedge.closeSubpath()
        aimNode.path = wedge
        aimNode.isHidden = false
        let lit: CGFloat = beamOn ? 1 : 0.45
        let radius = CGFloat(configuration.shipRadius) * pointsPerUnit
        switch cast.target {
        case .car(let target):
            aimNode.strokeColor = Self.ropeColor.withAlphaComponent(0.5 * lit)
            aimNode.fillColor = Self.ropeColor.withAlphaComponent(0.16 * lit)
            aimMark.position = point(snapshot.cars[target].position)
            aimMark.setScale(radius * shipScale * 1.6)
            aimMark.strokeColor = Self.ropeColor.withAlphaComponent(0.75)
            aimMark.lineWidth = 2 / aimMark.xScale
            aimMark.isHidden = false
        case .wall:
            aimNode.strokeColor = .white.withAlphaComponent(0.35 * lit)
            aimNode.fillColor = .white.withAlphaComponent(0.08 * lit)
            aimMark.position = point(cast.end)
            aimMark.setScale(max(4, radius * 0.8))
            aimMark.strokeColor = .white.withAlphaComponent(0.65)
            aimMark.lineWidth = 2 / aimMark.xScale
            aimMark.isHidden = false
        case nil:
            aimNode.strokeColor = Self.ropeColor.withAlphaComponent(0.25 * lit)
            aimNode.fillColor = Self.ropeColor.withAlphaComponent(0.07 * lit)
            aimMark.isHidden = true
        }
    }

    /// Crash Out: an arc round the pilot's ship, as full as the hit came to
    /// the limit, green to red. A full ring is a wreck; most of one says so.
    private func showImpact(share: Double) {
        guard share >= 0.2 else { return }
        let fill = min(1, share)
        let colour = SKColor(hue: CGFloat(0.33 * (1 - fill)), saturation: 0.95, brightness: 1, alpha: 1)
        let radius = max(14, 0.09 * pointsPerUnit)
        impactMeter.removeAllChildren()
        impactMeter.removeAllActions()
        impactMeter.alpha = 1
        let track = SKShapeNode(circleOfRadius: radius)
        track.strokeColor = SKColor.white.withAlphaComponent(0.18)
        track.lineWidth = 3
        impactMeter.addChild(track)
        let arc = CGMutablePath()
        arc.addArc(center: .zero, radius: radius, startAngle: .pi / 2, endAngle: .pi / 2 - 2 * .pi * CGFloat(fill), clockwise: true)
        let gauge = SKShapeNode(path: arc)
        gauge.strokeColor = colour
        gauge.lineWidth = 4
        gauge.lineCap = .round
        impactMeter.addChild(gauge)
        if share >= 0.8 && share < 1 {
            let label = SKLabelNode(text: "NEAR MISS \(Int((share * 100).rounded()))%")
            label.fontName = "Menlo-Bold"
            label.fontSize = 11
            label.fontColor = colour
            label.position = CGPoint(x: 0, y: radius + 8)
            impactMeter.addChild(label)
        }
        impactMeter.run(.sequence([.wait(forDuration: share >= 0.8 ? 1.0 : 0.55), .fadeOut(withDuration: 0.35)]))
    }

    /// Crash Out: the ship goes up in its own colour.
    private func explode(at position: CGPoint, velocity: CGPoint, colour: SKColor) {
        burst(at: position, intensity: 1, colour: colour)
        burst(at: position, intensity: 1, colour: SKColor(red: 1, green: 0.55, blue: 0.1, alpha: 1))
        let flash = SKShapeNode(circleOfRadius: 8)
        flash.fillColor = SKColor(red: 1, green: 0.8, blue: 0.3, alpha: 0.8)
        flash.strokeColor = .white
        flash.lineWidth = 2
        flash.position = position
        flash.zPosition = 20
        effectLayer.addChild(flash)
        flash.run(.sequence([
            .group([.scale(to: 4.5, duration: 0.45), .fadeOut(withDuration: 0.45)]),
            .removeFromParent(),
        ]))
        
        // Debris keeps the wreck's drift plus its own ejection impulse. There
        // is no gravity or drag here: every piece travels in a straight line
        // at constant speed while it tumbles.
        for _ in 0..<35 {
            let width = CGFloat.random(in: 2...8)
            let height = CGFloat.random(in: 2...8)
            let debris = SKShapeNode(rectOf: CGSize(width: width, height: height), cornerRadius: 1)
            let isShipColour = Bool.random()
            debris.fillColor = isShipColour ? colour : (Bool.random() ? .gray : SKColor(red: 1, green: 0.5, blue: 0.1, alpha: 1))
            debris.strokeColor = .clear
            debris.position = position
            debris.zPosition = 21
            effectLayer.addChild(debris)
            
            let angle = CGFloat.random(in: 0...(2 * .pi))
            let ejectionSpeed = CGFloat.random(in: 80...260)
            let duration = TimeInterval.random(in: 0.9...1.8)
            let drift = CGVector(
                dx: velocity.x + cos(angle) * ejectionSpeed,
                dy: velocity.y + sin(angle) * ejectionSpeed
            )

            let move = SKAction.move(by: drift, duration: duration)
            move.timingMode = .linear
            let spin = SKAction.rotate(byAngle: CGFloat.random(in: -15...15), duration: duration)
            let fade = SKAction.sequence([.wait(forDuration: duration * 0.65), .fadeOut(withDuration: duration * 0.35)])
            
            debris.run(.sequence([
                .group([move, spin, fade]),
                .removeFromParent()
            ]))
        }
    }

    private func kickerLaunchRing(at position: CGPoint, heading: CGFloat) {
        let ring = SKShapeNode(circleOfRadius: 10)
        ring.strokeColor = SKColor(red: 1.0, green: 0.92, blue: 0.15, alpha: 0.9)
        ring.lineWidth = 2.5
        ring.fillColor = SKColor(red: 1.0, green: 0.85, blue: 0.1, alpha: 0.25)
        ring.position = position
        ring.zPosition = 18
        effectLayer.addChild(ring)
        ring.run(.sequence([
            .group([
                .scale(to: 3.2, duration: 0.32),
                .fadeOut(withDuration: 0.32)
            ]),
            .removeFromParent()
        ]))
    }

    private func burst(at position: CGPoint, intensity: Double, colour: SKColor) {
        let sparks = 4 + Int(8 * intensity)
        let reach = (0.035 + 0.11 * intensity) * pointsPerUnit
        let size = max(0.7, 0.007 * pointsPerUnit)
        for index in 0 ..< sparks {
            let spark = SKShapeNode(circleOfRadius: size)
            spark.fillColor = index.isMultiple(of: 3) ? .white : colour
            spark.strokeColor = .clear
            spark.position = position
            effectLayer.addChild(spark)
            let angle = Double(index) / Double(sparks) * 2 * .pi + .random(in: -0.3 ... 0.3)
            spark.run(.sequence([
                .group([
                    .move(by: CGVector(dx: cos(angle) * reach, dy: sin(angle) * reach), duration: 0.32),
                    .fadeOut(withDuration: 0.32),
                ]),
                .removeFromParent(),
            ]))
        }
    }

    /// A ship riding a rail heats it: a short stretch under the hull flashes
    /// white-hot and cools to orange behind it, brighter the faster it goes.
    private func heat(under car: CarState, deformation: RailDeformation) {
        let placement = track.placement(of: car.position, near: car.sampleIndex)
        let side: RailSide = placement.offset >= 0 ? .left : .right
        let count = track.samples.count
        let path = CGMutablePath()
        path.addLines(between: (-3 ... 3).map {
            point(track.railPoint(side, index: (placement.sampleIndex + $0 + count) % count, deformation: deformation))
        })
        let glow = CGFloat(min(1, car.speed / max(configuration.terminalSpeed, 1e-6)))
        let lift = track.isRaised(placement.sampleIndex) ? Self.deckLift : 0
        let halo = SKShapeNode(path: path)
        halo.strokeColor = Self.dentColor.withAlphaComponent(0.3 + 0.35 * glow)
        halo.lineWidth = stroke(0.045, atLeast: 3)
        halo.lineCap = .round
        halo.zPosition = 7 + lift
        let core = SKShapeNode(path: path)
        core.strokeColor = SKColor(red: 1, green: 0.94, blue: 0.72, alpha: 0.55 + 0.45 * glow)
        core.lineWidth = stroke(0.015, atLeast: 1.2)
        core.lineCap = .round
        core.zPosition = 7.1 + lift
        trackLayer.addChild(halo)
        trackLayer.addChild(core)
        halo.run(.sequence([.fadeOut(withDuration: 0.9), .removeFromParent()]))
        core.run(.sequence([.fadeOut(withDuration: 0.3), .removeFromParent()]))
    }

    /// A damage arc from the pool: a worn field used to make and tear down
    /// a shape node most frames, and the churn read as lag late in a race.
    /// With every arc in the pool still lit, this one goes unseen.
    private func arc(at position: CGPoint, reach: CGFloat) {
        let bolt: SKShapeNode
        if let free = arcPool.first(where: { $0.parent == nil }) {
            bolt = free
        } else if arcPool.count < Self.arcPoolSize {
            bolt = SKShapeNode()
            bolt.strokeColor = Self.arcColor
            bolt.lineWidth = 0.8
            arcPool.append(bolt)
        } else {
            return
        }
        let path = CGMutablePath()
        let start = Double.random(in: 0 ..< 2 * .pi)
        path.move(to: position)
        for step in 1 ... 3 {
            let angle = start + .random(in: -0.7 ... 0.7)
            let hop = reach * CGFloat(step) / 3
            path.addLine(to: CGPoint(x: position.x + cos(angle) * hop, y: position.y + sin(angle) * hop))
        }
        bolt.removeAllActions()
        bolt.path = path
        bolt.alpha = 1
        effectLayer.addChild(bolt)
        bolt.run(.sequence([.fadeOut(withDuration: 0.12), .removeFromParent()]))
    }

    /// A smoke puff from the pool; every ship is the same size, so one
    /// circle serves them all and no puff is ever shaped twice.
    private func smoke(at position: CGPoint, radius: CGFloat) {
        if smokeRadius != radius {
            smokePool.forEach { $0.removeFromParent() }
            smokePool = []
            smokeRadius = radius
        }
        let puff: SKShapeNode
        if let free = smokePool.first(where: { $0.parent == nil }) {
            puff = free
        } else if smokePool.count < Self.smokePoolSize {
            puff = SKShapeNode(circleOfRadius: radius * 0.6)
            puff.fillColor = SKColor(white: 0.55, alpha: 0.35)
            puff.strokeColor = .clear
            smokePool.append(puff)
        } else {
            return
        }
        puff.removeAllActions()
        puff.setScale(1)
        puff.alpha = 1
        puff.position = position
        effectLayer.addChild(puff)
        puff.run(.sequence([
            .group([.scale(to: 2.6, duration: 0.7), .fadeOut(withDuration: 0.7)]),
            .removeFromParent(),
        ]))
    }

    /// The pull arrow: an arrow a hull and a half long, pointing +x, that
    /// `showPull` turns the way the slope under the pilot pulls.
    private func buildPullArrow() {
        let radius = CGFloat(configuration.shipRadius) * pointsPerUnit
        let path = CGMutablePath()
        let tail = radius * 1.5
        let tip = radius * 3.4
        let head = radius * 0.7
        path.move(to: CGPoint(x: tail, y: 0))
        path.addLine(to: CGPoint(x: tip, y: 0))
        path.move(to: CGPoint(x: tip - head, y: head))
        path.addLine(to: CGPoint(x: tip, y: 0))
        path.addLine(to: CGPoint(x: tip - head, y: -head))
        pullArrow.path = path
        pullArrow.strokeColor = Self.slopeColor
        pullArrow.lineWidth = max(2, radius * 0.22)
        pullArrow.lineCap = .round
        pullArrow.lineJoin = .round
        pullArrow.zPosition = 20
        pullArrow.isHidden = true
        if pullArrow.parent == nil { effectLayer.addChild(pullArrow) }
    }

    /// On a slope, the pilot's ship wears an arrow pointing the exact way
    /// it is being pulled, brighter and longer the harder the pull; off
    /// one, nothing. The road's chevrons say the same from above, but the
    /// arrow is on the ship, whatever the zoom.
    private func showPull(under car: CarState) {
        let sample = min(max(0, car.sampleIndex), track.samples.count - 1)
        let pull = track.slopeVector(at: sample)
        let felt = simd_length(pull)
        guard felt > 0.05, !car.wrecked else {
            pullArrow.isHidden = true
            return
        }
        pullArrow.isHidden = false
        pullArrow.position = point(car.position)
        pullArrow.zRotation = CGFloat(atan2(pull.y, pull.x))
        let share = CGFloat(min(1, felt))
        pullArrow.setScale(0.75 + 0.45 * share)
        pullArrow.alpha = 0.45 + 0.5 * share
    }

    // MARK: - Helpers

    private func point(_ world: SIMD2<Double>) -> CGPoint {
        CGPoint(x: CGFloat(world.x) * pointsPerUnit, y: CGFloat(world.y) * pointsPerUnit)
    }

    private static func blend(_ a: SKColor, _ b: SKColor, _ t: CGFloat) -> SKColor {
        var ar: CGFloat = 0, ag: CGFloat = 0, ab: CGFloat = 0, aa: CGFloat = 0
        var br: CGFloat = 0, bg: CGFloat = 0, bb: CGFloat = 0, ba: CGFloat = 0
        a.getRed(&ar, green: &ag, blue: &ab, alpha: &aa)
        b.getRed(&br, green: &bg, blue: &bb, alpha: &ba)
        let t = max(0, min(1, t))
        return SKColor(red: ar + (br - ar) * t, green: ag + (bg - ag) * t, blue: ab + (bb - ab) * t, alpha: aa + (ba - aa) * t)
    }
}
