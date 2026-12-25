import SceneKit
import UIKit
import WARBLECore
import simd

/// The 3D ship: the hull's own outline as stacked armour plates, two engines,
/// a canopy, and four magnets underneath that hold it off the road (Ian
/// 2026-12-25, picked off the Armoured sheet). Looks only: every hull still
/// collides as the same circle. Sizes are in the outline's units, +y the nose
/// and z = 0 the road.
struct Race3DHull {
    /// Where parts bolt on, worked out from each hull's outline so one part
    /// fits all eight. Everything here is stock today; the spots are laid out
    /// now so parts can be sold later without redrawing a hull.
    struct Spots {
        var engines: [SIMD3<Float>]
        var wingTips: [SIMD3<Float>]
        var tail, nose, deck, canopy: SIMD3<Float>
        var magnets: [SIMD3<Float>]
    }

    /// How high the magnets hold the hull.
    static let hover: Float = 5.5

    let outline: [SIMD2<Float>]
    let spots: Spots
    /// The deck plate, front to back down one side and up the other.
    private let deck: [SIMD2<Float>]

    init(_ hull: Hull) {
        let outline = hull.spec.outline.silhouette.map { SIMD2<Float>(Float($0.x), Float($0.y)) }
        self.outline = outline
        let xs = outline.map(\.x), ys = outline.map(\.y)
        let wide = xs.max() ?? 14, front = ys.max() ?? 30, back = ys.min() ?? -19
        let h = Self.hover

        // The deck keeps a flat top wide enough to carry parts, even on a dart.
        let rear = back + 4
        var widths = (0 ... 7).map { k -> SIMD2<Float> in
            let y = rear + (front * 0.86 - rear) * Float(k) / 7
            let half = Self.half(outline, y)
            return SIMD2(max(min(half * 0.66, 11), min(2.6, half * 0.95)), y)
        }
        for k in 1 ..< 7 { widths[k].x = (widths[k - 1].x + 2 * widths[k].x + widths[k + 1].x) / 4 }
        deck = widths.map { SIMD2(-$0.x, $0.y) }.reversed() + widths

        let ex = max(3.4, min(6.5, wide * 0.36))
        // Never tucked under the deck's back edge (Scarab's booms leave a notch).
        let ey = min(Self.rear(outline, ex) + 2, rear + 1.5)
        let widest = outline.max { $0.x < $1.x }?.y ?? 0
        let noseY = Self.front(outline)
        let fore = max(2.4, Self.half(outline, 7) - 2.2), aft = max(4, Self.half(outline, -7) - 2.6)
        spots = Spots(
            engines: [SIMD3(-ex, ey, h + 5), SIMD3(ex, ey, h + 5)],
            wingTips: [SIMD3(1.8 - wide, widest + 0.5, h + 4), SIMD3(wide - 1.8, widest + 0.5, h + 4)],
            tail: SIMD3(0, -6, h + 7.6), nose: SIMD3(0, noseY, h + 3),
            deck: SIMD3(0, 0, h + 7.6), canopy: SIMD3(0, 8, h + 7.6),
            magnets: [SIMD3(-fore, 7, h - 1.4), SIMD3(fore, 7, h - 1.4), SIMD3(-aft, -7, h - 1.4), SIMD3(aft, -7, h - 1.4)]
        )
    }

    // MARK: Nodes

    /// The solid ship, in the pilot's colour.
    func body(tint: UIColor) -> SCNNode {
        let paint = Race3DMesh.rgb(tint)
        let dark = Race3DMesh.rgb(Self.mix(tint, UIColor(red: 0.07, green: 0.075, blue: 0.1, alpha: 1), 0.72))
        let steel = Race3DMesh.rgb(UIColor(red: 0.2, green: 0.21, blue: 0.26, alpha: 1))
        let hot = Race3DMesh.rgb(UIColor(red: 0.6, green: 0.9, blue: 1, alpha: 1))
        let h = Self.hover
        var solid = Race3DMesh(), lit = Race3DMesh()

        // Under plate, armour, deck.
        plate(&solid, Self.scaled(outline, 0.8, 0.86), from: h - 0.6, to: h + 1.2, inset: 1.12, steel)
        plate(&solid, outline, from: h + 1.2, to: h + 4.4, inset: 0.9, paint)
        plate(&solid, deck, from: h + 4.2, to: h + 7.6, inset: 0.8, dark)
        for at in spots.engines {
            Self.drum(&solid, at, radius: 2.5, length: 7, steel)
            Self.disc(&lit, at - SIMD3(0, 3.55, 0), radius: 1.85, hot)
        }
        let glow = Race3DMesh.rgb(Self.mix(tint, .white, 0.3))
        for at in spots.magnets {
            Self.box(&solid, at, SIMD3(3.6, 5.6, 2), steel)
            Self.box(&lit, at - SIMD3(0, 0, 1.2), SIMD3(2.8, 4.8, 0.6), glow)
        }

        let node = SCNNode()
        let shell = SCNNode(geometry: solid.geometry(.lit))
        shell.geometry?.firstMaterial?.emission.contents = UIColor(white: 0.03, alpha: 1)
        node.addChildNode(shell)
        let lamps = SCNNode(geometry: lit.geometry(.flat))
        lamps.castsShadow = false
        node.addChildNode(lamps)
        node.addChildNode(canopy())
        return node
    }

