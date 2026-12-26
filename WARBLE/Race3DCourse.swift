import Foundation
import SceneKit
import UIKit
import WARBLECore
import simd

/// The colours the 3D course is laid in, read off the main actor's palette
/// once so the course itself can be built off the main thread.
struct Race3DInks: Sendable {
    var road, slope, berm, inside, hill, bank, rails, kicker, teeth, jumps, island, mark, led: SIMD3<Float>
    var decks: [SIMD3<Float>]

    @MainActor
    init() {
        func rgb(_ colour: UIColor) -> SIMD3<Float> { Race3DMesh.rgb(colour) }
        road = rgb(FeatureInk.road); slope = rgb(FeatureInk.slope); berm = rgb(FeatureInk.berm)
        inside = rgb(FeatureInk.inside); hill = rgb(FeatureInk.hairpin); bank = rgb(FeatureInk.bank)
        rails = rgb(FeatureInk.rails); kicker = rgb(FeatureInk.kicker); teeth = rgb(FeatureInk.teeth)
        jumps = rgb(FeatureInk.jumps); island = rgb(FeatureInk.island)
        mark = rgb(FeatureInk.lifted(FeatureInk.slope, by: 0.45))
        led = rgb(FeatureInk.lifted(FeatureInk.berm, by: 0.3))
        decks = (1 ..< max(2, TrackGeometry.tierLimit)).map { rgb(TrackScene.deckColor(tier: $0)) }
    }
}

/// Triangles waiting to become one SceneKit geometry.
struct Race3DMesh {
    var positions: [SIMD3<Float>] = []
    var colours: [SIMD4<Float>] = []
    var indices: [UInt32] = []
    /// How far down a slope mark each vertex is, uphill 0 to downhill 1.
    var flow: [Float] = []

    var isEmpty: Bool { indices.isEmpty }

    mutating func quad(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>, _ d: SIMD3<Float>, _ colour: SIMD3<Float>) {
        quad(a, b, c, d, colour, colour)
    }

    /// `near` colours a and b, `far` colours c and d.
    mutating func quad(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>, _ d: SIMD3<Float>, _ near: SIMD3<Float>, _ far: SIMD3<Float>) {
        let n = UInt32(positions.count)
        positions += [a, b, c, d]
        colours += [SIMD4(near, 1), SIMD4(near, 1), SIMD4(far, 1), SIMD4(far, 1)]
        indices += [n, n + 1, n + 2, n, n + 2, n + 3]
    }

    enum Finish { case lit, flat, paint }

    /// `lit` shades each face alone, `flat` is unlit, `paint` is unlit and
    /// lies on the road: tested against depth but never written to it.
    func geometry(_ finish: Finish, normals given: [SIMD3<Float>]? = nil) -> SCNGeometry {
        let normals = given ?? Self.normals(positions, indices)
        var sources = [
            SCNGeometrySource(vertices: positions.map { SCNVector3($0.x, $0.y, $0.z) }),
            SCNGeometrySource(normals: normals.map { SCNVector3($0.x, $0.y, $0.z) }),
            SCNGeometrySource(
                data: colours.withUnsafeBufferPointer { Data(buffer: $0) }, semantic: .color, vectorCount: colours.count,
                usesFloatComponents: true, componentsPerVector: 4, bytesPerComponent: MemoryLayout<Float>.size,
                dataOffset: 0, dataStride: MemoryLayout<SIMD4<Float>>.stride
            ),
        ]
        if flow.count == positions.count, !flow.isEmpty {
            sources.append(SCNGeometrySource(textureCoordinates: flow.map { CGPoint(x: CGFloat($0), y: 0) }))
        }
        let geometry = SCNGeometry(sources: sources, elements: [SCNGeometryElement(indices: indices, primitiveType: .triangles)])
        let material = SCNMaterial()
        material.lightingModel = finish == .lit ? .lambert : .constant
        material.diffuse.contents = UIColor.white
        material.isDoubleSided = true
        if finish == .paint { material.writesToDepthBuffer = false }
        geometry.materials = [material]
        return geometry
    }

    static func normals(_ positions: [SIMD3<Float>], _ indices: [UInt32]) -> [SIMD3<Float>] {
        var normals = Array(repeating: SIMD3<Float>(repeating: 0), count: positions.count)
        for t in stride(from: 0, to: indices.count - 2, by: 3) {
            let a = Int(indices[t]), b = Int(indices[t + 1]), c = Int(indices[t + 2])
            let n = simd_cross(positions[b] - positions[a], positions[c] - positions[a])
            normals[a] += n; normals[b] += n; normals[c] += n
        }
        return normals.map { simd_length_squared($0) > 0 ? simd_normalize($0) : SIMD3(0, 0, 1) }
    }

    static func rgb(_ colour: UIColor) -> SIMD3<Float> {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        colour.getRed(&r, green: &g, blue: &b, alpha: &a)
        // SceneKit lights vertex colours as linear light; these are sRGB.
        func linear(_ v: CGFloat) -> Float { Float(pow(max(0, v), 2.2)) }
        return SIMD3(linear(r), linear(g), linear(b))
    }
}

