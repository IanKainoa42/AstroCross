import SceneKit
import SwiftUI
import UIKit
import WARBLECore
import simd

/// The real 3D race view, phase 1 (Ian 2026-12-25: "I don't want faked. I
/// want real."). The track is an actual mesh built from the simulation's own
/// geometry, the ships are solid models, and a camera tilted
/// `Race3DStage.tiltDegrees` from straight down looks at them. Nothing is
/// drawn on to suggest height: a slope is lower because its vertices are.
///
/// Drawing only. It reads `TrackGeometry`, `TrackConfiguration` and each
/// frame's `TrackState`, and never writes to any of them, so physics, the
/// wire and the fingerprints do not move. Off unless `warble.view3D` is set;
/// the SpriteKit scene still runs underneath (it gates the start and owns
/// the effects, which are not in 3D yet).

// MARK: - The surface

/// How high the road is at any sample and offset. The simulation stores
/// decks as heights but slopes, berms and hills as pulls, so this turns each
/// pull into the shape that would cause it. The gains are how tall things
/// look, not how they race.
struct Race3DSurface {
    let track: TrackGeometry
    /// One ship radius, the yardstick for every height here.
    let unit: Double
    private(set) var base: [Double]
    private(set) var left: [Double]
    private(set) var right: [Double]
    private var bowlLeft: [(foot: Double, depth: Double, strength: Double)?]
    private var bowlRight: [(foot: Double, depth: Double, strength: Double)?]
    private var padCentres: [SIMD2<Double>]
    /// The cross slope, eased along the road so a slope does not start as a step.
    private(set) var cross: [Double]

    /// Rise of one bridge level, in ship radii.
    static let tierLift = 3.2
    /// Road tilt per unit of slope pull (rise over run).
    static let crossGrade = 0.3
    static let alongGrade = 0.22
    static let padGrade = 0.3
    /// Heights of the lip of an outside berm, an inside berm's ridge, a
    /// hairpin's hill and a bank turn's bank, in ship radii.
    static let bermHeight = 1.7
    static let insideHeight = 0.5
    static let hillHeight = 1.6
    static let bankHeight = 1.3

    init(track: TrackGeometry, configuration: TrackConfiguration) {
        self.track = track
        unit = configuration.shipRadius
        let count = track.samples.count
        left = (0 ..< count).map { track.halfWidth(.left, index: $0) }
        right = (0 ..< count).map { track.halfWidth(.right, index: $0) }

        // Decks are real heights. A slope down the road is a grade: add it
        // up round the lap, then take out the drift so the lap closes.
        var along = Array(repeating: 0.0, count: count)
        var sum = 0.0
        for i in 0 ..< count {
            along[i] = sum
            let pull = max(-2, min(2, track.slopeAlong.indices.contains(i) ? track.slopeAlong[i] : 0))
            sum -= pull * Self.alongGrade * track.segmentLength[i]
        }
        let total = max(track.totalLength, 1e-9)
        base = (0 ..< count).map { i in
            let deck = track.deck.indices.contains(i) ? track.deck[i] : 0
            return deck * Self.tierLift * configuration.shipRadius + along[i] - sum * track.samples[i].arcLength / total
        }

        func bowl(_ side: RailSide, _ i: Int) -> (foot: Double, depth: Double, strength: Double)? {
            guard let profile = TrackEngine.bowlProfile(side: side, index: i, track: track, configuration: configuration) else { return nil }
            return (profile.foot, max(profile.depth, 1e-6), min(1, track.berm(side, at: i)))
        }
        bowlLeft = (0 ..< count).map { bowl(.left, $0) }
        bowlRight = (0 ..< count).map { bowl(.right, $0) }
        // A slope's pull switches on at a sample; the road cannot. Ease it in
        // over a few ship lengths.
        let spacing = max(1e-6, track.totalLength / Double(max(1, count)))
        let reach = max(1, Int((configuration.shipRadius * 4 / spacing).rounded()))
        var eased = (0 ..< count).map { max(-2, min(2, track.slope.indices.contains($0) ? track.slope[$0] : 0)) }
        for _ in 0 ..< 2 {
            let source = eased
            for i in 0 ..< count {
                var total = 0.0
                for k in -reach ... reach { total += source[((i + k) % count + count) % count] }
                eased[i] = total / Double(2 * reach + 1)
            }
        }
        cross = eased
        // A berm grows out of the road along its length too; a berm only a
        // few samples long would otherwise stand up as a fin.
        func grown(_ bowls: [(foot: Double, depth: Double, strength: Double)?]) -> [(foot: Double, depth: Double, strength: Double)?] {
            var strength = bowls.map { $0?.strength ?? 0 }
            for _ in 0 ..< 2 {
                let source = strength
                for i in 0 ..< count {
                    var total = 0.0
                    for k in -reach ... reach { total += source[((i + k) % count + count) % count] }
                    strength[i] = total / Double(2 * reach + 1)
                }
            }
            return bowls.indices.map { i in bowls[i].map { ($0.foot, $0.depth, min($0.strength, strength[i])) } }
        }
        bowlLeft = grown(bowlLeft)
        bowlRight = grown(bowlRight)
        padCentres = track.pads.map { pad in
            let i = min(max(0, pad.centre), count - 1)
            return track.samples[i].point + track.samples[i].normal * track.offset(across: pad.across, at: i)
        }
    }

