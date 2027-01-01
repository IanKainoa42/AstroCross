import SceneKit
import SpriteKit
import UIKit
import WARBLECore
import simd

// MARK: - Sparks, rings, smoke

/// Quads gathered afresh each frame into one geometry, corner by corner.
struct Race3DGlow {
    private struct Corner { var at: SIMD3<Float>, colour: SIMD4<Float>, u: Float, v: Float }
    private var corners: [Corner] = []
    init() { corners.reserveCapacity(4096) }

    mutating func quad(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>, _ d: SIMD3<Float>, _ near: SIMD4<Float>, _ far: SIMD4<Float>) {
        corners.append(Corner(at: a, colour: near, u: 0, v: 0))
        corners.append(Corner(at: b, colour: near, u: 1, v: 0))
        corners.append(Corner(at: c, colour: far, u: 1, v: 1))
        corners.append(Corner(at: d, colour: far, u: 0, v: 1))
    }

    /// One colour a corner.
    mutating func quad(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>, _ d: SIMD3<Float>,
                       _ ca: SIMD4<Float>, _ cb: SIMD4<Float>, _ cc: SIMD4<Float>, _ cd: SIMD4<Float>) {
        corners.append(Corner(at: a, colour: ca, u: 0, v: 0))
        corners.append(Corner(at: b, colour: cb, u: 1, v: 0))
        corners.append(Corner(at: c, colour: cc, u: 1, v: 1))
        corners.append(Corner(at: d, colour: cd, u: 0, v: 1))
    }

    func geometry(_ material: SCNMaterial) -> SCNGeometry? {
        guard !corners.isEmpty else { return nil }
        let data = corners.withUnsafeBytes { Data($0) }, count = corners.count, stride = MemoryLayout<Corner>.stride
        func source(_ kind: SCNGeometrySource.Semantic, _ parts: Int, _ offset: Int) -> SCNGeometrySource {
            SCNGeometrySource(data: data, semantic: kind, vectorCount: count, usesFloatComponents: true,
                              componentsPerVector: parts, bytesPerComponent: 4, dataOffset: offset, dataStride: stride)
        }
        var indices: [UInt32] = []
        indices.reserveCapacity(count / 4 * 6)
        for n in Swift.stride(from: UInt32(0), to: UInt32(count), by: 4) { indices += [n, n + 1, n + 2, n, n + 2, n + 3] }
        let geometry = SCNGeometry(sources: [
            source(.vertex, 3, MemoryLayout<Corner>.offset(of: \.at)!), source(.color, 4, MemoryLayout<Corner>.offset(of: \.colour)!),
            source(.texcoord, 2, MemoryLayout<Corner>.offset(of: \.u)!),
        ], elements: [SCNGeometryElement(indices: indices, primitiveType: .triangles)])
        geometry.materials = [material]
        return geometry
    }
}

/// Every passing effect of the 3D race. The 2D scene still decides when each
/// one happens and hands it over here instead of drawing it; places come in
/// world units and are stood on the road. All of it is two meshes a frame,
/// and every list is capped, so a long race costs no more than a short one.
@MainActor
final class Race3DEffects {
    /// Light, added to what is behind it, and smoke, which covers it.
    let node = SCNNode()
    private let light = SCNNode(), smoke = SCNNode()
    private let lightInk = SCNMaterial(), smokeInk = SCNMaterial()

    private struct Spark { var at: SIMD3<Float>, way: SIMD3<Float>, size: Float, colour: SIMD3<Float>, age = 0.0, life: Double, fall: Float = 0, drag: Float = 0, carry = SIMD3<Float>.zero }
    /// A soft ball of light that swells and fades: a flash, a fireball.
    private struct Ball { var at: SIMD3<Float>, way: SIMD3<Float>, half: Float, grow: Float, colour: SIMD3<Float>, alpha: Float = 0.9, age = 0.0, life: Double }
    private var balls: [Ball] = []
    /// Seconds of slow motion left on the effects after a blast.
    private var blastSlow = 0.0
    private struct Chip { var at: SIMD3<Float>, way: SIMD3<Float>, size: Float, spin: SIMD3<Float>, colour: SIMD3<Float>, age = 0.0, life: Double }
    private struct Ring { var at: SIMD3<Float>, up: SIMD3<Float>?, from: Float, to: Float, thick: Float, fill: Float, colour: SIMD3<Float>, age = 0.0, life: Double, carry = SIMD3<Float>.zero }
    private struct Streak { var path: [SIMD3<Float>], wide: Float, colour: SIMD3<Float>, age = 0.0, life: Double }
    private struct Plus { var at: SIMD3<Float>, way: SIMD3<Float>, size: Float, age = 0.0, life: Double }
    private struct Puff { var at: SIMD3<Float>, from: Float, to: Float, alpha: Float, age = 0.0, life: Double }
    private var sparks: [Spark] = [], chips: [Chip] = [], rings: [Ring] = [], streaks: [Streak] = [], pluses: [Plus] = [], puffs: [Puff] = []
    private var gauge: (share: Double, age: Double)?
    /// Where each engine puff was let go: how high the road is there.
    private var plumeHeights: [(age: CGFloat, z: Float)] = []

    private var surface: Race3DSurface?
    private var cars: [CarState] = []
    private var radius = 0.06
    private var r: Float { Float(radius * Race3DStage.scale) }
    private var twinkle = 0.0
    /// Ships stir the dry ice (Ian 2026-12-28: "when you drive by those
    /// clouds, I feel like it interacting with pilots"): a ship under way
    /// leaves curls of mist peeling off either side behind it, thicker near
    /// an edge, where the mist is. Sizes in ship radii, speeds in radii a second.
    static let wake = (every: 0.08, life: 1.5, from: 0.7, to: 2.6, part: 0.9, thin: 0.045, thick: 0.15, near: 3.6, most: 140)
    private struct Curl { var at: SIMD3<Float>, way: SIMD3<Float>, tint: SIMD3<Float>, alpha: Float, turn: Float, age = 0.0 }
    private var curls: [Curl] = [], wakeClock: [Double] = [], flying: [Bool] = []
    /// Crystals in the road (Ian 2026-12-27: "crystals or minerals embedded
    /// and they lit up in response to the neon"): dark until a ship's light
    /// is on them. `reach` and `pool` are in ship radii.
    /// How much brighter a full store of thrust pressure makes a ship's pool.
    static let pressureGlow = 1.6
    static let crystal = (reach: 12.0, size: 0.05, most: 4, glow: 2.6, pool: 16.0, poolGlow: 0.75, decay: 15.0)
    /// A sample's crystals: where across the road (-1...1) and how each twinkles.
    private static func crystals(_ i: Int) -> [(across: Double, phase: Double, hue: Float)] {
        var seed = UInt64(truncatingIfNeeded: i) &* 0x9E3779B97F4A7C15 &+ 0xD1B54A32D192ED03
        func next() -> Double {
            seed ^= seed >> 30; seed = seed &* 0xBF58476D1CE4E5B9; seed ^= seed >> 27; seed = seed &* 0x94D049BB133111EB; seed ^= seed >> 31
            return Double(seed >> 11) / Double(1 << 53)
        }
        let count = Int(next() * Double(crystal.most + 1))
        return (0 ..< count).map { _ in (next() * 2 - 1, next() * 6.283, Float(next())) }
    }

