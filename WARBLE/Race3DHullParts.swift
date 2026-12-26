import UIKit
import WARBLECore
import simd

/// Every part the workbench can bolt on, as shapes. Each is drawn once, about
/// its own mount with +x outward, +y the nose and z up, then placed, sized
/// and mirrored onto the hull; anything that has to follow the hull reads its
/// outline, so one part fits all eight.
extension Race3DHull {
    struct Inks {
        let paint, dark, steel, hot, glow: SIMD3<Float>

        init(_ tint: UIColor) {
            paint = Race3DMesh.rgb(tint)
            dark = Race3DMesh.rgb(mix(tint, UIColor(red: 0.07, green: 0.075, blue: 0.1, alpha: 1), 0.72))
            steel = Race3DMesh.rgb(UIColor(red: 0.2, green: 0.21, blue: 0.26, alpha: 1))
            hot = Race3DMesh.rgb(UIColor(red: 0.6, green: 0.9, blue: 1, alpha: 1))
            glow = Race3DMesh.rgb(mix(tint, .white, 0.3))
        }
    }

    /// Shaded shapes, lamps, glass domes, and where any flames come out.
    struct Piece {
        var solid = Race3DMesh(), lit = Race3DMesh()
        var glass: [(at: SIMD3<Float>, radii: SIMD3<Float>, turn: simd_quatf)] = []
        var jets: [(at: SIMD3<Float>, width: Float, length: Float, turn: simd_quatf)] = []

        mutating func add(_ other: Piece, at place: Place = Place()) {
            solid.add(other.solid, place)
            lit.add(other.lit, place)
            glass += other.glass.map { (place.point($0.at), $0.radii * place.size, place.turn * $0.turn) }
            jets += other.jets.map { (place.point($0.at), $0.width * place.size, $0.length * place.size, place.turn * $0.turn) }
        }

        mutating func dome(_ at: SIMD3<Float>, _ radii: SIMD3<Float>) {
            glass.append((at, radii, simd_quatf(angle: 0, axis: SIMD3(0, 0, 1))))
        }

        mutating func jet(_ at: SIMD3<Float>, width: Float, length: Float) {
            jets.append((at, width, length, simd_quatf(angle: 0, axis: SIMD3(0, 0, 1))))
        }
    }

    /// Where one copy of a part goes. `side` -1 draws it mirrored.
    struct Place {
        var at = SIMD3<Float>.zero
        var turn = simd_quatf(angle: 0, axis: SIMD3(0, 0, 1))
        var size: Float = 1
        var side: Float = 1

        func point(_ p: SIMD3<Float>) -> SIMD3<Float> { at + turn.act(SIMD3(p.x * side, p.y, p.z) * size) }
    }

    /// Every spot a mount's part is bolted to, moved by its fit.
    func places(_ mount: HullMount) -> [Place] {
        let fit = build[mount]
        let bare = build.part(on: mount).isBare
        let at: [SIMD3<Float>] = switch mount {
        case .wings: spots.wingTips
        case .jets: spots.engines
        case .magnets: spots.magnets
        case .armor: [spots.deck]
        case .nose: [spots.nose]
        case .tail: [spots.tail]
        case .canopy: [spots.canopy]
        }
        let turn = Float(fit.turn * .pi / 180), tilt = Float(fit.tilt * .pi / 180)
        return at.compactMap { spot in
            let side: Float = mount.isPaired && spot.x < 0 ? -1 : 1
            if mount.isPaired, !bare, fit.sides == (side < 0 ? .right : .left) { return nil }
            let swing = simd_quatf(angle: -turn * side, axis: SIMD3(0, 0, 1))
            let lean = mount == .wings
                ? simd_quatf(angle: -tilt * side, axis: SIMD3(0, 1, 0))
                : simd_quatf(angle: tilt, axis: SIMD3(1, 0, 0))
            return Place(at: spot + SIMD3(Float(fit.out) * side, Float(fit.along), Float(fit.up)),
                         turn: swing * lean, size: Float(fit.size), side: side)
        }
    }

    /// The part on a mount, every copy of it, placed.
    func piece(_ mount: HullMount, _ inks: Inks) -> Piece {
        let part = shape(build.part(on: mount).id, inks)
        var all = Piece()
        for place in places(mount) { all.add(part, at: place) }
        return all
    }

    // MARK: The parts

