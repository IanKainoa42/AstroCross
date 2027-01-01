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
    /// fits all eight. The parts themselves are in `Race3DHullParts`.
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
    /// What is bolted on, from the workbench; nil is stock all round.
    let build: HullBuild
    /// The deck plate, front to back down one side and up the other.
    let deck: [SIMD2<Float>]

    private let look: HullLook

    init(_ hull: Hull, build: HullBuild? = nil) {
        look = hull.look
        self.build = build ?? HullBuild(name: "", hull: hull)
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
        // Out between the tips of a forked nose, not buried in the notch.
        let noseY = max(Self.front(outline), front - 4)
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

    /// The solid ship in the pilot's colour, parts and all in one mesh.
    /// `shine`: the canopy catches the light. Only the pilot's own does in a
    /// race (Ian 2026-12-28: "just ours. The other opponents should just
    /// race flat and dead. So we can always tell which is ours").
    func body(tint: UIColor, shine: Bool = true) -> SCNNode {
        let inks = Inks(tint)
        var all = frame(inks)
        for mount in HullMount.allCases { all.add(piece(mount, inks)) }
        return Self.node(all, shine: shine)
    }

    /// A very thin line of light round the top of the pilot's own hull.
    func edgeLight(tint: UIColor) -> SCNNode {
        var mesh = Race3DMesh()
        let z = Self.hover + 4.5, ink = Race3DMesh.rgb(Self.mix(tint, .white, 0.75))
        for (k, p) in outline.enumerated() {
            let q = outline[(k + 1) % outline.count]
            func at(_ v: SIMD2<Float>, _ share: Float) -> SIMD3<Float> { SIMD3(v.x * share, v.y * share, z) }
            mesh.quad(at(p, 0.93), at(q, 0.93), at(q, 0.89), at(p, 0.89), ink)
        }
        let node = SCNNode(geometry: mesh.geometry(.flat))
        node.castsShadow = false
        return node
    }

    /// The bare hull, for the workbench, which hangs each mount on its own.
    func frameNode(tint: UIColor) -> SCNNode { Self.node(frame(Inks(tint))) }

    func mountNode(_ mount: HullMount, tint: UIColor) -> SCNNode {
        let node = Self.node(piece(mount, Inks(tint)))
        node.name = mount.rawValue
        return node
    }

    /// Under plate, armour, deck.
    private func frame(_ inks: Inks) -> Piece {
        let h = Self.hover
        var piece = Piece()
        plate(&piece.solid, Self.scaled(outline, 0.8, 0.86), from: h - 0.6, to: h + 1.2, inset: 1.12, inks.steel)
        plate(&piece.solid, outline, from: h + 1.2, to: h + 4.4, inset: 0.9, inks.paint)
        plate(&piece.solid, deck, from: h + 4.2, to: h + 7.6, inset: 0.8, inks.dark)
        return piece
    }

    private static func node(_ piece: Piece, shine: Bool = true) -> SCNNode {
        let node = SCNNode()
        if !piece.solid.isEmpty {
            let shell = SCNNode(geometry: piece.solid.geometry(.lit))
            shell.geometry?.firstMaterial?.emission.contents = UIColor(white: 0.03, alpha: 1)
            node.addChildNode(shell)
        }
        if !piece.lit.isEmpty {
            let lamps = SCNNode(geometry: piece.lit.geometry(.flat))
            lamps.castsShadow = false
            node.addChildNode(lamps)
        }
        for glass in piece.glass {
            let sphere = SCNSphere(radius: 1)
            sphere.segmentCount = 20
            sphere.firstMaterial?.lightingModel = shine ? .blinn : .lambert
            sphere.firstMaterial?.diffuse.contents = UIColor(red: 0.04, green: 0.07, blue: 0.12, alpha: 1)
            sphere.firstMaterial?.specular.contents = UIColor.white
            sphere.firstMaterial?.shininess = 0.8
            let dome = SCNNode(geometry: sphere)
            dome.simdScale = glass.radii
            dome.simdPosition = glass.at
            node.addChildNode(dome)
        }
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
        for place in places(.magnets) {
            // Pushed out from under the hull, or the rider would never see them.
            let centre = SIMD3<Float>(place.at.x * 1.2, place.at.y * 1.1, 0)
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

    /// Where the fitted engines' flames come out.
    var jets: [(at: SIMD3<Float>, width: Float, length: Float)] { piece(.jets, Inks(.white)).jets }

    /// A jet out of every nozzle the fitted engines have, in the hull's own
    /// flame colours round a hot core. Each child stands at its nozzle, so
    /// stretching one along y leaves the nozzle where it is.
    func flame() -> SCNNode {
        let node = SCNNode()
        func cone(_ width: Float, _ length: Float, _ colour: SIMD3<Double>, glows: Bool) -> SCNNode {
            let cone = SCNCone(topRadius: 0, bottomRadius: CGFloat(width), height: CGFloat(length))
            cone.firstMaterial?.lightingModel = .constant
            cone.firstMaterial?.diffuse.contents = UIColor(red: colour.x, green: colour.y, blue: colour.z, alpha: 1)
            if glows {
                cone.firstMaterial?.blendMode = .add
                cone.firstMaterial?.writesToDepthBuffer = false
            }
            let part = SCNNode(geometry: cone)
            // A cone's axis is +y with the point up: turn the point to the tail.
            part.eulerAngles.x = .pi
            part.simdPosition.y = -length / 2
            part.castsShadow = false
            part.renderingOrder = glows ? 75 : 74
            return part
        }
        for jet in jets {
            let nozzle = SCNNode(), length = jet.length * 1.7 * Float(look.flameLength)
            nozzle.simdPosition = jet.at
            nozzle.addChildNode(cone(jet.width, length, look.flame, glows: true))
            nozzle.addChildNode(cone(jet.width * 0.5, length * 0.6, look.flameCore, glows: false))
            node.addChildNode(nozzle)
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

    static func disc(_ mesh: inout Race3DMesh, _ at: SIMD3<Float>, radius: Float, _ colour: SIMD3<Float>) {
        for k in 0 ..< 12 { mesh.quad(at, at + spoke(k, 12) * radius, at + spoke(k + 1, 12) * radius, at, colour) }
    }

    static func spoke(_ k: Int, _ of: Int) -> SIMD3<Float> {
        let a = Float(k) / Float(of) * 2 * .pi
        return SIMD3(cos(a), 0, sin(a))
    }

    static func box(_ mesh: inout Race3DMesh, _ at: SIMD3<Float>, _ size: SIMD3<Float>, _ colour: SIMD3<Float>) {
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

    static func mix(_ a: UIColor, _ b: UIColor, _ share: CGFloat) -> UIColor {
        var p = (CGFloat(0), CGFloat(0), CGFloat(0), CGFloat(0)), q = p
        a.getRed(&p.0, green: &p.1, blue: &p.2, alpha: &p.3)
        b.getRed(&q.0, green: &q.1, blue: &q.2, alpha: &q.3)
        return UIColor(red: p.0 + (q.0 - p.0) * share, green: p.1 + (q.1 - p.1) * share, blue: p.2 + (q.2 - p.2) * share, alpha: 1)
    }

    // MARK: Reading an outline

    /// Half the hull's width at `y`.
    static func half(_ ring: [SIMD2<Float>], _ y: Float) -> Float {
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