/// The whole course as SceneKit nodes: the road and its rails in spans that
/// never mix two bridge levels, and every track feature standing on them
/// (Ian 2026-12-25, phase 2: "Draw every track feature in 3D"). Built once,
/// off the main thread, then handed over and never touched here again.
final class Race3DCourse: @unchecked Sendable {
    /// Road strips across the track, bunched toward the rails where berms are.
    static let columns = 16
    static let spanSize = 96
    /// The ground's dot grid lies this far under the lowest road, in scene units.
    static let groundDrop: Float = 20

    struct Span {
        var range: Range<Int>
        var tier: Int
        var node: SCNNode
    }

    let track: TrackGeometry
    let configuration: TrackConfiguration
    let surface: Race3DSurface
    let root = SCNNode()
    private(set) var spans: [Span] = []
    /// The lowest road anywhere, in scene units: the sky hangs below it, and
    /// a tall track's walls stand on the ground `groundDrop` under it.
    private(set) var floor: Float = 0

    private let radius: Double
    private let scale: Double
    private let inks: Race3DInks
    private var heights: [Double] = []
    /// Bumps, bunker teeth and jumps on each rail, as the 2D race marks them.
    private let masks: (bumps: [[Bool]], teeth: [[Bool]], jumps: [[Bool]])

    init(track: TrackGeometry, configuration: TrackConfiguration, scale: Double, inks: Race3DInks) {
        self.track = track
        self.configuration = configuration
        self.scale = scale
        self.inks = inks
        radius = configuration.shipRadius
        surface = Race3DSurface(track: track, configuration: configuration)
        masks = TrackScene.kickers(on: track)
        layRoad(sprint: configuration.sprintStraights && configuration.sprintSpeed > configuration.baseSpeed)
        layRails()
        layPaint()
        laySlopeMarks()
        layIslands()
        layWarps()
    }

    // MARK: Places

    private func wrap(_ i: Int) -> Int { (i % track.samples.count + track.samples.count) % track.samples.count }

    /// The road as meshed, not as computed: paint laid at the exact height
    /// sinks into the flat facets between two strips of a curved berm.
    private func meshHeight(_ i: Int, _ offset: Double) -> Double {
        let width = surface.left[i] + surface.right[i]
        let u = min(1, max(0, (offset + surface.right[i]) / max(width, 1e-9)))
        let at = acos(1 - 2 * u) / .pi * Double(Self.columns)
        let j = min(Self.columns - 1, max(0, Int(at)))
        func edge(_ j: Int) -> Double { 0.5 - 0.5 * cos(.pi * Double(j) / Double(Self.columns)) }
        let t = min(1, max(0, (u - edge(j)) / max(edge(j + 1) - edge(j), 1e-9)))
        let row = i * (Self.columns + 1)
        return heights[row + j] * (1 - t) + heights[row + j + 1] * t
    }

    /// A spot on the road, `lift` ship radii above it, in scene units.
    private func spot(_ i: Int, _ offset: Double, lift: Double = 0.05) -> SIMD3<Float> {
        let sample = track.samples[i]
        let p = sample.point + sample.normal * offset
        return SIMD3(Float(p.x * scale), Float(p.y * scale), Float((meshHeight(i, offset) + lift * radius) * scale))
    }

    /// The same for any point near sample `hint` on the map.
    private func spot(at point: SIMD2<Double>, near hint: Int, lift: Double = 0.05) -> SIMD3<Float> {
        var i = hint
        // Walk to the sample abreast of the point: marks are short.
        for _ in 0 ..< 40 {
            let run = simd_dot(point - track.samples[i].point, track.samples[i].tangent)
            if run > track.segmentLength[i] * 0.5 { i = wrap(i + 1) } else if run < -track.segmentLength[wrap(i - 1)] * 0.5 { i = wrap(i - 1) } else { break }
        }
        let offset = simd_dot(point - track.samples[i].point, track.samples[i].normal)
        // Between two samples the road runs straight from one to the next.
        let run = simd_dot(point - track.samples[i].point, track.samples[i].tangent)
        let other = wrap(run >= 0 ? i + 1 : i - 1)
        let length = track.segmentLength[run >= 0 ? i : other]
        let t = min(1, abs(run) / max(length, 1e-9))
        let h = meshHeight(i, offset) * (1 - t) + meshHeight(other, offset) * t
        return SIMD3(Float(point.x * scale), Float(point.y * scale), Float((h + lift * radius) * scale))
    }

    static func order(tier: Int, paint: Bool) -> Int { tier * 20 + (paint ? 10 : 0) }

    /// Hangs a mesh on the span it belongs to, so a faded deck takes its
    /// paint and rails with it.
    private func hang(_ mesh: Race3DMesh, _ finish: Race3DMesh.Finish, on span: Int, shadow: Bool = false, dress: (SCNMaterial) -> Void = { _ in }) {
        guard !mesh.isEmpty else { return }
        let geometry = mesh.geometry(finish)
        geometry.firstMaterial.map(dress)
        let node = SCNNode(geometry: geometry)
        node.castsShadow = shadow
        node.renderingOrder = Self.order(tier: spans[span].tier, paint: finish == .paint)
        spans[span].node.addChildNode(node)
    }

    private func span(of i: Int) -> Int { spans.firstIndex { $0.range.contains(i) } ?? 0 }

    // MARK: Road