    private func shape(_ id: String, _ inks: Inks) -> Piece {
        var p = Piece()
        switch id {
        // MARK: Wings
        case "wing_keel":
            // A tall blade standing on the tip, down past the hull and up over it.
            Self.fin(&p.solid, x: 0.6, thick: 1.3, [(5, -3), (6.5, 0), (-3, 8.5), (-7, 8.5), (-6, -3)], inks.paint)
            Self.fin(&p.lit, x: 1.35, thick: 0.25, [(-4.2, 6.6), (-3.2, 7.6), (-6.2, 7.6), (-6.1, 6.6)], inks.glow)
        case "wing_glide":
            // Broad and flat, with an end plate.
            Self.flat(&p.solid, [(-2, 7), (9, 0), (9, -8), (-2, -7)], z: -0.7, thick: 1.4, inks.paint)
            Self.flat(&p.solid, [(-1, 3), (6.5, -1.6), (6.5, -5.6), (-1, -4.4)], z: 0.6, thick: 0.5, inks.dark)
            Self.fin(&p.solid, x: 9, thick: 1, [(1, -1.6), (-1, 3.2), (-9.5, 3.2), (-8.5, -1.6)], inks.steel)
        case "wing_razor":
            // Swept forward to a point, lit along its leading edge.
            Self.flat(&p.solid, [(-2, 3), (11.5, 12), (12, 10.4), (2.5, -6), (-2, -6)], z: -0.5, thick: 1, inks.dark)
            Self.flat(&p.lit, [(-1, 4.3), (11.5, 12.7), (11.6, 11.9), (-1, 3.4)], z: -0.3, thick: 0.7, inks.glow)
        case "wing_gyro":
            // A flywheel in a cage.
            Self.ring(&p.solid, at: SIMD3(4.2, 0, 0), inner: 4.6, outer: 6, thick: 2, inks.paint)
            Self.ring(&p.lit, at: SIMD3(4.2, 0, 0), inner: 3.5, outer: 4.2, thick: 0.9, inks.glow)
            Self.ring(&p.solid, at: SIMD3(4.2, 0, 0), inner: 0, outer: 1.8, thick: 3, inks.steel)
            Self.box(&p.solid, SIMD3(4.2, 0, 0), SIMD3(10, 1, 0.9), inks.steel)

        // MARK: Jets. The hull ends about where y is 0.
        case "jet_torch":
            // A short wide bell.
            Self.tube(&p.solid, [(4, 1.9), (0, 2.4), (-4.5, 3.6)], inks.steel)
            Self.disc(&p.lit, SIMD3(0, -4.55, 0), radius: 2.9, inks.hot)
            p.jet(SIMD3(0, -4.5, 0), width: 2.9, length: 12)
        case "jet_cruise":
            // A long slim nacelle with a needle in its intake.
            Self.tube(&p.solid, [(11, 0.2), (7.5, 1.3), (7.5, 2), (-5, 2.1), (-8, 1.5)], inks.paint)
            Self.tube(&p.solid, [(-3, 2.35), (-5, 2.35)], inks.steel)
            Self.disc(&p.lit, SIMD3(0, -8.05, 0), radius: 1.2, inks.hot)
            p.jet(SIMD3(0, -8, 0), width: 1.3, length: 19)
        case "jet_sip":
            // Two thrifty little pipes, one over the other.
            for z: Float in [-1.4, 1.6] {
                Self.tube(&p.solid, [(3.5, 1.3), (-4, 1.3)], at: SIMD3(0, 0, z), inks.steel)
                Self.disc(&p.lit, SIMD3(0, -4.05, z), radius: 0.85, inks.hot)
                p.jet(SIMD3(0, -4, z), width: 0.9, length: 9)
            }
        case "jet_afterburner":
            // Big, ribbed, and glowing between the ribs.
            Self.tube(&p.solid, [(5, 2.3), (3, 3.2), (-6, 3.2), (-9, 2.6)], inks.steel)
            for y: Float in [1.6, -1, -3.6] { Self.tube(&p.lit, [(y, 3.3), (y - 0.8, 3.3)], inks.glow) }
            Self.disc(&p.lit, SIMD3(0, -9.05, 0), radius: 2.2, inks.hot)
            p.jet(SIMD3(0, -9, 0), width: 2.5, length: 25)
        case "jet_vector":
            // A square nozzle between two steering paddles.
            Self.box(&p.solid, SIMD3(0, 0, 0), SIMD3(5.4, 8, 3.6), inks.steel)
            Self.box(&p.lit, SIMD3(0, -4.1, 0), SIMD3(4.2, 0.3, 2.2), inks.hot)
            for x: Float in [-1, 1] {
                Self.fin(&p.solid, x: x * 3, thick: 0.7, [(-1, -2.2), (-1, 2.2), (-8, 1.5), (-8, -1.5)], inks.paint)
            }
            p.jet(SIMD3(0, -4, 0), width: 2, length: 14)
        case "jet_stock":
            Self.tube(&p.solid, [(3.5, 2.5), (-3.5, 2.5)], inks.steel)
            Self.disc(&p.lit, SIMD3(0, -3.55, 0), radius: 1.85, inks.hot)
            p.jet(SIMD3(0, -3.5, 0), width: 1.9, length: 15)

        // MARK: Armor. Drawn on the deck's top, z 0.
        case "plate_bumper": bumper(&p.solid, inks.steel)
        case "plate_weave":
            // Louvres down the deck, clear of the canopy.
            for (k, y) in stride(from: rearDeck + 0.5, through: frontDeck - 3, by: 2.9).enumerated() where y < 0 || y > 14 {
                let w = deckHalf(y + 1)
                guard w > 0.8 else { continue }
                Self.prism(&p.solid, [SIMD3(-w, y, 0), SIMD3(w, y, 0), SIMD3(w, y + 2.4, 1.3), SIMD3(-w, y + 2.4, 1.3)],
                           by: SIMD3(0, 0, 0.6), inks.paint * (k % 2 == 0 ? 1 : 0.45))
            }
        case "plate_soak":
            // Two thick slabs, ahead of the canopy and behind it.
            for (from, to) in [(rearDeck, Float(1)), (14.5, frontDeck)] where to - from > 2 {
                let ys = (0 ... 4).map { from + (to - from) * Float($0) / 4 }
                let ring = ys.map { SIMD3(deckHalf($0), $0, -0.3) } + ys.reversed().map { SIMD3(-deckHalf($0), $0, -0.3) }
                Self.prism(&p.solid, ring, by: SIMD3(0, 0, 2.8), inset: 0.8, inks.paint)
            }
        case "plate_needle":
            // Rows of raked spines along both edges of the deck.
            for y: Float in [-9, -3, 3, 9, 15] where y - 2 > rearDeck && y + 2 < frontDeck {
                let w = deckHalf(y)
                // On a dart the canopy fills the deck: leave it clear.
                if w < 3.4, (0 ... 15).contains(y) { continue }
                for side: Float in [-1, 1] {
                    Self.fin(&p.solid, x: w * side, thick: 0.9, [(y + 2.6, -0.4), (y - 5, 3.8), (y - 2, -0.4)], inks.glow)
                }
            }

        // MARK: Nose. The point of the hull is at y 0.
        case "nose_ram":
            Self.prism(&p.solid, [SIMD3(-5, -5, -2), SIMD3(-5.5, -1, -2), SIMD3(-2.6, 3, -2), SIMD3(2.6, 3, -2), SIMD3(5.5, -1, -2), SIMD3(5, -5, -2)],
                       by: SIMD3(0, 0, 4), inset: 0.84, inks.steel)
            Self.box(&p.lit, SIMD3(0, 2.7, 0), SIMD3(3.4, 0.7, 0.7), inks.glow)
        case "nose_lance":
            Self.tube(&p.solid, [(14, 0.05), (2, 0.9), (-5, 1.5)], inks.steel)
            Self.tube(&p.lit, [(3, 1.15), (2, 1.25)], inks.glow)
        case "nose_prongs":
            for x: Float in [-1, 1] {
                Self.flat(&p.solid, [(x * 1.2, -6), (x * 4.4, -5), (x * 4, 4), (x * 2.6, 9), (x * 2.6, 0)], z: -1, thick: 2, inks.paint)
            }
            Self.box(&p.lit, SIMD3(0, -0.5, 0), SIMD3(5.2, 0.6, 0.6), inks.glow)

        // MARK: Tail
        case "tail_fin":
            Self.fin(&p.solid, x: 0, thick: 1.2, [(4, -0.4), (-6, 9.5), (-10.5, 9.5), (-7.5, -0.4)], inks.paint)
            Self.fin(&p.lit, x: 0, thick: 1.4, [(-6.4, 8.3), (-7.2, 9), (-10, 9), (-9.8, 8.3)], inks.glow)
        case "tail_twin":
            for x: Float in [-1, 1] {
                // Canted out: the top edge is slid sideways.
                Self.prism(&p.solid, [SIMD3(x * 2.6, 2, -0.4), SIMD3(x * 5.6, -6, 7.5), SIMD3(x * 5.6, -9.5, 7.5), SIMD3(x * 2.6, -7, -0.4)],
                           by: SIMD3(0.9 * x, 0, 0), inks.paint)
            }
        case "tail_spoiler":
            for x: Float in [-3, 3] {
                Self.fin(&p.solid, x: x, thick: 0.8, [(-2, -0.4), (-6, 5), (-9, 5), (-6, -0.4)], inks.steel)
            }
            Self.flat(&p.solid, [(-11, -7), (-10, -4.6), (10, -4.6), (11, -7), (11, -9.6), (-11, -9.6)], z: 4.8, thick: 0.9, inks.paint)
            for x: Float in [-1, 1] { Self.fin(&p.solid, x: x * 11, thick: 0.8, [(-4.6, 3.6), (-4.6, 7), (-10, 7), (-10, 3.6)], inks.steel) }

        // MARK: Canopy
        case "canopy_long": p.dome(SIMD3(0, -1.5, 0), SIMD3(2.1, 9.5, 2.3))
        case "canopy_tandem":
            p.dome(SIMD3(0, 2.6, 0), SIMD3(2.1, 3.4, 2))
            p.dome(SIMD3(0, -4, 0.3), SIMD3(2.4, 3.8, 2.7))
        case "canopy_visor":
            Self.prism(&p.solid, [SIMD3(-3.4, -6, -0.4), SIMD3(3.4, -6, -0.4), SIMD3(2.8, 4, -0.4), SIMD3(-2.8, 4, -0.4)],
                       by: SIMD3(0, 0, 3), inset: 0.62, inks.steel)
            Self.box(&p.lit, SIMD3(0, 3.1, 0.9), SIMD3(4.4, 0.9, 0.7), inks.hot)
        case "canopy_stock": p.dome(.zero, SIMD3(2.5, 5.7, 2.1))

        // MARK: Magnets
        case "magnet_disc":
            Self.ring(&p.solid, at: .zero, inner: 0, outer: 3.4, thick: 2, inks.steel)
            Self.ring(&p.lit, at: SIMD3(0, 0, -1), inner: 1.6, outer: 3.7, thick: 0.6, inks.glow)
        case "magnet_sled":
            Self.box(&p.solid, .zero, SIMD3(2.4, 12.5, 2), inks.steel)
            Self.box(&p.lit, SIMD3(0, 0, -1.2), SIMD3(1.6, 11.5, 0.6), inks.glow)
        case "magnet_stock":
            Self.box(&p.solid, .zero, SIMD3(3.6, 5.6, 2), inks.steel)
            Self.box(&p.lit, SIMD3(0, 0, -1.2), SIMD3(2.8, 4.8, 0.6), inks.glow)
        default: break
        }
        return p
    }