    private func canopy() -> SCNNode {
        let glass = SCNSphere(radius: 1)
        glass.segmentCount = 20
        glass.firstMaterial?.lightingModel = .blinn
        glass.firstMaterial?.diffuse.contents = UIColor(red: 0.04, green: 0.07, blue: 0.12, alpha: 1)
        glass.firstMaterial?.specular.contents = UIColor.white
        glass.firstMaterial?.shininess = 0.8
        let node = SCNNode(geometry: glass)
        node.simdScale = SIMD3(2.5, 5.7, 2.1)
        node.simdPosition = spots.canopy
        return node
    }

    /// A ring of light on the road under each magnet: colours only, added to
    /// whatever is beneath, so black is nothing at all.
    func magnetLight(tint: UIColor) -> SCNNode {
        let full = Race3DMesh.rgb(tint), hot = Race3DMesh.rgb(Self.mix(tint, .white, 0.45))
        // Radius and light, from the middle out.
        let bands: [(r: Float, c: SIMD3<Float>)] = [
            (0, full * 0.35), (3.6, full * 0.3), (4.8, full * 0.55), (5.5, hot * 0.6), (6.2, full * 0.45), (9.5, .zero),
        ]
        var mesh = Race3DMesh()
        let steps = 28
        for at in spots.magnets {
            // Pushed out from under the hull, or the rider would never see them.
            let centre = SIMD3<Float>(at.x * 1.2, at.y * 1.1, 0)
            for k in 0 ..< steps {
                let a = Float(k) / Float(steps) * 2 * .pi, b = Float(k + 1) / Float(steps) * 2 * .pi
                let u = SIMD3<Float>(cos(a), sin(a), 0), v = SIMD3<Float>(cos(b), sin(b), 0)
                for (inner, outer) in zip(bands, bands.dropFirst()) {
                    mesh.quad(centre + u * inner.r, centre + v * inner.r, centre + v * outer.r, centre + u * outer.r, inner.c, outer.c)
                }
            }
        }
        let node = SCNNode(geometry: mesh.geometry(.paint))
        node.geometry?.firstMaterial?.blendMode = .add
        node.castsShadow = false
        return node
    }

    /// One jet behind each engine.
    func flame() -> SCNNode {
        let node = SCNNode()
        let cone = SCNCone(topRadius: 0, bottomRadius: 1.9, height: 15)
        cone.firstMaterial?.lightingModel = .constant
        cone.firstMaterial?.diffuse.contents = UIColor(red: 0.55, green: 0.8, blue: 1, alpha: 1)
        for at in spots.engines {
            let jet = SCNNode(geometry: cone)
            // A cone's axis is +y with the point up: turn the point to the tail.
            jet.eulerAngles.x = .pi
            jet.simdPosition = at - SIMD3(0, 11, 0)
            jet.castsShadow = false
            node.addChildNode(jet)
        }
        return node
    }

    // MARK: Shapes

    /// A slab with this footprint, its top drawn in by `inset`.
    private func plate(_ mesh: inout Race3DMesh, _ ring: [SIMD2<Float>], from low: Float, to high: Float, inset: Float, _ colour: SIMD3<Float>) {
        let top = Self.scaled(ring, inset, inset)
        let crown = SIMD3<Float>(0, 2, high), keel = SIMD3<Float>(0, 2, low)
        for k in ring.indices {
            let n = (k + 1) % ring.count
            mesh.quad(SIMD3(ring[k], low), SIMD3(ring[n], low), SIMD3(top[n], high), SIMD3(top[k], high), colour)
            mesh.quad(crown, SIMD3(top[k], high), SIMD3(top[n], high), crown, colour)
            // A floor, so the hull casts a whole shadow.
            mesh.quad(keel, SIMD3(ring[n], low), SIMD3(ring[k], low), keel, colour * 0.4)
        }
    }