    static let mend = Race3DMesh.rgb(TrackScene.mendColor)

    init() {
        for (part, ink, order) in [(smoke, smokeInk, 70), (light, lightInk, 86)] {
            ink.lightingModel = .constant
            ink.diffuse.contents = UIColor.white
            ink.isDoubleSided = true
            ink.writesToDepthBuffer = false
            part.castsShadow = false
            part.renderingOrder = order
            node.addChildNode(part)
        }
        // Screen, not add (Ian 2026-12-28: "they're so opaque that that's the
        // only thing I notice ... a screen"): light lifts the road under it
        // and never piles up into a solid disc.
        lightInk.blendMode = .screen
        smokeInk.blendMode = .alpha
        smokeInk.diffuse.contents = Self.billow
    }

    /// One soft ball of smoke. Fainter toward the rim than the 2D cloud: this
    /// view blends in linear light, which gives a faint edge a hard outline.
    private static let billow: UIImage = {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: 64, height: 64), format: format).image { context in
            let stops = stride(from: 0.0, through: 1, by: 0.1).map { $0 }
            let colours = stops.map { UIColor(white: 1, alpha: pow(cos($0 * .pi / 2), 4)).cgColor }
            guard let fade = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colours as CFArray, locations: stops.map { CGFloat($0) }) else { return }
            let middle = CGPoint(x: 32, y: 32)
            context.cgContext.drawRadialGradient(fade, startCenter: middle, startRadius: 0, endCenter: middle, endRadius: 32, options: [])
        }
    }()

    func clear() {
        sparks = []; chips = []; rings = []; streaks = []; pluses = []; puffs = []; curls = []; wakeClock = []; flying = []; balls = []; blastSlow = 0; gauge = nil; plumeHeights = []
        surface = nil
        light.geometry = nil
        smoke.geometry = nil
    }

    // MARK: Places

    /// The road a spot is on: the one the nearest ship is on.
    private func road(at p: SIMD2<Double>) -> (Race3DSurface, CarState?)? {
        guard let surface else { return nil }
        guard let near = cars.min(by: { simd_distance_squared($0.position, p) < simd_distance_squared($1.position, p) }) else { return (surface, nil) }
        let on = surface.under(near)
        return (on.surface, on.car)
    }

    /// A world spot in scene units, `lift` ship radii over the road. Decks
    /// cross, so the nearest ship says which road is meant.
    private func place(_ p: SIMD2<Double>, lift: Double) -> SIMD3<Float> {
        let s = Race3DStage.scale
        guard let (surface, near) = road(at: p) else { return SIMD3(Float(p.x * s), Float(p.y * s), 0) }
        let spot = surface.track.placement(of: p, near: near?.sampleIndex, forkBranch: near?.forkBranch ?? 0)
        let i = spot.sampleIndex
        var z = surface.ride(i, min(surface.left[i], max(-surface.right[i], spot.offset))) + lift * radius
        if let near, simd_distance(near.position, p) < radius * 2 {
            let moundH = surface.track.moundHeight.indices.contains(i) ? surface.track.moundHeight[i] * radius : 0
            z += (near.bermAirborne?.height ?? 0) + max(0, (near.jumpAir?.height ?? 0) - moundH)
        }
        return SIMD3(Float(p.x * s), Float(p.y * s), Float(z * s))
    }

    private func upward(at p: SIMD2<Double>) -> SIMD3<Float> {
        guard let (surface, near) = road(at: p) else { return SIMD3(0, 0, 1) }
        let spot = surface.track.placement(of: p, near: near?.sampleIndex, forkBranch: near?.forkBranch ?? 0)
        return SIMD3<Float>(surface.normal(spot.sampleIndex, spot.offset))
    }

    // MARK: What the race sets off

    func burst(at p: SIMD2<Double>, intensity: Double, colour: UIColor) {
        guard sparks.count < 360 else { return }
        let at = place(p, lift: 0.6), ink = Race3DMesh.rgb(colour), count = 6 + Int(12 * intensity)
        let speed = Float((0.035 + 0.11 * intensity) * Race3DStage.scale / 0.32)
        for k in 0 ..< count {
            let a = Float(k) / Float(count) * 2 * .pi + .random(in: -0.3 ... 0.3)
            sparks.append(Spark(at: at, way: SIMD3(cos(a), sin(a), Float.random(in: 0.1 ... 0.9)) * (speed * Float.random(in: 0.6 ... 1.2)),
                                size: r * 0.09, colour: k.isMultiple(of: 3) ? SIMD3(1, 1, 1) : ink, life: .random(in: 0.24 ... 0.42)))
        }
    }

    func ring(at p: SIMD2<Double>, from: Double, to: Double, colour: UIColor, fill: Double = 0.07, life: Double) {
        guard rings.count < 40 else { return }
        rings.append(Ring(at: place(p, lift: 0.35), up: upward(at: p), from: Float(from) * r, to: Float(to) * r, thick: r * 0.22,
                          fill: Float(fill), colour: Race3DMesh.rgb(colour), life: life))
    }

    /// A perfect shift: one thin ring round the jet, snapping off the tail.
    /// It goes along with the ship, falling back. Sizes in hull units.
    func shiftRing(at: SIMD3<Float>, along: SIMD3<Float>, drift: SIMD3<Float>, facing: SIMD3<Float>, unit: Float, colour: UIColor) {
        // Tipped halfway to the camera: square to the jet it is edge on.
        rings.append(Ring(at: at, up: simd_normalize(along + facing * 1.01), from: 8 * unit, to: 52 * unit, thick: 3 * unit, fill: 0,
                          colour: Race3DMesh.rgb(colour), life: 0.5, carry: drift - along * (52 * unit)))
    }

    /// A late shift: orange sparks fanning out of the engine.
    func shiftSparks(at: SIMD3<Float>, along: SIMD3<Float>, across: SIMD3<Float>, drift: SIMD3<Float>, unit: Float) {
        for _ in 0 ..< 30 {
            let a = Float.random(in: -0.85 ... 0.85), speed = Float.random(in: 90 ... 220) * unit
            sparks.append(Spark(at: at, way: (across * sin(a) - along * cos(a)) * speed, size: 2.4 * unit,
                                colour: SIMD3(1, .random(in: 0.2 ... 0.5), 0.04), life: 0.6, carry: drift))
        }
    }

    func explode(at p: SIMD2<Double>, velocity: SIMD2<Double>, colour: UIColor) {
        // Ian's Fireball off the crash sheet (2026-12-27). Sizes in ship
        // radii, speeds in radii a second.
        let look = Self.blast
        let fire = SIMD3<Float>(1, 0.26, 0.01), hull = Race3DMesh.rgb(colour)
        let at = place(p, lift: 0.7), s = Float(Race3DStage.scale)
        func around() -> SIMD3<Float> { let a = Float.random(in: 0 ..< 2 * .pi); return SIMD3(cos(a), sin(a), 0) }
        blastSlow = look.slowSeconds
        balls.append(Ball(at: at, way: .zero, half: r * look.flash / 2, grow: r * look.flash, colour: SIMD3(1, 1, 0.9), life: look.flashTime))
        for k in 0 ..< Int((look.ball * 2.5).rounded()) {
            let way = around() * (r * .random(in: 0.5 ... 2.5)) + SIMD3(0, 0, r * .random(in: 0.3 ... 2.2))
            balls.append(Ball(at: at + SIMD3(.random(in: -0.5 ... 0.5), .random(in: -0.5 ... 0.5), .random(in: 0 ... 0.8)) * r, way: way,
                              half: r * look.ball * .random(in: 0.35 ... 0.8) / 2, grow: r * look.ball * 0.4,
                              colour: k % 3 == 0 ? SIMD3(1, 0.7, 0.1) : SIMD3(1, 0.22, 0.004), life: look.ballTime * .random(in: 0.5 ... 1)))
        }
        if rings.count < 40 {
            let up = upward(at: p), low = place(p, lift: 0.35)
            rings.append(Ring(at: low, up: up, from: r, to: r * look.ring, thick: r * 0.5, fill: 0.07, colour: SIMD3(1, 0.6, 0.07), life: look.ringTime))
            rings.append(Ring(at: low, up: up, from: r * 0.6, to: r * look.ring * 0.7, thick: r * 0.25, fill: 0.02, colour: fire, life: look.ringTime * 1.3))
        }
        // Wreckage keeps half the ship's drift, with no gravity to bring it down.
        let drift = SIMD3(Float(velocity.x), Float(velocity.y), 0) * s * look.drift
        for _ in 0 ..< look.chips where chips.count < 320 {
            let throwOut = (around() + SIMD3(0, 0, .random(in: 0.05 ... 0.9))) * (r * look.chipSpeed * .random(in: 0.35 ... 1))
            let spin = SIMD3<Float>(.random(in: -9 ... 9), .random(in: -9 ... 9), .random(in: -9 ... 9))
            let pick = Float.random(in: 0 ..< 1)
            let ink = pick < look.hullShare ? hull : pick < look.hullShare + (1 - look.hullShare) * 0.6 ? SIMD3<Float>(0.17, 0.17, 0.21) : fire
            chips.append(Chip(at: at, way: drift + throwOut, size: r * look.chipSize * .random(in: 0.5 ... 1.5) / 2, spin: spin, colour: ink,
                              life: look.chipTime * .random(in: 0.5 ... 1)))
        }
        for k in 0 ..< look.sparks where sparks.count < 600 {
            let way = (around() + SIMD3(0, 0, .random(in: 0.1 ... 0.9))) * (r * look.sparkSpeed * .random(in: 0.5 ... 1.2))
            sparks.append(Spark(at: at, way: way, size: r * 0.11, colour: k % 3 == 0 ? SIMD3(1, 1, 1) : SIMD3(0.3, 1, 0.7), life: .random(in: 0.25 ... 0.6), drag: 2))
        }
        for _ in 0 ..< look.smoke { puff(at: p + SIMD2(.random(in: -1.2 ... 1.2), .random(in: -1.2 ... 1.2)) * radius, size: 1.2, alpha: 0.5, life: look.smokeTime * .random(in: 0.6 ... 1)) }
        for _ in 0 ..< look.arcs where streaks.count < 90 {
            let to = at + around() * (r * .random(in: 2 ... 5.5)) + SIMD3(0, 0, r * .random(in: -0.2 ... 1.6))
            bolt(from: at, to: to, kinks: 6, jag: 0.7, wide: 0.14, colour: SIMD3(0.3, 1, 0.7), life: .random(in: 0.1 ... 0.3))
        }
    }

    /// The Fireball explosion, as dialled in on the crash sheet.
    static let blast = (flash: Float(13), flashTime: 0.22, ball: Float(3), ballTime: 2.0, ring: Float(19.5), ringTime: 0.8,
                        chips: 140, chipSpeed: Float(26), chipSize: Float(0.35), chipTime: 4.0, hullShare: Float(0.85), drift: Float(0.5),
                        sparks: 140, sparkSpeed: Float(27), smoke: 5, smokeTime: 2.8, arcs: 11, shake: 0.4, slow: 0.45, slowSeconds: 0.45)
    /// The Crackle on a rail being ground, as dialled in on the crash sheet.
    static let crackle = (rate: 4.0, length: Float(0.4), jag: Float(0.15), kinks: 8, wide: Float(0.02), life: 0.12, up: Float(3), forks: 2,
                          spread: Float(4), white: Float(0.6), glow: Float(0.45), drip: 6.0,
                          colour: Race3DMesh.rgb(UIColor(hue: 270 / 360, saturation: 0.75, brightness: 0.95, alpha: 1)))

    /// A jagged line of light between two scene points; sizes in ship radii.
    @discardableResult
    private func bolt(from: SIMD3<Float>, to: SIMD3<Float>, kinks: Int, jag: Float, wide: Float, colour: SIMD3<Float>, life: Double) -> [SIMD3<Float>] {
        let run = to - from, count = max(1, kinks)
        let path = (0 ... count).map { k -> SIMD3<Float> in
            let straight = from + run * (Float(k) / Float(count))
            if k == 0 || k == count { return straight }
            return straight + SIMD3(.random(in: -0.5 ... 0.5), .random(in: -1 ... 1), .random(in: -0.4 ... 1)) * (r * jag)
        }
        streaks.append(Streak(path: path, wide: r * wide, colour: colour, life: life))
        return path
    }

    /// A rail crackling under the ship grinding it. `ship` is the hull's
    /// middle in the scene, `along` the rail, `across` level and square to it.
    func grind(under ship: SIMD3<Float>, along: SIMD3<Float>, across: SIMD3<Float>, drift: SIMD3<Float>, dt: Double) {
        let look = Self.crackle, ink = simd_mix(look.colour, SIMD3(1, 1, 1), SIMD3(repeating: look.white * 0.6)), up = SIMD3<Float>(0, 0, 1)
        let rail = ship - up * (r * 0.1)
        balls.append(Ball(at: rail - along * (r * 0.3), way: .zero, half: r * (3.2 * look.glow + .random(in: 0 ... 0.4)) / 2, grow: 0, colour: look.colour,
                          alpha: 0.55 * look.glow, life: max(dt, 1.0 / 120) * 1.5))
        if Double.random(in: 0 ..< 1) < dt * look.rate, streaks.count < 90 {
            // Every arc climbs from the rail onto the hull.
            let from = rail + along * (r * .random(in: -look.spread ... 0.6)) + across * (r * .random(in: -0.2 ... 0.2))
            let to = ship + along * (r * .random(in: -1 ... 1.2)) + across * (r * .random(in: -0.8 ... 0.8)) + up * (r * .random(in: 0.35 ... 0.85))
            let path = bolt(from: from, to: to, kinks: look.kinks, jag: look.jag, wide: look.wide, colour: ink, life: look.life)
            for _ in 0 ..< look.forks {
                let p = path[Int.random(in: 1 ..< path.count)]
                let end = p + along * (r * look.length * 0.45 * .random(in: -1 ... 1)) + across * (r * .random(in: -0.8 ... 0.8)) + up * (r * look.up * .random(in: 0 ... 0.7))
                bolt(from: p, to: end, kinks: max(2, look.kinks / 2), jag: look.jag * 0.7, wide: look.wide * 0.6, colour: ink, life: look.life * 0.8)
            }
        }
        if Double.random(in: 0 ..< 1) < dt * look.drip, sparks.count < 600 {
            let way = drift * Float.random(in: 0.2 ... 0.7) + across * (r * .random(in: -4 ... 4)) + up * (r * .random(in: 1 ... 6))
            sparks.append(Spark(at: rail + along * (r * .random(in: -1.4 ... 0.4)), way: way, size: r * 0.08, colour: Bool.random() ? ink : SIMD3(1, 1, 1),
                                life: .random(in: 0.25 ... 0.6), fall: 16, drag: 0.5))
        }
    }

    func flash(from a: SIMD2<Double>, to b: SIMD2<Double>, colour: UIColor, jagged: Bool, thin: Bool = false, life: Double) {
        guard streaks.count < 60 else { return }
        let from = place(a, lift: 0.7), to = place(b, lift: 0.7), run = to - from
        let across = simd_length(run) > 0.01 ? simd_normalize(SIMD3(-run.y, run.x, 0.01)) : SIMD3(1, 0, 0)
        let kinks = jagged ? 7 : 1
        let path = (0 ... kinks).map { k -> SIMD3<Float> in
            let straight = from + run * (Float(k) / Float(kinks))
            if k == 0 || k == kinks { return straight }
            let jag: SIMD3<Float> = across * Float.random(in: -1 ... 1) + SIMD3<Float>(0, 0, Float.random(in: -0.6 ... 1))
            return straight + jag * (r * (thin ? 0.3 : 0.7))
        }
        streaks.append(Streak(path: path, wide: r * (thin ? 0.1 : jagged ? 0.3 : 0.18), colour: Race3DMesh.rgb(colour), life: life))
    }

    /// A damaged or stunned hull spits a short arc.
    func arc(at p: SIMD2<Double>, reach: Double) {
        guard streaks.count < 60 else { return }
        let from = place(p, lift: 0.8), start = Float.random(in: 0 ..< 2 * .pi)
        var path = [from]
        for step in 1 ... 3 {
            let a = start + .random(in: -0.7 ... 0.7), hop = Float(reach * radius * Race3DStage.scale) * Float(step) / 3
            path.append(from + SIMD3(cos(a) * hop, sin(a) * hop, .random(in: 0 ... 0.5) * hop))
        }
        streaks.append(Streak(path: path, wide: r * 0.1, colour: Race3DMesh.rgb(TrackScene.arcColor), life: 0.12))
    }

    /// A stretch of rail lit up: `points` run along its top.
    func rail(_ points: [SIMD2<Double>], near i: Int, side: RailSide, colour: UIColor, wide: Double, life: Double) {
        guard let surface, streaks.count < 60, points.count > 1 else { return }
        let count = surface.track.samples.count, s = Race3DStage.scale
        let path = points.enumerated().map { k, p -> SIMD3<Float> in
            let at = ((i + k) % count + count) % count
            let z = surface.height(at, side == .left ? surface.left[at] : -surface.right[at]) + radius * 0.4
            return SIMD3(Float(p.x * s), Float(p.y * s), Float(z * s))
        }
        streaks.append(Streak(path: path, wide: Float(wide) * r, colour: Race3DMesh.rgb(colour), life: life))
    }

    func mend(at p: SIMD2<Double>, big: Bool) {
        ring(at: p, from: 1.1, to: big ? 3.2 : 2.1, colour: TrackScene.mendColor, fill: 0.06, life: 0.55)
        guard pluses.count < 40 else { return }
        for k in 0 ..< (big ? 4 : 1) {
            let spread = big ? Float(k) - 1.5 : 0
            pluses.append(Plus(at: place(p, lift: 1) + SIMD3(spread * r * 0.8, 0, 0), way: SIMD3(spread * 0.4, 0, 2.6 + 0.5 * Float(k % 2)) * r, size: r * 0.5, life: 0.8))
        }
    }

    func puff(at p: SIMD2<Double>, size: Double = 0.7, alpha: Double = 0.35, life: Double = 0.7) {
        guard puffs.count < 80 else { return }
        puffs.append(Puff(at: place(p, lift: 0.9), from: Float(size) * r, to: Float(size) * r * 2.6, alpha: Float(alpha), life: life))
    }

    func impact(share: Double) { gauge = (share, 0) }
    var nearMiss: Int? { gauge.flatMap { $0.share >= 0.8 && $0.share < 1 ? Int(($0.share * 100).rounded()) : nil } }

    // MARK: Each frame

    /// `right` and `up` are the camera's, so flat things can face it.
    func show(_ state: TrackState, on surface: Race3DSurface, radius: Double, dt: Double, plumes: [TrackScene.EngineSmokePuff], points: Double,
              tints: [SIMD3<Float>], ships: [SIMD3<Float>], right: SIMD3<Float>, up: SIMD3<Float>, mark: (at: SIMD2<Double>, big: Bool)?,
              landing: (at: SIMD3<Float>, up: SIMD3<Float>, out: Bool, seconds: Double)? = nil) {
        // A blast plays slowed for a moment; the race itself does not.
        var dt = dt
        if blastSlow > 0 { blastSlow -= dt; dt *= 1 - Self.blast.slow }
        self.surface = surface
        self.radius = radius
        cars = state.cars
        var glow = Race3DGlow(), cloud = Race3DGlow()
        let toward = simd_cross(right, up), step = Float(dt)
        func clear(_ c: SIMD3<Float>, _ share: Double) -> SIMD4<Float> { SIMD4(c * Float(max(0, share)), 1) }
        func ribbon(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ wide: Float, _ near: SIMD4<Float>, _ far: SIMD4<Float>) {
            let run = b - a, side = simd_cross(run, toward), length = simd_length(side)
            guard length > 1e-5 else { return }
            let w = side / length * wide / 2
            glow.quad(a - w, a + w, b + w, b - w, near, far)
        }
        func hoop(_ at: SIMD3<Float>, _ u: SIMD3<Float>, _ v: SIMD3<Float>, _ inner: Float, _ outer: Float, _ share: Double = 1, _ near: SIMD4<Float>, _ far: SIMD4<Float>) {
            let steps = max(3, Int(36 * share))
            for k in 0 ..< steps {
                // From twelve o'clock, clockwise.
                let a = .pi / 2 - Float(share) * 2 * .pi * Float(k) / Float(steps), b = .pi / 2 - Float(share) * 2 * .pi * Float(k + 1) / Float(steps)
                let p = u * cos(a) + v * sin(a), q = u * cos(b) + v * sin(b)
                glow.quad(at + p * inner, at + q * inner, at + q * outer, at + p * outer, near, far)
            }
        }
        func billow(_ at: SIMD3<Float>, _ half: Float, _ turn: Float, _ tint: SIMD3<Float>, _ alpha: Float) {
            let c = cos(turn) * half, s = sin(turn) * half, u = right * c + up * s, v = up * c - right * s
            // SceneKit blends premultiplied colour.
            let ink = SIMD4(tint * alpha, alpha)
            cloud.quad(at - u - v, at + u - v, at + u + v, at - u + v, ink, ink)
        }

        // Every ship's neon lights the road under it, and the crystals in it.
        twinkle += dt
        let s = Race3DStage.scale, look = Self.crystal
        for (index, raced) in state.cars.enumerated() where !raced.wrecked && !surface.track.samples.isEmpty {
            let (surface, car) = surface.under(raced), count = surface.track.samples.count
            let tint = tints.indices.contains(index) ? tints[index] : SIMD3<Float>(repeating: 1)
            let home = min(max(0, car.sampleIndex), count - 1)
            let ground = SIMD3(Float(car.position.x * s), Float(car.position.y * s),
                               Float((surface.ride(home, min(surface.left[home], max(-surface.right[home], car.railOffset))) + 0.12 * radius) * s))
            // Coming down off a jump blows the mist out in a ring.
            if flying.count != state.cars.count { flying = Array(repeating: false, count: state.cars.count) }
            let aloft = car.bermAirborne != nil || car.jumpAir != nil
            if flying[index], !aloft {
                for k in 0 ..< 10 where curls.count < Self.wake.most + 20 {
                    let turn = 2 * Double.pi * Double(k) / 10, out = SIMD2(cos(turn), sin(turn))
                    let from = car.position + out * radius * 0.8
                    curls.append(Curl(
                        at: SIMD3(Float(from.x * s), Float(from.y * s), ground.z + Float(0.3 * radius * s)),
                        way: SIMD3(Float(out.x * 2.4 * radius * s), Float(out.y * 2.4 * radius * s), Float(0.5 * radius * s)),
                        tint: SIMD3(0.4, 0.47, 0.53) * 0.7 + tint * 0.3, alpha: 0.2, turn: Float(k) * 1.7
                    ))
                }
                if let callout = car.jumpCallout, callout.timer > 1.0 {
                    let colour: UIColor = callout.kind == .cased
                        ? UIColor(red: 1.0, green: 0.4, blue: 0.15, alpha: 1)
                        : (callout.kind == .quad || callout.kind == .monster)
                            ? UIColor(red: 1.0, green: 0.86, blue: 0.22, alpha: 1)
                            : UIColor(red: 0.35, green: 1.0, blue: 0.72, alpha: 1)
                    ring(at: car.position, from: 0.8, to: callout.kind == .cased ? 2.4 : 3.4, colour: colour, fill: 0.1, life: 0.32)
                }
            }
            flying[index] = aloft
            // Stalled engine: billow dark tail smoke and sputter sparks so the
            // blowout reads directly on the hull.
            if car.engineStalled {
                let tail = car.position - SIMD2(cos(car.heading), sin(car.heading)) * (radius * 1.1)
                if puffs.count < 80, Double.random(in: 0 ... 1) < dt * 18 {
                    puff(at: tail, size: 1.3, alpha: 0.45, life: 0.75)
                }
                if sparks.count < 360, Double.random(in: 0 ... 1) < dt * 24 {
                    burst(at: tail, intensity: 0.28, colour: UIColor(red: 1.0, green: 0.42, blue: 0.08, alpha: 1))
                }
            }
            // Its wake in the mist.
            if wakeClock.count != state.cars.count { wakeClock = Array(repeating: 0, count: state.cars.count) }
            wakeClock[index] += dt
            let pace = simd_length(car.velocity)
            if wakeClock[index] >= Self.wake.every, pace > radius * 3, curls.count < Self.wake.most, car.adrift == nil {
                wakeClock[index] = 0
                let along = car.velocity / pace, across = SIMD2(-along.y, along.x)
                let side: Double = curls.count % 2 == 0 ? 1 : -1
                let edge = min(surface.left[home] - car.railOffset, car.railOffset + surface.right[home]) / radius
                let close = min(1, max(0, 1 - edge / Self.wake.near))
                let from = car.position - along * radius * 1.3 + across * side * radius * 0.5
                let push = across * side * Self.wake.part * radius + along * pace * 0.12
                curls.append(Curl(
                    at: SIMD3(Float(from.x * s), Float(from.y * s), ground.z + Float(0.3 * radius * s)),
                    way: SIMD3(Float(push.x * s), Float(push.y * s), Float(0.35 * radius * s)),
                    // Grey mist, lit a little by the neon it was stirred by.
                    tint: SIMD3(0.4, 0.47, 0.53) * 0.7 + tint * 0.3,
                    alpha: Float(Self.wake.thin + (Self.wake.thick - Self.wake.thin) * close), turn: Float(curls.count) * 1.7
                ))
            }
            // The pool lies on the road, bank and all: laid flat it cut into
            // every slope and showed as squares (Ian 2026-12-27).
            let spokes = 12
            // Street-racing neons (Ian 2026-12-28): strong right under the
            // hull, dying off exponentially, with a very wide faint skirt.
            func neon(_ ring: Double) -> Double { look.poolGlow * charge * (exp(-look.decay * ring) - exp(-look.decay)) / (1 - exp(-look.decay)) }
            // Stored thrust pressure shows as the neon under the hull brightening, no meter.
            let charge = 1 + (index == 0 ? Self.pressureGlow * car.pressure : 0)
            func drape(_ ring: Double, _ k: Int) -> (at: SIMD3<Float>, ink: SIMD4<Float>) {
                let turn = 2 * Double.pi * Double(k % spokes) / Double(spokes)
                let p = car.position + SIMD2(cos(turn), sin(turn)) * (ring * look.pool * radius)
                let spot = surface.track.placement(of: p, near: home, forkBranch: car.forkBranch)
                let i = spot.sampleIndex, inside = spot.offset <= surface.left[i] && spot.offset >= -surface.right[i]
                let z = surface.height(i, min(surface.left[i], max(-surface.right[i], spot.offset))) + 0.12 * radius
                return (SIMD3(Float(p.x * s), Float(p.y * s), Float(z * s)), clear(tint, inside ? neon(ring) : 0))
            }
            let rings = [0.02, 0.045, 0.08, 0.13, 0.2, 0.3, 0.45, 0.68, 1.0].map { ring in (0 ... spokes).map { drape(ring, $0) } }
            let heart = clear(tint, neon(0))
            for k in 0 ..< spokes {
                let a = rings[0][k], b = rings[0][k + 1]
                glow.quad(ground, ground, b.at, a.at, heart, heart, b.ink, a.ink)
                for (near, far) in zip(rings, rings.dropFirst()) {
                    let a = near[k], b = near[k + 1], c = far[k], d = far[k + 1]
                    glow.quad(a.at, b.at, d.at, c.at, a.ink, b.ink, d.ink, c.ink)
                }
            }
            for way in [1, -1] {
                var j = home, gone = 0.0
                while gone < look.reach * radius {
                    if way == 1 || j != home {
                        let sample = surface.track.samples[j]
                        for gem in Self.crystals(j) {
                            let offset = gem.across > 0 ? gem.across * surface.left[j] : gem.across * surface.right[j]
                            let p = sample.point + sample.normal * offset
                            let share = 1 - simd_distance(p, car.position) / (look.reach * radius)
                            guard share > 0 else { continue }
                            let lit = share * share * look.glow * (0.65 + 0.35 * sin(twinkle * 5 + gem.phase))
                            let at = SIMD3(Float(p.x * s), Float(p.y * s), Float((surface.height(j, offset) + 0.14 * radius) * s))
                            let half = Float(look.size) * r * (0.6 + 0.8 * gem.hue)
                            // The crystal's own white, washed with the light that found it.
                            let ink = clear(tint * 0.7 + SIMD3(repeating: 0.3), lit)
                            glow.quad(at - SIMD3(half, 0, 0), at - SIMD3(0, half * 0.6, 0), at + SIMD3(half, 0, 0), at + SIMD3(0, half * 0.6, 0), ink, ink)
                        }
                    }
                    gone += max(surface.track.segmentLength[j], 1e-6)
                    j = ((j + way) % count + count) % count
                }
            }
        }
        for k in sparks.indices {
            sparks[k].age += dt
            sparks[k].at += (sparks[k].way + sparks[k].carry) * step
            sparks[k].way.z -= sparks[k].fall * r * step
            if sparks[k].drag > 0 { sparks[k].way *= exp(-sparks[k].drag * step) }
            let s = sparks[k], left = 1 - s.age / s.life
            ribbon(s.at - s.way * 0.05, s.at, s.size * 1.6, clear(s.colour, 0), clear(s.colour, left * 1.3))
        }
        sparks.removeAll { $0.age >= $0.life }
        for k in chips.indices {
            chips[k].age += dt
            chips[k].at += chips[k].way * step
            let c = chips[k], turn = c.spin * Float(c.age), share = min(1, (c.life - c.age) / (c.life * 0.35))
            let spin = simd_quatf(angle: turn.x, axis: SIMD3(1, 0, 0)) * simd_quatf(angle: turn.y, axis: SIMD3(0, 1, 0)) * simd_quatf(angle: turn.z, axis: SIMD3(0, 0, 1))
            let x = spin.act(SIMD3(c.size, 0, 0)), y = spin.act(SIMD3(0, c.size * 0.7, 0)), z = spin.act(SIMD3(0, 0, c.size * 0.3))
            for (n, a, b, dim) in [(z, x, y, Float(1)), (-z, x, y, 0.5), (x, y, z, 0.75), (-x, y, z, 0.4), (y, x, z, 0.65), (-y, x, z, 0.45)] {
                let ink = clear(c.colour * dim, share)
                glow.quad(c.at + n - a - b, c.at + n + a - b, c.at + n + a + b, c.at + n - a + b, ink, ink)
            }
        }
        chips.removeAll { $0.age >= $0.life }
        for k in rings.indices {
            rings[k].age += dt
            rings[k].at += rings[k].carry * step
            let g = rings[k], t = min(1, g.age / g.life), out = g.from + (g.to - g.from) * Float(1 - (1 - t) * (1 - t))
            var u = right, v = up
            if let n = g.up {
                u = simd_normalize(simd_cross(abs(n.z) < 0.7 ? SIMD3(0, 0, 1) : SIMD3(0, 1, 0), n))
                v = simd_cross(n, u)
            }
            // Out toward the glass, clear of the road's banks. A flash has no
            // edge, only a hot middle that fades away.
            let at = g.at + toward * r * (g.up == nil ? 6 : 1.5)
            if g.up == nil {
                hoop(at, u, v, 0, out * 0.4, 1, clear(simd_mix(g.colour, SIMD3(1, 1, 1), SIMD3(repeating: 0.6)), Double(g.fill) * (1 - t)), clear(g.colour, 0.7 * (1 - t)))
                hoop(at, u, v, out * 0.4, out, 1, clear(g.colour, 0.7 * (1 - t)), clear(g.colour, 0))
                continue
            }
            hoop(at, u, v, max(0, out - g.thick), out, 1, clear(g.colour, (1 - t) * 0.4), clear(g.colour, 1 - t))
            if g.fill > 0 { hoop(at, u, v, 0, max(0, out - g.thick), 1, clear(g.colour, 0.6 * Double(g.fill) * (1 - t)), clear(g.colour, Double(g.fill) * (1 - t))) }
        }
        rings.removeAll { $0.age >= $0.life }
        for k in streaks.indices {
            streaks[k].age += dt
            let s = streaks[k], share = 1 - s.age / s.life
            for (a, b) in zip(s.path, s.path.dropFirst()) {
                ribbon(a, b, s.wide * 2.4, clear(s.colour, share * 0.35), clear(s.colour, share * 0.35))
                ribbon(a, b, s.wide, clear(simd_mix(s.colour, SIMD3(1, 1, 1), SIMD3(repeating: 0.5)), share), clear(simd_mix(s.colour, SIMD3(1, 1, 1), SIMD3(repeating: 0.5)), share))
            }
        }
        streaks.removeAll { $0.age >= $0.life }
        for k in balls.indices {
            balls[k].age += dt
            balls[k].at += balls[k].way * step
            balls[k].way *= exp(-1.5 * step)
            balls[k].half += balls[k].grow * step
            let b = balls[k], left = Double(b.alpha) * (1 - b.age / b.life)
            // Out toward the glass, clear of the road's banks.
            hoop(b.at + toward * r * 2, right, up, 0, b.half, 1, clear(b.colour, left), clear(b.colour, 0))
        }
        balls.removeAll { $0.age >= $0.life }
        for k in pluses.indices {
            pluses[k].age += dt
            pluses[k].at += pluses[k].way * step
            let p = pluses[k], ink = clear(Self.mend, 1 - p.age / p.life)
            ribbon(p.at - right * p.size, p.at + right * p.size, p.size * 0.45, ink, ink)
            ribbon(p.at - up * p.size, p.at + up * p.size, p.size * 0.45, ink, ink)
        }
        pluses.removeAll { $0.age >= $0.life }

        // Which way each ship is really going, whatever its nose says.
        for (k, car) in state.cars.enumerated() where k < ships.count && car.speed > 0.05 && !car.wrecked {
            let along = SIMD3(Float(car.velocity.x), Float(car.velocity.y), 0) * Float(20 / points * Race3DStage.scale)
            let from = ships[k] + SIMD3(0, 0, r * 0.4), tint = tints.indices.contains(k) ? tints[k] : SIMD3(1, 1, 1)
            ribbon(from, from + along, r * 0.09, clear(tint, 0.6), clear(tint, 0.15))
        }
        // The brakes, out of the nose.
        for (k, car) in state.cars.enumerated() where k < ships.count && car.retroing && !car.wrecked {
            let nose = SIMD3(Float(cos(car.heading)), Float(sin(car.heading)), 0), side = SIMD3(-nose.y, nose.x, 0)
            let ink = Race3DMesh.rgb(TrackScene.arcColor)
            for sign: Float in [-1, 1] {
                let from = ships[k] + nose * r * 0.9 + side * r * 0.35 * sign + SIMD3(0, 0, r * 0.4)
                ribbon(from, from + (nose + side * 0.25 * sign) * r * 0.9, r * 0.25, clear(ink, 0.9), clear(ink, 0))
            }
        }
        // Where the pilot's jump comes down: a ring on the road, and a second
        // one closing onto it as the ground comes up.
        if let landing {
            let side = simd_normalize(simd_cross(SIMD3(0, 1, 0.01), landing.up)), ahead = simd_cross(landing.up, side)
            let ink = landing.out ? SIMD3<Float>(1, 0.1, 0.06) : SIMD3<Float>(0.45, 1, 0.75)
            let wide = r * 1.5, close = wide + r * 3 * Float(min(1, landing.seconds))
            hoop(landing.at, side, ahead, 0, wide, 1, clear(ink, 0.22), clear(ink, 0.22))
            hoop(landing.at, side, ahead, wide * 0.84, wide, 1, clear(ink, 0.9), clear(ink, 0.9))
            hoop(landing.at, side, ahead, close, close + r * 0.12, 1, clear(ink, 0.55), clear(ink, 0.55))
        }
        if let mark {
            let half = r * (mark.big ? 1.6 : 0.8), ink = clear(Race3DMesh.rgb(mark.big ? TrackScene.ropeColor : .white), 0.75)
            hoop(place(mark.at, lift: 0.8), right, up, half * 0.86, half, 1, ink, ink)
        }
        if let g = gauge, let pilot = ships.first {
            let hold = g.share >= 0.8 ? 1.0 : 0.55, share = min(1, 1 - (g.age - hold) / 0.35)
            gauge?.age += dt
            if share <= 0 { gauge = nil } else {
                let fill = min(1, g.share), out = r * 2.3
                let colour = Race3DMesh.rgb(UIColor(hue: CGFloat(0.33 * (1 - fill)), saturation: 0.95, brightness: 1, alpha: 1))
                // Out toward the glass, so the road never cuts it off.
                let at = pilot + toward * r * 5, dim = clear(SIMD3(1, 1, 1), 0.12 * share), full = clear(colour, share)
                hoop(at, right, up, out * 0.9, out, 1, dim, dim)
                hoop(at, right, up, out * 0.86, out * 1.04, fill, full, full)
            }
        }

        for k in puffs.indices {
            puffs[k].age += dt
            let p = puffs[k], t = Float(min(1, p.age / p.life))
            billow(p.at + SIMD3(0, 0, r * t), p.from + (p.to - p.from) * t, Float(k), SIMD3(repeating: 0.22), p.alpha * (1 - t))
        }
        puffs.removeAll { $0.age >= $0.life }
        for k in curls.indices {
            curls[k].age += dt
            let c = curls[k], t = Float(min(1, c.age / Self.wake.life))
            // Out fast, then hanging: most of the drift is in the first third.
            let drift = 1 - (1 - t) * (1 - t)
            let size = Float(Self.wake.from + (Self.wake.to - Self.wake.from) * Double(drift)) * r
            billow(c.at + c.way * drift * Float(Self.wake.life), size, c.turn + t * 0.8, c.tint, c.alpha * min(1, t * 8) * (1 - t) * (1 - t))
        }
        curls.removeAll { $0.age >= Self.wake.life }
        // The engines' own smoke is worked out in 2D; here it is stood up.
        if plumeHeights.count != plumes.count { plumeHeights = Array(repeating: (.infinity, 0), count: plumes.count) }
        let world = Race3DStage.scale / points
        for (k, p) in plumes.enumerated() where p.active {
            if p.age < plumeHeights[k].age, cars.indices.contains(p.ownerCar) {
                let (surface, car) = surface.under(cars[p.ownerCar]), i = min(max(0, car.sampleIndex), surface.track.samples.count - 1)
                plumeHeights[k].z = Float((surface.height(i, max(-surface.right[i], min(surface.left[i], car.railOffset))) + radius * 0.6) * Race3DStage.scale)
            }
            plumeHeights[k].age = p.age
            let t = p.age / p.lifetime, grow = 1 - pow(1 - t, 3)
            let half = Float(p.startScale + (p.endScale - p.startScale) * grow) * 32 * Float(world)
            let alpha = Float(min(1, p.baseAlpha * (1 - t) * (1 - t) * min(1, p.age / 0.12) * (1 + 0.35 * p.glow)))
            guard alpha > 0.01 else { continue }
            let tint = TrackScene.engineSmokeTint + (p.glowColour - TrackScene.engineSmokeTint) * Double(min(1, p.glow * 0.85))
            let at = SIMD3(Float(p.x) * Float(world), Float(p.y) * Float(world), plumeHeights[k].z + half * 0.35)
            billow(at, half, Float(p.rotation), SIMD3<Float>(tint * tint) * 0.6, alpha * 0.8)
        }
        light.geometry = glow.geometry(lightInk)
        smoke.geometry = cloud.geometry(smokeInk)
    }
}