    // MARK: Reading the hull

    private var rearDeck: Float { (deck.map(\.y).min() ?? -14) * 0.8 + 0.8 }
    private var frontDeck: Float { (deck.map(\.y).max() ?? 24) * 0.8 + 0.8 }
    /// Half the width of the deck's flat top, which is drawn in to 0.8.
    private func deckHalf(_ y: Float) -> Float { Self.half(deck, (y - 0.8) / 0.8) * 0.8 }

    /// A rail round the front of the hull, following its outline.
    private func bumper(_ mesh: inout Race3DMesh, _ colour: SIMD3<Float>) {
        // Cut fine, so the rail can start and stop part way along an edge.
        let ring = outline.indices.flatMap { k -> [SIMD2<Float>] in
            let a = outline[k], b = outline[(k + 1) % outline.count]
            let cuts = max(1, Int((simd_distance(a, b) / 1.5).rounded(.up)))
            return (0 ..< cuts).map { a + (b - a) * Float($0) / Float(cuts) }
        }
        let area = ring.indices.reduce(Float(0)) { sum, k in
            let a = ring[k], b = ring[(k + 1) % ring.count]
            return sum + a.x * b.y - b.x * a.y
        }
        let pushed = ring.indices.map { k -> SIMD2<Float> in
            let along = ring[(k + 1) % ring.count] - ring[(k + ring.count - 1) % ring.count]
            let out = SIMD2(along.y, -along.x) * (area > 0 ? 1 : -1)
            return ring[k] + (simd_length(out) > 0.01 ? simd_normalize(out) * 2 : .zero)
        }
        let top = SIMD2<Float>(-2.4, -3.4), low = SIMD2<Float>(-7, -5.8)
        for k in ring.indices {
            let n = (k + 1) % ring.count
            guard min(ring[k].y, ring[n].y) > 3 else { continue }
            func p(_ at: SIMD2<Float>, _ z: Float) -> SIMD3<Float> { SIMD3(at, z) }
            mesh.quad(p(ring[k] * 0.94, top.x), p(pushed[k], top.y), p(pushed[n], top.y), p(ring[n] * 0.94, top.x), colour * 1.6)
            mesh.quad(p(pushed[k], top.y), p(pushed[k], low.y), p(pushed[n], low.y), p(pushed[n], top.y), colour)
            mesh.quad(p(pushed[k], low.y), p(ring[k], low.x), p(ring[n], low.x), p(pushed[n], low.y), colour * 0.5)
        }
    }