    private func layRoad(sprint: Bool) {
        let count = track.samples.count, columns = Self.columns
        var positions: [SIMD3<Float>] = [], colours: [SIMD4<Float>] = []
        positions.reserveCapacity(count * (columns + 1))
        colours.reserveCapacity(count * (columns + 1))
        heights = Array(repeating: 0, count: count * (columns + 1))
        let green = SIMD3<Float>(0.05, 1, 0.42)
        for i in 0 ..< count {
            let sample = track.samples[i]
            let tier = track.tier(i)
            let deck = min(1, max(0, track.deck.indices.contains(i) ? track.deck[i] : 0))
            let tarmac = tier > 0 || deck > 0
                ? simd_mix(inks.road, inks.decks[min(max(1, tier), inks.decks.count) - 1], SIMD3(repeating: Float((0.05 + 0.03 * Double(tier)) * deck)))
                : inks.road
            let zone = track.sprintZone.indices.contains(i) ? track.sprintZone[i] * track.sprintZone[i] : 0
            let wash = sprint && zone > 0.55 ? Float(0.014 * min(1, (zone - 0.55) / 0.2)) : 0
            for j in 0 ... columns {
                // Even steps on a cosine bunch the strips at both rails.
                let u = 0.5 - 0.5 * cos(Double.pi * Double(j) / Double(columns))
                let offset = -surface.right[i] + (surface.left[i] + surface.right[i]) * u
                let h = surface.height(i, offset)
                heights[i * (columns + 1) + j] = h
                let p = sample.point + sample.normal * offset
                positions.append(SIMD3(Float(p.x * scale), Float(p.y * scale), Float(h * scale)))
                let f = surface.feature(i, offset)
                func mixed(_ c: SIMD3<Float>, _ ink: SIMD3<Float>, _ share: Double) -> SIMD3<Float> {
                    simd_mix(c, ink, SIMD3(repeating: Float(share)))
                }
                var c = tarmac
                c = mixed(c, inks.slope, 0.14 * f.slope)
                c = mixed(c, inks.berm, 0.6 * min(1, f.berm * 1.2))
                c = mixed(c, inks.hill, 0.75 * f.hill)
                c = mixed(c, inks.bank, 0.7 * f.bank)
                c = mixed(c, inks.inside, 0.45 * f.inside)
                c = mixed(c, inks.berm, 0.8 * f.spine)
                c = simd_mix(c, green, SIMD3(repeating: wash))
                // The road is dark tarmac; lift it so a lit face is not black.
                // Panel seams across and along the road: under a tilted camera
                // they bend with the surface, so its shape shows.
                let seam: Float = (i % 8 == 0 || (j % 4 == 0 && j != 0 && j != columns)) ? 1.5 : 1
                colours.append(SIMD4((c * 1.6 + 0.006) * seam, 1))
            }
        }
        floor = Float((heights.min() ?? 0) * scale)
        // Normals over the whole lap, so no seam shows between two spans.
        func at(_ i: Int, _ j: Int) -> SIMD3<Float> { positions[wrap(i) * (columns + 1) + j] }
        var normals: [SIMD3<Float>] = []
        normals.reserveCapacity(positions.count)
        for i in 0 ..< count {
            for j in 0 ... columns {
                let along = at(i + 1, j) - at(i - 1, j)
                let across = at(i, min(columns, j + 1)) - at(i, max(0, j - 1))
                let n = simd_cross(across, along)
                let up = n.z < 0 ? -n : n
                normals.append(simd_length_squared(up) > 1e-12 ? simd_normalize(up) : SIMD3(0, 0, 1))
            }
        }
        var start = 0
        for i in 1 ... count where i == count || i - start == Self.spanSize || track.tier(i) != track.tier(i - 1) {
            let range = start ..< i
            start = i
            var mesh = Race3DMesh()
            var lit: [SIMD3<Float>] = []
            for k in range.lowerBound ... range.upperBound {
                let row = wrap(k) * (columns + 1)
                mesh.positions += positions[row ... row + columns]
                mesh.colours += colours[row ... row + columns]
                lit += normals[row ... row + columns]
            }
            for k in 0 ..< UInt32(range.count) {
                let a = k * UInt32(columns + 1), b = a + UInt32(columns + 1)
                for j in 0 ..< UInt32(columns) { mesh.indices += [a + j, b + j, b + j + 1, a + j, b + j + 1, a + j + 1] }
            }
            let holder = SCNNode()
            let tier = track.tier(range.lowerBound)
            let road = SCNNode(geometry: mesh.geometry(.lit, normals: lit))
            road.renderingOrder = Self.order(tier: tier, paint: false)
            holder.addChildNode(road)
            root.addChildNode(holder)
            spans.append(Span(range: range, tier: tier, node: holder))
        }
    }

    // MARK: Rails