// MARK: - Words and pictures on the glass

/// Flat things that ride the camera or a ship and always face the pilot:
/// name tags, the place and lap behind the road, the slow-motion edges.
@MainActor
final class Race3DGlass {
    /// Hangs off the camera.
    let node = SCNNode()
    private let backdrop = SCNNode(), wash = SCNNode(), edges = SCNNode()
    private var figures: [SCNNode] = []
    private var figurePlanes = NSMapTable<SKTexture, SCNGeometry>.weakToStrongObjects()
    private weak var edgeTexture: SKTexture?
    private var washColour: UIColor?

    init() {
        backdrop.renderingOrder = -8
        // The slow-motion wash colours the sky behind the track, never the
        // track: over it, every corner lost its shape in a haze.
        for (part, order) in [(wash, -8), (edges, 191)] {
            part.geometry = Self.plane(UIColor.clear)
            part.renderingOrder = order
            part.isHidden = true
            node.addChildNode(part)
        }
        node.addChildNode(backdrop)
    }

    static func plane(_ contents: Any?, width: CGFloat = 1, height: CGFloat = 1) -> SCNPlane {
        let plane = SCNPlane(width: width, height: height)
        let ink = plane.firstMaterial!
        ink.lightingModel = .constant
        ink.diffuse.contents = contents
        ink.isDoubleSided = true
        ink.readsFromDepthBuffer = false
        ink.writesToDepthBuffer = false
        return plane
    }