    /// Height of the road surface at a sample, `offset` from the centreline
    /// (positive toward the left rail).
    func height(_ i: Int, _ offset: Double) -> Double {
        var h = base[i]
        // A cross slope pulls toward the side that is lower.
        h -= cross[i] * offset * Self.crossGrade
        // A pad is a patch of road tilted the way it pulls.
        if !track.pads.isEmpty {
            let across = track.across(offset: offset, at: i)
            let here = track.samples[i].point + track.samples[i].normal * offset
            for (index, pad) in track.pads.enumerated() where pad.warp == 0 {
                let weight = pad.weights[i]
                guard weight > 0 else { continue }
                let side = 1 - Self.smoothstep(max(0, pad.half - 0.2), pad.half, abs(across - pad.across))
                guard side > 0 else { continue }
                let direction = track.padDirection(index, at: i)
                let run = simd_dot(here - padCentres[index], direction)
                h -= weight * side * min(TrackBlueprint.slopeMaxDepth, pad.depth) * Self.padGrade * run
            }
        }
        // An outside berm climbs from its foot to the rail.
        if let bowl = bowlLeft[i] {
            let t = min(1.15, max(0, (offset - bowl.foot) / bowl.depth))
            h += Self.bermHeight * unit * bowl.strength * t * t
        }
        if let bowl = bowlRight[i] {
            let t = min(1.15, max(0, (-offset - bowl.foot) / bowl.depth))
            h += Self.bermHeight * unit * bowl.strength * t * t
        }
        // A hairpin's hill and a bank turn's bank rise toward the outside.
        h += rise(track.hairpinHill, i, offset) * Self.hillHeight * unit
        h += rise(track.bankTurn, i, offset) * Self.bankHeight * unit
        // An inside berm is a ridge along its line.
        for lane in track.insideLanes where lane.strength.indices.contains(i) && lane.strength[i] > 0.001 {
            let half = max(1e-6, 0.35 * track.lineWidth[i] * lane.thickness(at: i))
            let q = abs(offset - lane.offset[i]) / half
            if q < 1 {
                let k = 1 - q * q
                h += Self.insideHeight * unit * min(1, lane.strength[i]) * k * k
            }
        }
        return h
    }

    private static func smoothstep(_ a: Double, _ b: Double, _ x: Double) -> Double {
        guard b > a else { return x < a ? 0 : 1 }
        let t = min(1, max(0, (x - a) / (b - a)))
        return t * t * (3 - 2 * t)
    }

    /// 0...1 up the outside of a hill whose push is `values[i]` (positive
    /// pushes toward the left rail, so the right side is the high one).
    private func rise(_ values: [Double], _ i: Int, _ offset: Double) -> Double {
        guard values.indices.contains(i), values[i] != 0 else { return 0 }
        let high = values[i] > 0 ? -1.0 : 1.0
        let width = high > 0 ? left[i] : right[i]
        let t = min(1, max(0, high * offset / max(width, 1e-6)))
        return abs(values[i]) * t * t
    }