    /// A slab side, and a square rail standing on each edge. Where the rail
    /// is pressed into a kicker, a bunker tooth or a jump, it stands taller
    /// in that feature's colour: they throw sideways, off the rail, so the
    /// rail is the thing with the shape.
    private func layRails() {
        let count = track.samples.count
        let slab = Float(radius * 1.1 * scale), thick = 0.24 * radius
        let slate = SIMD3<Float>(0.03, 0.032, 0.048)
        for side in RailSide.allCases {
            let s = side.rawValue
            var tall = (0 ..< count).map { i in
                masks.teeth[s][i] ? 0.95 : masks.jumps[s][i] ? 0.75 : masks.bumps[s][i] ? 0.7 : 0.3
            }
            // Ease the step up over a few samples.
            for _ in 0 ..< 2 {
                let source = tall
                for i in 0 ..< count { tall[i] = (source[wrap(i - 1)] + source[i] + source[wrap(i + 1)]) / 3 }
            }
            func ink(_ i: Int) -> SIMD3<Float> {
                masks.teeth[s][i] ? inks.teeth : masks.jumps[s][i] ? inks.jumps : masks.bumps[s][i] ? inks.kicker : inks.rails
            }
            func section(_ i: Int) -> [SIMD3<Float>] {
                let half = side == .left ? surface.left[i] : -surface.right[i]
                let sample = track.samples[i]
                let out = sample.point + sample.normal * (half + side.sign * thick)
                let base = spot(i, half, lift: 0)
                let outer = SIMD3(Float(out.x * scale), Float(out.y * scale), base.z)
                let up = SIMD3<Float>(0, 0, Float(tall[i] * radius * scale))
                return [base, base + up, outer + up, outer, outer - SIMD3(0, 0, slab), base - SIMD3(0, 0, slab)]
            }
            for index in spans.indices {
                var mesh = Race3DMesh()
                var a = section(spans[index].range.lowerBound)
                for k in spans[index].range {
                    let b = section(wrap(k + 1))
                    let c = ink(k)
                    mesh.quad(a[0], b[0], b[1], a[1], c * 0.85)
                    mesh.quad(a[1], b[1], b[2], a[2], c * 1.3)
                    mesh.quad(a[2], b[2], b[3], a[3], c * 0.85)
                    mesh.quad(a[3], b[3], b[4], a[4], slate)
                    a = b
                }
                hang(mesh, .lit, on: index, shadow: true)
            }
            if surface.isTall { layWall(side, thick: thick, slab: slab) }
        }
        if surface.isTall { layAbutments(thick: thick, slab: slab) }
        // The underside of a deck, seen from the road that dips beneath it.
        for index in spans.indices where spans[index].tier > 0 {
            var mesh = Race3DMesh()
            for k in spans[index].range {
                let n = wrap(k + 1)
                // In strips that follow the road: one flat sheet from rail to
                // rail came up through the middle of a banked deck.
                for j in 0 ..< 8 {
                    func at(_ m: Int, _ j: Int) -> SIMD3<Float> {
                        spot(m, -surface.right[m] + (surface.left[m] + surface.right[m]) * Double(j) / 8, lift: -1.1)
                    }
                    mesh.quad(at(k, j), at(n, j), at(n, j + 1), at(k, j + 1), slate)
                }
            }
            hang(mesh, .lit, on: index)
        }
    }

    /// A tall track's side, from the road down to the ground, so how high the
    /// road is can be seen. Courses of equal height run level all round the
    /// lap: a slope cuts down through them. Bridges stay open underneath.
    private func layWall(_ side: RailSide, thick: Double, slab: Float) {
        func top(_ i: Int) -> SIMD3<Float> { wallTop(i, side == .left ? surface.left[i] : -surface.right[i], out: side.sign * thick, slab: slab) }
        for index in spans.indices where spans[index].tier == 0 {
            var mesh = Race3DMesh()
            var a = top(spans[index].range.lowerBound)
            for k in spans[index].range {
                let b = top(wrap(k + 1))
                stack(&mesh, a, b, facing: track.samples[k].normal * side.sign)
                a = b
            }
            hang(mesh, .flat, on: index)
        }
    }

    /// Where a walled road becomes a bridge, the wall turns across under it.
    private func layAbutments(thick: Double, slab: Float) {
        for index in spans.indices where spans[index].tier == 0 {
            let range = spans[index].range
            var mesh = Race3DMesh()
            for (i, beyond, way) in [(range.lowerBound, range.lowerBound - 1, -1.0), (wrap(range.upperBound), range.upperBound, 1.0)]
            where track.tier(wrap(beyond)) > 0 {
                let low = -surface.right[i] - thick, high = surface.left[i] + thick
                func top(_ j: Int) -> SIMD3<Float> { wallTop(i, low + (high - low) * Double(j) / 8, out: 0, slab: slab) }
                for j in 0 ..< 8 { stack(&mesh, top(j), top(j + 1), facing: track.samples[i].tangent * way) }
            }
            hang(mesh, .flat, on: index)
        }
    }

    /// The top of a wall under the road's underside, `out` past `offset`.
    private func wallTop(_ i: Int, _ offset: Double, out: Double, slab: Float) -> SIMD3<Float> {
        let p = track.samples[i].point + track.samples[i].normal * (offset + out)
        return SIMD3(Float(p.x * scale), Float(p.y * scale), spot(i, offset, lift: 0).z - slab)
    }