    /// `unit` is one point of the glass at distance `depth` from the camera.
    func show(_ scene: TrackScene, unit: Float, depth: Float) {
        node.simdPosition = SIMD3(0, 0, -depth)
        node.simdScale = SIMD3(repeating: unit)
        // Edges and wash: the 2D scene has already worked out how strong.
        let size = SIMD3(Float(scene.size.width) * 1.05, Float(scene.size.height) * 1.05, 1)
        edges.isHidden = scene.vignette.isHidden
        if !edges.isHidden, let texture = scene.vignette.texture {
            if edgeTexture !== texture {
                edgeTexture = texture
                edges.geometry?.firstMaterial?.diffuse.contents = texture.cgImage()
            }
            edges.simdScale = size
            edges.opacity = scene.vignette.alpha
        }
        wash.isHidden = scene.slowTint.isHidden
        if !wash.isHidden {
            if washColour != scene.slowTint.color {
                washColour = scene.slowTint.color
                wash.geometry?.firstMaterial?.diffuse.contents = scene.slowTint.color
            }
            wash.simdScale = size
            // Mixed in linear light, the same share of colour swamps a dark road.
            wash.opacity = pow(scene.slowTint.alpha, 1.6) * 0.5
        }
        // The place, lap, speed and clock, copied off the 2D scene glyph by glyph.
        let stats = scene.backdropStats
        backdrop.isHidden = !TrackHUD.statsBehindTrack
        guard !backdrop.isHidden else { return }
        backdrop.opacity = stats.node.alpha
        var used = 0
        func copy(_ from: SKNode, _ x: CGFloat, _ y: CGFloat, _ scale: CGFloat, _ alpha: CGFloat) {
            for child in from.children where !child.isHidden {
                let cx = x + child.position.x * scale, cy = y + child.position.y * scale, grow = scale * child.xScale, clear = alpha * child.alpha
                if let sprite = child as? SKSpriteNode {
                    guard let texture = sprite.texture, sprite.size.width > 0, let image = BackdropStats.images.object(forKey: texture) else { continue }
                    let plane = figurePlanes.object(forKey: texture) ?? {
                        let plane = Self.plane(image)
                        figurePlanes.setObject(plane, forKey: texture)
                        return plane
                    }()
                    if used == figures.count {
                        let figure = SCNNode()
                        figure.renderingOrder = -8
                        backdrop.addChildNode(figure)
                        figures.append(figure)
                    }
                    let figure = figures[used], w = sprite.size.width * scale, h = sprite.size.height * scale
                    used += 1
                    figure.isHidden = false
                    if figure.geometry !== plane { figure.geometry = plane }
                    figure.simdScale = SIMD3(Float(w), Float(h), 1)
                    figure.simdPosition = SIMD3(Float(cx + (0.5 - sprite.anchorPoint.x) * w), Float(cy + (0.5 - sprite.anchorPoint.y) * h), 0)
                    figure.opacity = clear
                } else {
                    copy(child, cx, cy, grow, clear)
                }
            }
        }
        copy(stats.node, 0, 0, 1, 1)
        for figure in figures.dropFirst(used) { figure.isHidden = true }
    }
}