    /// A round tube lying along y.
    private static func drum(_ mesh: inout Race3DMesh, _ at: SIMD3<Float>, radius: Float, length: Float, _ colour: SIMD3<Float>) {
        for k in 0 ..< 12 {
            let u = spoke(k, 12) * radius, v = spoke(k + 1, 12) * radius, y = SIMD3<Float>(0, length / 2, 0)
            mesh.quad(at + u - y, at + v - y, at + v + y, at + u + y, colour)
            mesh.quad(at + y, at + u + y, at + v + y, at + y, colour)
            mesh.quad(at - y, at + v - y, at + u - y, at - y, colour * 0.5)
        }
    }

    private static func disc(_ mesh: inout Race3DMesh, _ at: SIMD3<Float>, radius: Float, _ colour: SIMD3<Float>) {
        for k in 0 ..< 12 { mesh.quad(at, at + spoke(k, 12) * radius, at + spoke(k + 1, 12) * radius, at, colour) }
    }

    private static func spoke(_ k: Int, _ of: Int) -> SIMD3<Float> {
        let a = Float(k) / Float(of) * 2 * .pi
        return SIMD3(cos(a), 0, sin(a))
    }

    private static func box(_ mesh: inout Race3DMesh, _ at: SIMD3<Float>, _ size: SIMD3<Float>, _ colour: SIMD3<Float>) {
        let s = size / 2
        func p(_ x: Float, _ y: Float, _ z: Float) -> SIMD3<Float> { at + SIMD3(x, y, z) * s }
        mesh.quad(p(-1, -1, 1), p(1, -1, 1), p(1, 1, 1), p(-1, 1, 1), colour)
        mesh.quad(p(-1, 1, -1), p(1, 1, -1), p(1, -1, -1), p(-1, -1, -1), colour)
        for (a, b) in [((-1, -1), (1, -1)), ((1, -1), (1, 1)), ((1, 1), (-1, 1)), ((-1, 1), (-1, -1))] as [((Float, Float), (Float, Float))] {
            mesh.quad(p(a.0, a.1, -1), p(b.0, b.1, -1), p(b.0, b.1, 1), p(a.0, a.1, 1), colour)
        }
    }

    /// Drawn in about a point a little ahead of the middle.
    private static func scaled(_ ring: [SIMD2<Float>], _ x: Float, _ y: Float) -> [SIMD2<Float>] {
        ring.map { SIMD2($0.x * x, $0.y * y + (1 - y) * 4) }
    }

    private static func mix(_ a: UIColor, _ b: UIColor, _ share: CGFloat) -> UIColor {
        var p = (CGFloat(0), CGFloat(0), CGFloat(0), CGFloat(0)), q = p
        a.getRed(&p.0, green: &p.1, blue: &p.2, alpha: &p.3)
        b.getRed(&q.0, green: &q.1, blue: &q.2, alpha: &q.3)
        return UIColor(red: p.0 + (q.0 - p.0) * share, green: p.1 + (q.1 - p.1) * share, blue: p.2 + (q.2 - p.2) * share, alpha: 1)
    }

    // MARK: Reading an outline

    /// Half the hull's width at `y`.
    private static func half(_ ring: [SIMD2<Float>], _ y: Float) -> Float {
        crossings(ring.map { SIMD2($0.y, $0.x) }, y).map(abs).max() ?? 0
    }

    /// Where the hull ends, going back along `x`.
    private static func rear(_ ring: [SIMD2<Float>], _ x: Float) -> Float { crossings(ring, x).min() ?? -15 }

    private static func front(_ ring: [SIMD2<Float>]) -> Float { crossings(ring, 0.1).max() ?? 25 }

    /// The y of every edge that crosses `x`.
    private static func crossings(_ ring: [SIMD2<Float>], _ x: Float) -> [Float] {
        ring.indices.compactMap { k in
            let a = ring[k], b = ring[(k + 1) % ring.count]
            guard (a.x - x) * (b.x - x) <= 0, abs(a.x - b.x) > 0.01 else { return nil }
            return a.y + (b.y - a.y) * (x - a.x) / (b.x - a.x)
        }
    }
}