    /// Courses of stone from the ground up to the edge a...b.
    private func stack(_ mesh: inout Race3DMesh, _ a: SIMD3<Float>, _ b: SIMD3<Float>, facing: SIMD2<Double>) {
        let ground = floor - Self.groundDrop, course = Float(2.5 * radius * scale)
        // Shaded here, not by the sun: it comes from up the screen and leaves
        // every wall the camera can see black.
        let light = Float(0.75 + 0.25 * simd_dot(facing, simd_normalize(SIMD2(-0.8, -0.6))))
        let stone = SIMD3<Float>(0.075, 0.1, 0.17) * light
        func at(_ p: SIMD3<Float>, _ z: Float) -> SIMD3<Float> { SIMD3(p.x, p.y, min(p.z, z)) }
        var low = ground
        while low < max(a.z, b.z) {
            let next = low + course
            let c = stone * (0.35 + 0.65 * min(1, (next - ground) / (course * 6)))
            mesh.quad(at(a, low), at(b, low), at(b, next), at(a, next), c * 0.55, c * 1.25)
            low = next
        }
    }

    // MARK: Paint

    private func layPaint() {
        let white = SIMD3<Float>(repeating: 0.8), red = SIMD3<Float>(0.9, 0.08, 0.06)
        let dash = SIMD3<Float>(0.03, 0.13, 0.17)
        let unlit = inks.led * 0.32
        for index in spans.indices {
            var mesh = Race3DMesh()
            for i in spans[index].range {
                let n = wrap(i + 1)
                func strip(_ from: Double, _ to: Double, next a: Double, _ b: Double, _ colour: SIMD3<Float>) {
                    mesh.quad(spot(i, from), spot(i, to), spot(n, b), spot(n, a), colour)
                }
                // The centre dashes.
                if (i / 6).isMultiple(of: 2) {
                    let half = radius * 0.09
                    strip(-half, half, next: -half, half, dash)
                }
                for side in RailSide.allCases {
                    func edge(_ m: Int, _ inset: Double) -> Double {
                        side == .left ? surface.left[m] - inset : -surface.right[m] + inset
                    }
                    // Kerbs on the inside of the tight stuff only.
                    if track.curvature[i] * side.sign > 1.3, track.berm(side, at: i) < 0.05 {
                        let wide = radius * 0.45
                        strip(edge(i, 0), edge(i, wide), next: edge(n, 0), edge(n, wide), (i / 4).isMultiple(of: 2) ? red : white)
                    }
                    // Ticks off a jump, leaning the way it throws.
                    if masks.jumps[side.rawValue][i], i.isMultiple(of: 3) {
                        let lean = track.jumpZone(side, at: i).lean ?? 0
                        let sample = track.samples[i]
                        let foot = sample.point + sample.normal * edge(i, 0)
                        let tip = foot + sample.tangent * (0.03 * lean) - sample.normal * (side.sign * 0.075)
                        let across = sample.tangent * (radius * 0.08)
                        mesh.quad(spot(at: foot - across, near: i), spot(at: foot + across, near: i),
                                  spot(at: tip + across, near: i), spot(at: tip - across, near: i), inks.jumps)
                    }
                }
            }
            // A berm's lights, off: a ship riding it lights them (`LEDs`).
            for i in spans[index].range where Self.beat(track, i, every: TrackScene.ledDotSpacing) {
                for side in RailSide.allCases where track.berm(side, at: i) > 0.05 {
                    addDot(to: &mesh, i, side, unlit)
                }
            }
            hang(mesh, .paint, on: index)
        }
        // The chequered line.
        var line = Race3DMesh()
        let square = 0.024
        let left = surface.left[0], right = surface.right[0]
        let columns = max(1, Int(((left + right) / square).rounded()))
        for column in 0 ..< columns {
            let a = -right + (left + right) * Double(column) / Double(columns), b = -right + (left + right) * Double(column + 1) / Double(columns)
            for row in 0 ..< 3 {
                let back = Double(row) * square - square * 1.5
                func corner(_ across: Double, _ along: Double) -> SIMD3<Float> {
                    spot(at: track.samples[0].point + track.samples[0].normal * across + track.samples[0].tangent * along, near: 0, lift: 0.08)
                }
                line.quad(corner(a, back), corner(b, back), corner(b, back + square), corner(a, back + square),
                          (column + row).isMultiple(of: 2) ? SIMD3(repeating: 0.9) : SIMD3(repeating: 0.01))
            }
        }
        hang(line, .paint, on: span(of: 0))
    }

    /// Whether the lap crosses a multiple of `every` at this sample.
    private static func beat(_ track: TrackGeometry, _ i: Int, every: Double) -> Bool {
        guard i > 0 else { return true }
        return Int(track.samples[i].arcLength / every) != Int(track.samples[i - 1].arcLength / every)
    }

    private func addDot(to mesh: inout Race3DMesh, _ i: Int, _ side: RailSide, _ colour: SIMD3<Float>, size: Double = 1, lift: Double = 0.07) {
        let half = track.halfWidth(side, index: i)
        let offset = side.sign * (half - 0.4 * half * track.berm(side, at: i) * TrackScene.ledDotDepth)
        let r = TrackScene.ledDotRadius * 1.3 * size
        let sample = track.samples[i]
        let c = sample.point + sample.normal * offset
        func p(_ x: Double, _ y: Double) -> SIMD3<Float> {
            spot(at: c + sample.tangent * (x * r) + sample.normal * (y * r), near: i, lift: lift)
        }
        mesh.quad(p(-1, 0), p(0, -1), p(1, 0), p(0, 1), colour)
    }