    /// The surface's upward normal under a ship.
    func normal(_ i: Int, _ offset: Double) -> SIMD3<Double> {
        let count = track.samples.count
        let step = unit * 0.5
        let lo = max(-right[i], offset - step), hi = min(left[i], offset + step)
        let across = hi > lo ? (height(i, hi) - height(i, lo)) / (hi - lo) : 0
        let next = (i + 1) % count, back = (i + count - 1) % count
        let run = track.segmentLength[back] + track.segmentLength[i]
        let along = run > 1e-9 ? (height(next, offset) - height(back, offset)) / run : 0
        let sample = track.samples[i]
        let gradient = sample.normal * across + sample.tangent * along
        return simd_normalize(SIMD3(-gradient.x, -gradient.y, 1))
    }

    /// What the road is at a spot, as how much of each feature's colour to mix in.
    func feature(_ i: Int, _ offset: Double) -> (slope: Double, berm: Double, inside: Double, hill: Double, bank: Double) {
        var slope = min(1, simd_length(track.slopeVector(at: i)) * 0.6)
        if !track.pads.isEmpty { slope = max(slope, min(1, simd_length(track.padPull(at: i, offset: offset)) * 0.6)) }
        var berm = 0.0
        if let bowl = bowlLeft[i] { berm = max(berm, bowl.strength * min(1, max(0, (offset - bowl.foot) / bowl.depth))) }
        if let bowl = bowlRight[i] { berm = max(berm, bowl.strength * min(1, max(0, (-offset - bowl.foot) / bowl.depth))) }
        var inside = 0.0
        for lane in track.insideLanes where lane.strength.indices.contains(i) && lane.strength[i] > 0.001 {
            let half = max(1e-6, 0.35 * track.lineWidth[i] * lane.thickness(at: i))
            let q = abs(offset - lane.offset[i]) / half
            if q < 1 { inside = max(inside, min(1, lane.strength[i]) * (1 - q * q)) }
        }
        return (slope, berm, inside, rise(track.hairpinHill, i, offset), rise(track.bankTurn, i, offset))
    }
}

// MARK: - The stage

@MainActor
final class Race3DStage {
    /// Camera tilt from straight down (Ian picked 35 of 0 / 35 / 55).
    static let tiltDegrees = 35.0
    /// Scene units per world unit, so a ship is a few units across.
    static let scale = 100.0
    /// Road strips across the track, bunched toward the rails where berms are.
    static let columns = 16
    /// Camera distance from the ship it follows, in ship radii.
    static let cameraDistance = 50.0
    static let fieldOfView = 38.0

    let scene = SCNScene()
    let cameraNode = SCNNode()
    private let trackNode = SCNNode()
    private let shipLayer = SCNNode()
    private let sun = SCNNode()
    private var surface: Race3DSurface?
    private var builtKey = ""
    private var ships: [(node: SCNNode, flame: SCNNode, hull: Hull, tint: Int)] = []
    private var focus: SIMD3<Float>?

    init() {
        scene.background.contents = UIColor(red: 0.024, green: 0.027, blue: 0.047, alpha: 1)
        scene.rootNode.addChildNode(trackNode)
        scene.rootNode.addChildNode(shipLayer)

        let camera = SCNCamera()
        camera.fieldOfView = Self.fieldOfView
        camera.zNear = 1
        camera.zFar = 6000
        cameraNode.camera = camera
        cameraNode.eulerAngles.x = Float(Self.tiltDegrees * .pi / 180)
        scene.rootNode.addChildNode(cameraNode)

        let ambient = SCNNode()
        ambient.light = SCNLight()
        ambient.light?.type = .ambient
        ambient.light?.intensity = 420
        scene.rootNode.addChildNode(ambient)

        let light = SCNLight()
        light.type = .directional
        light.intensity = 900
        light.castsShadow = true
        light.shadowColor = UIColor(white: 0, alpha: 0.55)
        light.shadowRadius = 4
        light.shadowSampleCount = 8
        light.shadowMapSize = CGSize(width: 2048, height: 2048)
        light.orthographicScale = 60
        light.automaticallyAdjustsShadowProjection = true
        sun.light = light
        // From the upper left of the screen, well above the road.
        sun.look(at: SCNVector3(0.55, -0.45, -1), up: SCNVector3(0, 1, 0), localFront: SCNVector3(0, 0, -1))
        scene.rootNode.addChildNode(sun)
    }