    // MARK: Shapes

    /// A flat face pushed out by `d`, the far one drawn in by `inset`.
    private static func prism(_ mesh: inout Race3DMesh, _ ring: [SIMD3<Float>], by d: SIMD3<Float>, inset: Float = 1, _ colour: SIMD3<Float>) {
        let c = ring.reduce(.zero, +) / Float(ring.count)
        let far = ring.map { c + ($0 - c) * inset + d }
        for k in ring.indices {
            let n = (k + 1) % ring.count
            mesh.quad(ring[k], ring[n], far[n], far[k], colour)
            mesh.quad(c + d, far[k], far[n], c + d, colour)
            mesh.quad(c, ring[n], ring[k], c, colour)
        }
    }

    /// A level slab from its plan, `z` its underside.
    private static func flat(_ mesh: inout Race3DMesh, _ plan: [(Float, Float)], z: Float, thick: Float, _ colour: SIMD3<Float>) {
        prism(&mesh, plan.map { SIMD3($0.0, $0.1, z) }, by: SIMD3(0, 0, thick), colour)
    }

    /// An upright blade from its side view, (y, z).
    private static func fin(_ mesh: inout Race3DMesh, x: Float, thick: Float, _ side: [(Float, Float)], _ colour: SIMD3<Float>) {
        prism(&mesh, side.map { SIMD3(x - thick / 2, $0.0, $0.1) }, by: SIMD3(thick, 0, 0), colour)
    }