    // MARK: Slope marks

    /// The same marks the 2D race lays: rows across every slope and pad,
    /// each turned the way it pulls, one to three chevrons by how hard.
    /// Here they lie on the tilted road itself.
    private func laySlopeMarks() {
        let spacing = TrackScene.slopeMarkSpacing
        for index in spans.indices {
            var mesh = Race3DMesh()
            for i in spans[index].range where Self.beat(track, i, every: spacing) {
                func row(from right: Double, to left: Double, pointing direction: SIMD2<Double>, felt: Double) {
                    let road = left - right
                    let columns = max(1, Int(road / spacing))
                    for column in 0 ..< columns {
                        let offset = right + road * (Double(column) + 0.5) / Double(columns)
                        let centre = track.samples[i].point + track.samples[i].normal * offset
                        mark(into: &mesh, near: i, at: centre, pointing: direction, felt: felt, length: min(spacing * 0.75, road * 0.6))
                    }
                }
                let pull = track.slopeVector(at: i), felt = simd_length(pull)
                if felt > TrackScene.slopeMarkFloor {
                    row(from: -surface.right[i], to: surface.left[i], pointing: pull / felt, felt: felt)
                }
                for pad in track.pads.indices where !track.isWarp(pad) && track.pads[pad].weights[i] > 0.5 {
                    let field = track.pads[pad]
                    row(from: track.offset(across: max(-1, field.across - field.half), at: i),
                        to: track.offset(across: min(1, field.across + field.half), at: i),
                        pointing: track.padDirection(pad, at: i), felt: field.depth)
                }
            }
            hang(mesh, .paint, on: index) { material in
                // A light that runs downhill, off the frame clock alone.
                material.shaderModifiers = [.surface: """
                float head = fract(scn_frame.time / \(TrackScene.flowPeriod));
                float behind = fract(head - _surface.diffuseTexcoord.x);
                _surface.diffuse.rgb *= 0.6 + 0.5 * (1.0 - smoothstep(0.0, 0.4, behind));
                """]
            }
        }
    }

    private func mark(into mesh: inout Race3DMesh, near i: Int, at centre: SIMD2<Double>, pointing direction: SIMD2<Double>, felt: Double, length: Double) {
        let level = TrackScene.slopeMarkLevel(felt)
        let side = SIMD2(-direction.y, direction.x)
        // The 2D mark is a 128 x 64 image `length` wide.
        let unit = length / 128
        let colour = inks.mark * [Float(0.7), 0.85, 1][level - 1]
        for k in 0 ..< level {
            let tip = (Double(k) - Double(level - 1) / 2) * 30 + 11
            for way in [1.0, -1.0] {
                // Each arm in two pieces, so it follows a curved surface.
                for piece in 0 ..< 2 {
                    let a = Double(piece) / 2, b = Double(piece + 1) / 2
                    func p(_ t: Double, _ thick: Double) -> SIMD3<Float> {
                        let along = (tip - 22 * t + thick) * unit
                        return spot(at: centre + direction * along + side * (way * 22 * t * unit), near: i, lift: 0.06)
                    }
                    mesh.quad(p(a, 5), p(a, -6), p(b, -6), p(b, 5), colour)
                    func u(_ t: Double) -> Float { Float(min(1, max(0, (tip - 22 * t + 64) / 128))) }
                    mesh.flow += [u(a), u(a), u(b), u(b)]
                }
            }
        }
    }

    // MARK: Islands

    /// A solid block: its real footprint stood up, with a bevelled top.
    private func layIslands() {
        for block in track.blocks where !block.spine.isEmpty {
            var mesh = Race3DMesh()
            let spine = block.spine
            func tangent(_ k: Int) -> SIMD2<Double> {
                let a = spine[max(0, k - 1)], b = spine[min(spine.count - 1, k + 1)]
                let d = b - a
                return simd_length(d) > 1e-9 ? simd_normalize(d) : track.samples[block.sampleIndex].tangent
            }
            // The outline: up one side, round the end, back down the other.
            func ring(_ reach: Double) -> [SIMD2<Double>] {
                var out: [SIMD2<Double>] = []
                func cap(_ centre: SIMD2<Double>, _ facing: SIMD2<Double>) {
                    let side = SIMD2(facing.y, -facing.x)
                    for step in 0 ... 8 {
                        let angle = Double.pi * Double(step) / 8
                        out.append(centre + side * (cos(angle) * reach) + facing * (sin(angle) * reach))
                    }
                }
                for k in spine.indices.dropFirst().dropLast() { let t = tangent(k); out.append(spine[k] + SIMD2(t.y, -t.x) * reach) }
                cap(spine[spine.count - 1], tangent(spine.count - 1))
                for k in spine.indices.dropFirst().dropLast().reversed() { let t = tangent(k); out.append(spine[k] - SIMD2(t.y, -t.x) * reach) }
                cap(spine[0], -tangent(0))
                return out
            }
            let outer = ring(block.radius), inner = ring(max(block.radius * 0.35, block.radius - radius * 0.4))
            let top = spine.map { spot(at: $0, near: block.sampleIndex, lift: 0).z }.max() ?? 0
            let shoulder = top + Float(0.95 * radius * scale), crown = top + Float(1.3 * radius * scale)
            func p(_ q: SIMD2<Double>, _ z: Float) -> SIMD3<Float> { SIMD3(Float(q.x * scale), Float(q.y * scale), z) }
            let middle = spine[spine.count / 2]
            for k in outer.indices {
                let n = (k + 1) % outer.count
                let a = spot(at: outer[k], near: block.sampleIndex, lift: -0.3), b = spot(at: outer[n], near: block.sampleIndex, lift: -0.3)
                mesh.quad(a, b, p(outer[n], shoulder), p(outer[k], shoulder), inks.island * 1.5 + 0.01)
                mesh.quad(p(outer[k], shoulder), p(outer[n], shoulder), p(inner[n], crown), p(inner[k], crown), inks.rails * 1.1)
            }
            // The top: each spot on the inner ring to the nearest spine point.
            for k in inner.indices {
                let n = (k + 1) % inner.count
                func near(_ q: SIMD2<Double>) -> SIMD2<Double> { spine.min { simd_distance_squared($0, q) < simd_distance_squared($1, q) } ?? middle }
                mesh.quad(p(inner[k], crown), p(inner[n], crown), p(near(inner[n]), crown), p(near(inner[k]), crown), inks.island * 2 + 0.015)
            }
            hang(mesh, .lit, on: span(of: block.sampleIndex), shadow: true)
        }
    }