    /// Forget the built track; the next frame lays it again.
    func invalidate() { builtKey = "" }

    /// Draw one frame of the race.
    func show(_ state: TrackState, track: TrackGeometry, configuration: TrackConfiguration, hulls: [Hull], colorSeat: Int) {
        let key = "\(track.id)|\(track.samples.count)|\(track.totalLength)|\(configuration.shipRadius)"
        if key != builtKey {
            builtKey = key
            build(track: track, configuration: configuration)
            ships = []
        }
        guard let surface else { return }
        if ships.count != state.cars.count || zip(ships, state.cars.indices).contains(where: { ship, car in
            ship.hull != Self.hull(car, hulls, colorSeat) || ship.tint != OnlineSeating.localCar(car, seat: colorSeat)
        }) {
            buildShips(count: state.cars.count, hulls: hulls, colorSeat: colorSeat, radius: configuration.shipRadius)
        }
        let s = Self.scale
        let count = track.samples.count
        for (index, car) in state.cars.enumerated() where index < ships.count {
            let ship = ships[index]
            let i = min(max(0, car.sampleIndex), count - 1)
            let offset = min(surface.left[i], max(-surface.right[i], car.railOffset))
            let air = car.bermAirborne?.height ?? 0
            let ground = surface.height(i, offset)
            let up = air > 0 ? SIMD3<Double>(0, 0, 1) : surface.normal(i, offset)
            let nose = SIMD3(cos(car.heading), sin(car.heading), 0)
            let forward = simd_normalize(nose - up * simd_dot(nose, up))
            let across = simd_cross(forward, up)
            let lift = ground + air + configuration.shipRadius * 0.22
            var transform = matrix_identity_float4x4
            transform.columns.0 = SIMD4(SIMD3<Float>(across), 0)
            transform.columns.1 = SIMD4(SIMD3<Float>(forward), 0)
            transform.columns.2 = SIMD4(SIMD3<Float>(up), 0)
            transform.columns.3 = SIMD4(Float(car.position.x * s), Float(car.position.y * s), Float(lift * s), 1)
            ship.node.simdTransform = transform
            ship.node.opacity = car.wrecked ? 0.35 : 1
            ship.flame.isHidden = !car.thrusting || car.wrecked
        }
        // The camera rides behind and above the pilot's ship.
        if let pilot = state.cars.first {
            let i = min(max(0, pilot.sampleIndex), count - 1)
            let target = SIMD3<Float>(Float(pilot.position.x * s), Float(pilot.position.y * s), Float(surface.base[i] * s))
            let eased = focus.map { $0 + (target - $0) * 0.2 } ?? target
            focus = eased
            let tilt = Float(Self.tiltDegrees * .pi / 180)
            let reach = Float(Self.cameraDistance * configuration.shipRadius * s)
            cameraNode.simdPosition = eased + SIMD3(0, -sin(tilt) * reach, cos(tilt) * reach)
            sun.simdPosition = eased + SIMD3(-0.55, 0.45, 1) * reach
        }
    }

    private static func hull(_ car: Int, _ hulls: [Hull], _ colorSeat: Int) -> Hull {
        hulls.indices.contains(car) ? hulls[car] : Hull.forCar(OnlineSeating.localCar(car, seat: colorSeat))
    }

    // MARK: Track