    /// A round body along y: its radius at each station, nose first.
    private static func tube(_ mesh: inout Race3DMesh, _ stations: [(y: Float, r: Float)], at: SIMD3<Float> = .zero, _ colour: SIMD3<Float>) {
        guard let first = stations.first, let last = stations.last else { return }
        for k in 0 ..< 12 {
            let u = spoke(k, 12), v = spoke(k + 1, 12)
            func p(_ s: SIMD3<Float>, _ e: (y: Float, r: Float)) -> SIMD3<Float> { at + s * e.r + SIMD3(0, e.y, 0) }
            for (front, back) in zip(stations, stations.dropFirst()) {
                mesh.quad(p(u, back), p(v, back), p(v, front), p(u, front), colour)
            }
            let nose = at + SIMD3(0, first.y, 0), tail = at + SIMD3(0, last.y, 0)
            mesh.quad(nose, p(u, first), p(v, first), nose, colour)
            mesh.quad(tail, p(v, last), p(u, last), tail, colour * 0.5)
        }
    }

    /// A washer lying flat; `inner` 0 is a puck.
    private static func ring(_ mesh: inout Race3DMesh, at: SIMD3<Float>, inner: Float, outer: Float, thick: Float, _ colour: SIMD3<Float>) {
        let up = SIMD3<Float>(0, 0, thick / 2), steps = 20
        for k in 0 ..< steps {
            let s = spoke(k, steps), t = spoke(k + 1, steps)
            let u = SIMD3(s.x, s.z, 0), v = SIMD3(t.x, t.z, 0)
            mesh.quad(at + u * outer - up, at + v * outer - up, at + v * outer + up, at + u * outer + up, colour)
            mesh.quad(at + u * inner + up, at + u * outer + up, at + v * outer + up, at + v * inner + up, colour)
            mesh.quad(at + v * inner - up, at + v * outer - up, at + u * outer - up, at + u * inner - up, colour * 0.5)
            if inner > 0 { mesh.quad(at + v * inner - up, at + u * inner - up, at + u * inner + up, at + v * inner + up, colour) }
        }
    }
}

extension Race3DMesh {
    /// Another mesh, put in its place; a mirrored one has its faces turned
    /// back the right way round.
    mutating func add(_ other: Race3DMesh, _ place: Race3DHull.Place) {
        let first = UInt32(positions.count)
        positions += other.positions.map(place.point)
        colours += other.colours
        for t in stride(from: 0, to: other.indices.count, by: 3) {
            let a = first + other.indices[t], b = first + other.indices[t + 1], c = first + other.indices[t + 2]
            indices += place.side < 0 ? [a, c, b] : [a, b, c]
        }
    }
}