    // MARK: Time warps

    /// A violet pocket lying on the road (it holds a ship back but never
    /// pulls it, so it has no dip), rings closing in on its heart, and an
    /// hourglass turning over above it.
    private func layWarps() {
        for pad in track.pads.indices where track.isWarp(pad) {
            let field = track.pads[pad]
            let run = track.samples.indices.filter { field.weights[$0] > 0.5 }
            let outline = track.padOutline(pad)
            guard run.count > 1, outline.count > 2 else { continue }
            let index = span(of: field.centre)
            let strength = Float(field.warp)
            let violet = Race3DMesh.rgb(UIColor(red: 0.50, green: 0.24, blue: 0.95, alpha: 1))
            let rim = Race3DMesh.rgb(UIColor(red: 0.45, green: 0.95, blue: 1.0, alpha: 1))
            func at(_ i: Int, _ q: Double) -> Double { track.offset(across: max(-1, min(1, field.across + field.half * q)), at: i) }
            var patch = Race3DMesh()
            for i in run where field.weights[wrap(i + 1)] > 0.5 {
                let n = wrap(i + 1)
                for k in 0 ..< 6 {
                    let a = Double(k) / 3 - 1, b = Double(k + 1) / 3 - 1
                    patch.quad(spot(i, at(i, a)), spot(i, at(i, b)), spot(n, at(n, b)), spot(n, at(n, a)), violet)
                }
            }
            hang(patch, .paint, on: index) { $0.transparency = CGFloat(0.4 + 0.25 * strength) }

            let centre = outline.reduce(SIMD2<Double>(0, 0), +) / Double(outline.count)
            let heart = spot(at: centre, near: field.centre, lift: 0.1)
            func hoop(_ thick: Double, _ colour: SIMD3<Float>) -> Race3DMesh {
                var mesh = Race3DMesh()
                for k in outline.indices {
                    let n = (k + 1) % outline.count
                    func inward(_ q: SIMD2<Double>) -> SIMD2<Double> {
                        let d = centre - q, length = simd_length(d)
                        return length > 1e-9 ? q + d / length * min(length, thick) : q
                    }
                    mesh.quad(spot(at: outline[k], near: field.centre, lift: 0.1) - heart, spot(at: outline[n], near: field.centre, lift: 0.1) - heart,
                              spot(at: inward(outline[n]), near: field.centre, lift: 0.1) - heart, spot(at: inward(outline[k]), near: field.centre, lift: 0.1) - heart, colour)
                }
                return mesh
            }
            let pocket = SCNNode()
            pocket.simdPosition = heart
            spans[index].node.addChildNode(pocket)
            let order = Self.order(tier: spans[index].tier, paint: true) + 1
            let edge = SCNNode(geometry: hoop(radius * 0.22, rim).geometry(.paint))
            edge.renderingOrder = order
            edge.castsShadow = false
            pocket.addChildNode(edge)
            let period = 2.4 - 0.9 * Double(strength)
            for number in 0 ..< 3 {
                let ring = SCNNode(geometry: hoop(radius * 0.18, rim).geometry(.paint))
                ring.renderingOrder = order
                ring.castsShadow = false
                ring.opacity = 0
                pocket.addChildNode(ring)
                let cycle = SCNAction.sequence([
                    .group([.scale(to: 1, duration: 0), .fadeOpacity(to: 0, duration: 0)]),
                    .group([
                        .scale(to: 0.12, duration: period),
                        .sequence([.fadeOpacity(to: 0.8, duration: period * 0.3), .fadeOpacity(to: 0, duration: period * 0.7)]),
                    ]),
                ])
                ring.runAction(.sequence([.wait(duration: period * Double(number) / 3), .repeatForever(cycle)]))
            }
            let size = CGFloat(radius * 0.75 * scale)
            let glass = SCNNode()
            for way in [Float(1), -1] {
                let cone = SCNCone(topRadius: 0, bottomRadius: size * 0.7, height: size)
                cone.radialSegmentCount = 16
                cone.firstMaterial?.lightingModel = .lambert
                cone.firstMaterial?.diffuse.contents = UIColor(red: 0.8, green: 0.75, blue: 1, alpha: 1)
                cone.firstMaterial?.emission.contents = UIColor(red: 0.3, green: 0.2, blue: 0.5, alpha: 1)
                let half = SCNNode(geometry: cone)
                // Points meet in the middle.
                half.simdPosition = SIMD3(0, way * Float(size) / 2, 0)
                if way > 0 { half.eulerAngles.x = .pi }
                glass.addChildNode(half)
            }
            glass.simdPosition = SIMD3(0, 0, Float(radius * 2.2 * scale))
            pocket.addChildNode(glass)
            glass.runAction(.repeatForever(.sequence([
                .wait(duration: 1.4),
                .rotateBy(x: 0, y: 0, z: .pi, duration: 0.5),
            ])))
        }
    }