    private func build(track: TrackGeometry, configuration: TrackConfiguration) {
        let surface = Race3DSurface(track: track, configuration: configuration)
        self.surface = surface
        trackNode.childNodes.forEach { $0.removeFromParentNode() }
        focus = nil
        let s = Self.scale
        let count = track.samples.count
        let columns = Self.columns
        let radius = configuration.shipRadius

        let road = Self.rgb(FeatureInk.road), slope = Self.rgb(FeatureInk.slope), berm = Self.rgb(FeatureInk.berm)
        let inside = Self.rgb(FeatureInk.inside), hill = Self.rgb(FeatureInk.hairpin), bank = Self.rgb(FeatureInk.bank)
        let rails = Self.rgb(FeatureInk.rails)

        var positions: [SIMD3<Float>] = []
        var colours: [SIMD4<Float>] = []
        positions.reserveCapacity(count * (columns + 1))
        colours.reserveCapacity(count * (columns + 1))
        var heights = Array(repeating: 0.0, count: count * (columns + 1))
        for i in 0 ..< count {
            let sample = track.samples[i]
            for j in 0 ... columns {
                // Even steps on a cosine bunch the strips at both rails.
                let u = 0.5 - 0.5 * cos(Double.pi * Double(j) / Double(columns))
                let offset = -surface.right[i] + (surface.left[i] + surface.right[i]) * u
                let h = surface.height(i, offset)
                heights[i * (columns + 1) + j] = h
                let p = sample.point + sample.normal * offset
                positions.append(SIMD3(Float(p.x * s), Float(p.y * s), Float(h * s)))
                let f = surface.feature(i, offset)
                var c = road
                c = simd_mix(c, slope, SIMD3(repeating: Float(0.14 * f.slope)))
                c = simd_mix(c, simd_mix(berm, SIMD3(repeating: 1), SIMD3(repeating: 0.25)), SIMD3(repeating: Float(min(1, f.berm * 1.4))))
                c = simd_mix(c, hill, SIMD3(repeating: Float(0.75 * f.hill)))
                c = simd_mix(c, bank, SIMD3(repeating: Float(0.7 * f.bank)))
                c = simd_mix(c, inside, SIMD3(repeating: Float(0.85 * f.inside)))
                // The road is dark tarmac; lift it so a lit face is not black.
                // Panel seams across and along the road: under a tilted camera
                // they bend with the surface, so its shape shows.
                let seam: Float = (i % 8 == 0 || (j % 4 == 0 && j != 0 && j != columns)) ? 1.5 : 1
                colours.append(SIMD4((c * 1.6 + 0.006) * seam, 1))
            }
        }
        var indices: [UInt32] = []
        indices.reserveCapacity(count * columns * 6)
        for i in 0 ..< count {
            let a = UInt32(i * (columns + 1)), b = UInt32(((i + 1) % count) * (columns + 1))
            for j in 0 ..< UInt32(columns) {
                indices += [a + j, b + j, b + j + 1, a + j, b + j + 1, a + j + 1]
            }
        }
        trackNode.addChildNode(SCNNode(geometry: Self.geometry(positions, colours: colours, indices: indices, flat: false)))

        // The slab's two sides, and a rail standing on each edge.
        var wall: [SIMD3<Float>] = [], wallColours: [SIMD4<Float>] = [], wallIndices: [UInt32] = []
        let thickness = Float(radius * 1.1 * s), railHeight = Float(radius * 0.3 * s)
        let slate = SIMD3<Float>(0.2, 0.21, 0.26)
        for edge in [0, columns] {
            for i in 0 ..< count {
                let top = positions[i * (columns + 1) + edge]
                let n = UInt32(wall.count)
                wall += [top + SIMD3(0, 0, railHeight), top, top - SIMD3(0, 0, thickness)]
                wallColours += [SIMD4(rails * 1.25, 1), SIMD4(rails * 0.8, 1), SIMD4(slate * 0.55, 1)]
                let m = i == count - 1 ? n - UInt32(3 * (count - 1)) : n + 3
                wallIndices += [n, m, m + 1, n, m + 1, n + 1, n + 1, m + 1, m + 2, n + 1, m + 2, n + 2]
            }
        }
        let walls = Self.geometry(wall, colours: wallColours, indices: wallIndices, flat: true)
        walls.firstMaterial?.isDoubleSided = true
        trackNode.addChildNode(SCNNode(geometry: walls))
    }

    // MARK: Ships