/// A line of words standing by a ship.
@MainActor
final class Race3DTag {
    let node = SCNNode()
    private var said = "", ink: UIColor?
    private var size = CGSize.zero
    /// GRIND, HOLD and RAIL flip many times a second: each is painted once.
    private struct Words: Hashable { var words: String, ink: UIColor, backed: Bool }
    private static var painted: [Words: (SCNPlane, CGSize)] = [:]

    init() {
        node.renderingOrder = 100
        node.castsShadow = false
        node.isHidden = true
    }

    /// `unit` is one point of the glass out where the ships are.
    func show(_ words: String?, _ colour: UIColor, at place: SIMD3<Float>, facing camera: simd_quatf, unit: Float, backed: Bool = false) {
        node.isHidden = words?.isEmpty ?? true
        guard let words, !node.isHidden else { return }
        if words != said || colour != ink {
            said = words
            ink = colour
            let key = Words(words: words, ink: colour, backed: backed)
            if let (plane, box) = Self.painted[key] {
                node.geometry = plane
                size = box
            } else {
            if Self.painted.count > 200 { Self.painted = [:] }
            let text = NSAttributedString(string: words, attributes: [
                .font: UIFont(name: "AvenirNext-Heavy", size: 10) ?? .systemFont(ofSize: 10, weight: .heavy), .foregroundColor: colour,
            ])
            let box = text.size()
            size = CGSize(width: ceil(box.width) + 10, height: ceil(box.height) + 2)
            let format = UIGraphicsImageRendererFormat()
            format.scale = 3
            let image = UIGraphicsImageRenderer(size: size, format: format).image { _ in
                if backed {
                    UIColor.black.withAlphaComponent(0.8).setFill()
                    UIBezierPath(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: 5).fill()
                }
                text.draw(at: CGPoint(x: 5, y: 1))
            }
            let plane = Race3DGlass.plane(image)
            Self.painted[key] = (plane, size)
            node.geometry = plane
            }
        }
        node.simdPosition = place
        node.simdOrientation = camera
        node.simdScale = SIMD3(Float(size.width) * unit, Float(size.height) * unit, 1)
    }
}