    // MARK: Lights under the ships

    /// The cells alight under and behind the ships, read off the 2D scene's
    /// field (it also fires the haptics, so there is only ever one).
    func lights(_ field: LEDField, offsets: [Double], lanes: [Int], colours: [SIMD3<Float>]) -> Race3DMesh {
        var mesh = Race3DMesh()
        let count = track.samples.count
        guard field.count == count, offsets.count == count, lanes.count == count else { return mesh }
        for kind in TrackScene.LED.allCases {
            for i in field.drawnSegments(kind.rawValue) {
                let level = field.segmentLevel(kind.rawValue, i)
                let n = wrap(i + 1)
                let colour = colours[kind.rawValue] * (0.35 + 0.9 * level)
                switch kind {
                case .bermLeft, .bermRight:
                    let side: RailSide = kind == .bermLeft ? .left : .right
                    guard track.berm(side, at: i) > 0.05, Self.beat(track, i, every: TrackScene.ledDotSpacing) else { continue }
                    addDot(to: &mesh, i, side, colour, size: 1.25, lift: 0.1)
                case .slope:
                    guard simd_length(track.slopeVector(at: i)) > 0.05 else { continue }
                    let half = radius * 0.16
                    mesh.quad(spot(i, offsets[i] - half, lift: 0.08), spot(i, offsets[i] + half, lift: 0.08),
                              spot(n, offsets[i] + half, lift: 0.08), spot(n, offsets[i] - half, lift: 0.08), colour * 0.7)
                case .centre:
                    guard track.insideLanes.indices.contains(lanes[i]) else { continue }
                    let lane = track.insideLanes[lanes[i]]
                    guard lane.strength[i] > 0.05, lane.strength[n] > 0.05 else { continue }
                    for sign in [-1.0, 1.0] {
                        func edge(_ m: Int, _ share: Double) -> SIMD3<Float> { spot(m, lane.offset[m] + sign * share * 0.032 * lane.strength[m], lift: 0.1) }
                        mesh.quad(edge(i, 1), edge(n, 1), edge(n, 0.5), edge(i, 0.5), colour)
                    }
                case .spine:
                    guard track.spineFace[i] > 0.03, track.spineFace[n] > 0.03 else { continue }
                    for sign in [-1.0, 1.0] {
                        func edge(_ m: Int, _ share: Double) -> SIMD3<Float> {
                            spot(m, track.spineOffset[m] + sign * share * max(track.spineReach[m], track.spineGrind[m]), lift: 0.1)
                        }
                        mesh.quad(edge(i, 0.74), edge(n, 0.74), edge(n, 0.5), edge(i, 0.5), colour)
                    }
                }
            }
        }
        return mesh
    }

    // MARK: Bridges over the pilot

    /// Which stretches of road stand between the camera and a ship: a deck over
    /// it, or on a tall track any other part of the lap that is much higher. The camera looks up
    /// the screen by `tilt`, so what hides a ship is not right over it but
    /// down the screen by how much higher it is.
    func covering(_ position: SIMD2<Double>, at sample: Int, tilt: Double) -> Set<Int> {
        var hit: Set<Int> = []
        let height = surface.base[sample], tier = track.tier(sample)
        for index in spans.indices where spans[index].tier > tier || surface.isTall {
            for i in stride(from: spans[index].range.lowerBound, to: spans[index].range.upperBound, by: 4) {
                let rise = surface.base[i] - height
                guard rise > radius else { continue }
                // Never the slope the pilot is on.
                if spans[index].tier <= tier {
                    let apart = abs(track.samples[i].arcLength - track.samples[sample].arcLength)
                    guard min(apart, track.totalLength - apart) > radius * 24 else { continue }
                }
                let gap = position + SIMD2(0, -tan(tilt) * rise) - track.samples[i].point
                guard abs(simd_dot(gap, track.samples[i].tangent)) < radius * 3 else { continue }
                let offset = simd_dot(gap, track.samples[i].normal)
                if offset < surface.left[i] + radius * 2, offset > -surface.right[i] - radius * 2 { hit.insert(index); break }
            }
        }
        return hit
    }
}