    private func buildShips(count: Int, hulls: [Hull], colorSeat: Int, radius: Double) {
        shipLayer.childNodes.forEach { $0.removeFromParentNode() }
        ships = (0 ..< count).map { car in
            let hull = Self.hull(car, hulls, colorSeat)
            let hostCar = OnlineSeating.localCar(car, seat: colorSeat)
            let tint = Self.rgb(ShipPalette.sk(hostCar))
            let outline = hull.spec.outline.silhouette
            let extent = max(1, outline.map { max(abs($0.x), abs($0.y)) }.max() ?? 1)
            let k = Float(radius * HullBank.visualScale / extent * Self.scale)
            let node = SCNNode(geometry: Self.ridge(outline, tint: tint))
            node.geometry?.firstMaterial?.emission.contents = UIColor(red: CGFloat(tint.x) * 0.18, green: CGFloat(tint.y) * 0.18, blue: CGFloat(tint.z) * 0.18, alpha: 1)
            let body = SCNNode()
            body.addChildNode(node)
            node.simdScale = SIMD3(repeating: k)

            let tail = Float(outline.map(\.y).min() ?? -19)
            let cone = SCNCone(topRadius: 0, bottomRadius: 3.2, height: 16)
            cone.firstMaterial?.lightingModel = .constant
            cone.firstMaterial?.diffuse.contents = UIColor(red: 0.55, green: 0.8, blue: 1, alpha: 1)
            let flame = SCNNode(geometry: cone)
            // A cone's axis is +y with the point up: turn the point to the tail.
            flame.eulerAngles.x = .pi
            flame.simdPosition = SIMD3(0, tail - 7, 4)
            flame.castsShadow = false
            node.addChildNode(flame)

            if car == 0 {
                let ring = SCNTorus(ringRadius: CGFloat(extent) * 1.25, pipeRadius: 0.6)
                ring.firstMaterial?.lightingModel = .constant
                ring.firstMaterial?.diffuse.contents = UIColor(red: 0.3, green: 0.86, blue: 1, alpha: 0.7)
                let ringNode = SCNNode(geometry: ring)
                // A torus lies in x-z: stand it up into the hull's x-y plane.
                ringNode.eulerAngles.x = .pi / 2
                ringNode.simdPosition = SIMD3(0, 0, 0.5)
                ringNode.castsShadow = false
                node.addChildNode(ringNode)
            }
            shipLayer.addChildNode(body)
            return (body, flame, hull, hostCar)
        }
    }

    /// The ridge model from the look sheet (1D): the hull's outline stands up
    /// a short skirt, then every edge lofts to a spine along the keel. Flat
    /// faces, each lit on its own.
    private static func ridge(_ outline: [SIMD2<Double>], tint: SIMD3<Float>) -> SCNGeometry {
        let skirt: Float = 2.2, spine: Float = 8
        let ys = outline.map(\.y)
        let front = Float((ys.max() ?? 30) * 0.5), back = Float((ys.min() ?? -19) * 0.35)
        var positions: [SIMD3<Float>] = [], colours: [SIMD4<Float>] = [], indices: [UInt32] = []
        func quad(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>, _ d: SIMD3<Float>, _ shade: Float) {
            let n = UInt32(positions.count)
            positions += [a, b, c, d]
            colours += Array(repeating: SIMD4(tint * shade, 1), count: 4)
            indices += [n, n + 1, n + 2, n, n + 2, n + 3]
        }
        for i in outline.indices {
            let p = outline[i], q = outline[(i + 1) % outline.count]
            let a = SIMD3(Float(p.x), Float(p.y), 0), b = SIMD3(Float(q.x), Float(q.y), 0)
            let a1 = a + SIMD3(0, 0, skirt), b1 = b + SIMD3(0, 0, skirt)
            quad(a, b, b1, a1, 0.8)
            quad(a1, b1, SIMD3(0, min(front, max(back, b.y)), spine), SIMD3(0, min(front, max(back, a.y)), spine), 1)
        }
        // A floor, so the hull casts a whole shadow.
        let centre = UInt32(positions.count)
        positions.append(SIMD3(0, 0, 0)); colours.append(SIMD4(tint * 0.3, 1))
        for i in outline.indices {
            positions.append(SIMD3(Float(outline[i].x), Float(outline[i].y), 0)); colours.append(SIMD4(tint * 0.3, 1))
        }
        for i in outline.indices {
            indices += [centre, centre + 1 + UInt32(i), centre + 1 + UInt32((i + 1) % outline.count)]
        }
        let geometry = Self.geometry(positions, colours: colours, indices: indices, flat: true)
        geometry.firstMaterial?.isDoubleSided = true
        return geometry
    }

    // MARK: Helpers

    static func rgb(_ colour: UIColor) -> SIMD3<Float> {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        colour.getRed(&r, green: &g, blue: &b, alpha: &a)
        // SceneKit lights vertex colours as linear light; these are sRGB.
        func linear(_ v: CGFloat) -> Float { Float(pow(max(0, v), 2.2)) }
        return SIMD3(linear(r), linear(g), linear(b))
    }

    /// A lit mesh coloured by its vertices. `flat` gives every triangle its
    /// own normal (the indices must not share vertices between faces that
    /// should fold); otherwise normals are averaged so the surface is smooth.
    static func geometry(_ positions: [SIMD3<Float>], colours: [SIMD4<Float>], indices: [UInt32], flat: Bool) -> SCNGeometry {
        var normals = Array(repeating: SIMD3<Float>(repeating: 0), count: positions.count)
        for t in stride(from: 0, to: indices.count - 2, by: 3) {
            let a = Int(indices[t]), b = Int(indices[t + 1]), c = Int(indices[t + 2])
            var n = simd_cross(positions[b] - positions[a], positions[c] - positions[a])
            // Everything here is seen from above.
            if n.z < 0, !flat { n = -n }
            normals[a] += n; normals[b] += n; normals[c] += n
        }
        normals = normals.map { simd_length_squared($0) > 0 ? simd_normalize($0) : SIMD3(0, 0, 1) }
        let colourData = colours.withUnsafeBufferPointer { Data(buffer: $0) }
        let colourSource = SCNGeometrySource(
            data: colourData, semantic: .color, vectorCount: colours.count, usesFloatComponents: true,
            componentsPerVector: 4, bytesPerComponent: MemoryLayout<Float>.size, dataOffset: 0,
            dataStride: MemoryLayout<SIMD4<Float>>.stride
        )
        let geometry = SCNGeometry(
            sources: [
                SCNGeometrySource(vertices: positions.map { SCNVector3($0.x, $0.y, $0.z) }),
                SCNGeometrySource(normals: normals.map { SCNVector3($0.x, $0.y, $0.z) }),
                colourSource,
            ],
            elements: [SCNGeometryElement(indices: indices, primitiveType: .triangles)]
        )
        let material = SCNMaterial()
        material.lightingModel = .lambert
        material.diffuse.contents = UIColor.white
        geometry.materials = [material]
        return geometry
    }
}

// MARK: - The view

/// The SceneKit view laid over the SpriteKit race while the 3D view is on.
struct Race3DView: UIViewRepresentable {
    let scene: TrackScene
    var onlineFrameRate: Int? = nil

    func makeUIView(context: Context) -> SCNView {
        let stage = scene.stage3D ?? Race3DStage()
        scene.stage3D = stage
        let view = SCNView()
        view.scene = stage.scene
        view.pointOfView = stage.cameraNode
        view.antialiasingMode = .multisampling4X
        view.backgroundColor = .black
        view.isUserInteractionEnabled = false
        view.rendersContinuously = true
        view.isPlaying = true
        applyFrameRate(to: view)
        scene.showStage3D()
        return view
    }

    func updateUIView(_ view: SCNView, context: Context) {
        applyFrameRate(to: view)
        if scene.stage3D == nil, let stage = context.coordinator.stage {
            scene.stage3D = stage
        }
        context.coordinator.stage = scene.stage3D
    }

    static func dismantleUIView(_ view: SCNView, coordinator: Coordinator) {
        view.isPlaying = false
        coordinator.owner?.stage3D = nil
    }

    func makeCoordinator() -> Coordinator { Coordinator(owner: scene) }

    final class Coordinator {
        weak var owner: TrackScene?
        var stage: Race3DStage?
        init(owner: TrackScene) { self.owner = owner }
    }

    private func applyFrameRate(to view: SCNView) {
        if let onlineFrameRate {
            view.preferredFramesPerSecond = OnlineFrameRate.effective(chosen: onlineFrameRate, lowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled)
        } else {
            view.preferredFramesPerSecond = ProcessInfo.processInfo.isLowPowerModeEnabled ? 60 : 120
        }
    }
}

extension TrackScene {
    /// Hand the 3D stage this frame, if the 3D view is up.
    func showStage3D() {
        guard let stage3D, let snapshot else { return }
        stage3D.show(snapshot, track: track, configuration: configuration, hulls: hulls, colorSeat: colorSeat)
    }
}
