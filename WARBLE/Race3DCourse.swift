import Foundation
import SceneKit
import UIKit
import WARBLECore
import simd

/// The colours the 3D course is laid in, read off the main actor's palette
/// once so the course itself can be built off the main thread.
struct Race3DInks: Sendable {
    var road, slope, berm, inside, hill, bank, rails, kicker, teeth, jumps, island, led: SIMD3<Float>
    var decks: [SIMD3<Float>]

    @MainActor
    init() {
        func rgb(_ colour: UIColor) -> SIMD3<Float> { Race3DMesh.rgb(colour) }
        road = rgb(FeatureInk.road); slope = rgb(FeatureInk.slope); berm = rgb(FeatureInk.berm)
        inside = rgb(FeatureInk.inside); hill = rgb(FeatureInk.hairpin); bank = rgb(FeatureInk.bank)
        rails = rgb(FeatureInk.rails); kicker = rgb(FeatureInk.kicker); teeth = rgb(FeatureInk.teeth)
        jumps = rgb(FeatureInk.jumps); island = rgb(FeatureInk.island)
        led = rgb(FeatureInk.lifted(FeatureInk.berm, by: 0.3))
        decks = (1 ..< max(2, TrackGeometry.tierLimit)).map { rgb(TrackScene.deckColor(tier: $0)) }
    }
}

/// Triangles waiting to become one SceneKit geometry.
struct Race3DMesh {
    var positions: [SIMD3<Float>] = []
    var colours: [SIMD4<Float>] = []
    var indices: [UInt32] = []
    /// Only the mist sheet has these: along the lap and across the sheet.
    var texcoords: [SIMD2<Float>] = []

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
        if texcoords.count == positions.count {
            sources.append(SCNGeometrySource(textureCoordinates: texcoords.map { CGPoint(x: CGFloat($0.x), y: CGFloat($0.y)) }))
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
    static let columns = 24
    /// Whatever can be ground: a berm's lip rail and a spine's bar (Ian
    /// 2026-12-26: "make the rails that mint green"). hsl 155, 65%, 50%.
    static let grind = SIMD3<Float>(0.021, 0.648, 0.332)
    /// The warning on a lip rail's last stretch, off the crash sheet: how
    /// strong, and how many ship radii long.
    static let warning = (glow: 0.8, length: 4.0)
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
    /// How wide, deep and tall the whole lap is, in world units.
    private(set) var extent = SIMD3<Double>.zero
    private(set) var spans: [Span] = []
    /// The lowest road anywhere, in scene units: the sky hangs below it, and
    /// a tall track's walls stand on the ground `groundDrop` under it.
    private(set) var floor: Float = 0

    /// Road 2 of a fork's Y, laid like any road between its two Ys.
    private(set) var second: Race3DCourse?
    /// The samples this course lays: the whole lap, or road 2's stretch.
    private let stretch: Range<Int>

    private let radius: Double
    private let scale: Double
    private let inks: Race3DInks
    private var heights: [Double] = []
    /// What stands on each span, gathered into one mesh a span.
    private var solids: [Race3DMesh] = []
    /// Bumps, bunker teeth and jumps on each rail, as the 2D race marks them.
    private let masks: (bumps: [[Bool]], teeth: [[Bool]], jumps: [[Bool]])

    convenience init(track: TrackGeometry, configuration: TrackConfiguration, scale: Double, inks: Race3DInks) {
        self.init(surface: Race3DSurface(track: track, configuration: configuration), stretch: nil, floor: nil, configuration: configuration, scale: scale, inks: inks)
        guard let fork = track.forks.first, let road = surface.second.first else { return }
        let course = Race3DCourse(surface: road, stretch: fork.first ..< min(road.track.samples.count, fork.first + fork.samples.count - 1), floor: floor,
                                  configuration: configuration, scale: scale, inks: inks)
        second = course
        root.addChildNode(course.root)
    }

    private init(surface: Race3DSurface, stretch: Range<Int>?, floor ground: Float?, configuration: TrackConfiguration, scale: Double, inks: Race3DInks) {
        let track = surface.track
        self.surface = surface
        self.stretch = stretch ?? 0 ..< track.samples.count
        self.track = track
        self.configuration = configuration
        self.scale = scale
        self.inks = inks
        radius = configuration.shipRadius
        masks = TrackScene.kickers(on: track)
        layRoad(sprint: configuration.sprintStraights && configuration.sprintSpeed > configuration.baseSpeed)
        if let ground { floor = ground }
        layRails()
        layForks()
        layMist()
        layPools()
        layPaint()
        solids = Array(repeating: Race3DMesh(), count: spans.count)
        layRidges()
        layDecks()
        laySlots()
        layRamps()
        layIslands()
        for index in spans.indices { hang(solids[index], .lit, on: index, shadow: true) }
        solids = []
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
        let p = sample.point + sample.normal * unfolded(i, offset)
        return SIMD3(Float(p.x * scale), Float(p.y * scale), Float((meshHeight(i, offset) + lift * radius) * scale))
    }

    /// Inside a bend tighter than the road is wide, lines drawn square to the
    /// road cross over each other and the corner comes out crumpled. Stop
    /// each one just short of the bend's own centre.
    private func unfolded(_ i: Int, _ offset: Double) -> Double {
        // Averaged along the road, so the stop is one even curve.
        let bend = (-5 ... 5).reduce(0.0) { $0 + track.curvature[wrap(i + $1)] } / 11
        return bend * offset > 0.85 ? 0.85 / bend : offset
    }

    /// The same for any point near sample `hint` on the map.
    private func spot(at point: SIMD2<Double>, near hint: Int, lift: Double = 0.05) -> SIMD3<Float> {
        var i = hint
        // Walk to the sample abreast of the point: marks are short.
        for _ in 0 ..< 400 {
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

    /// How bright and how tight the highlight on the arena's surfaces is.
    static let sheen = (light: 0.3, tight: CGFloat(0.45))

    /// The arena's skin (Ian 2026-12-28: "the road to be galaxy ... that's
    /// got a weird parallax within it", and "a thin layer on the track ...
    /// like just a blanket"). Whatever lies flat shows a galaxy that does not
    /// stay put on the road: each layer slides with the camera by its own
    /// share (`drift`: 0 is painted on the road, 1 is stuck to the screen),
    /// so the stars move inside the surface as the view travels. Over it, a
    /// thin blanket of mist fixed to the road and drifting slowly, and a
    /// fine grain. `unit` is one ship radius in scene units.
    /// Faint on purpose (Ian: "5 to 10% of that parallax in there somewhere.
    /// Just so it just kind of feels a little different").
    static let galaxy = (cloud: 0.05, stars: 0.22, blanket: 0.06)
    static func frost(unit: Double) -> String { """
    float skinHash(vec2 p) {
        vec3 q = fract(vec3(p.xyx) * 0.1031);
        q += dot(q, q.yzx + 33.33);
        return fract((q.x + q.y) * q.z);
    }
    float skinNoise(vec2 p) {
        vec2 i = floor(p), f = fract(p);
        f = f * f * f * (f * (f * 6.0 - 15.0) + 10.0);
        return mix(mix(skinHash(i), skinHash(i + vec2(1.0, 0.0)), f.x),
                   mix(skinHash(i + vec2(0.0, 1.0)), skinHash(i + vec2(1.0, 1.0)), f.x), f.y);
    }
    float skinCloud(vec2 p) {
        float sum = 0.0, weight = 0.5;
        for (int k = 0; k < 3; k++) {
            sum += weight * skinNoise(p);
            p = p * 2.03 + vec2(17.0, 9.0);
            weight *= 0.5;
        }
        return sum / 0.875;
    }
    float skinStars(vec2 p, float time) {
        vec2 cell = floor(p), f = fract(p);
        float pick = skinHash(cell);
        vec2 at = 0.2 + 0.6 * vec2(skinHash(cell + 3.1), skinHash(cell + 7.7));
        float size = 0.04 + 0.07 * skinHash(cell + 11.3);
        float twinkle = 0.65 + 0.35 * sin(time * 0.5 + pick * 40.0);
        return step(0.5, pick) * (1.0 - smoothstep(0.0, size, length(f - at))) * twinkle;
    }
    #pragma body
    vec3 skinAt = (scn_frame.inverseViewTransform * vec4(_surface.position, 1.0)).xyz / \(Float(unit));
    vec3 skinUp = (scn_frame.inverseViewTransform * vec4(_surface.normal, 0.0)).xyz;
    vec2 skinEye = (scn_frame.inverseViewTransform * vec4(0.0, 0.0, 0.0, 1.0)).xy / \(Float(unit));
    float skinTime = scn_frame.time;
    float skinFlat = smoothstep(0.45, 0.95, abs(skinUp.z));
    vec2 deep = skinAt.xy - skinEye * 0.1;
    vec2 shallow = skinAt.xy - skinEye * 0.04;
    float gas = skinCloud(deep * 0.05 + vec2(skinTime * 0.002, 0.0));
    float hue = skinCloud(deep * 0.09 + vec2(31.0, 12.0));
    vec3 nebula = mix(vec3(0.34, 0.06, 0.62), vec3(0.03, 0.34, 0.6), smoothstep(0.3, 0.7, hue));
    nebula = mix(nebula, vec3(0.75, 0.2, 0.45), smoothstep(0.6, 0.85, gas) * 0.5);
    vec3 cosmos = nebula * smoothstep(0.22, 0.75, gas) * \(Float(galaxy.cloud));
    cosmos += vec3(0.7, 0.8, 1.0) * skinStars(deep * 1.3, skinTime) * 0.4 * \(Float(galaxy.stars));
    cosmos += vec3(1.0, 0.95, 0.85) * skinStars(shallow * 0.55 + 57.0, skinTime) * 0.8 * \(Float(galaxy.stars));
    _surface.emission.rgb += cosmos * skinFlat;
    // One slow cloud, stretched so it lies in long wisps.
    float banks = skinCloud(vec2(skinAt.x * 0.16, skinAt.y * 0.055) + vec2(skinTime * 0.008, skinTime * 0.003));
    float blanket = smoothstep(0.25, 0.85, banks) * smoothstep(0.75, 0.98, abs(skinUp.z));
    _surface.emission.rgb += vec3(0.4, 0.47, 0.53) * (\(Float(galaxy.blanket)) * blanket);
    float grain = skinHash(floor(skinAt.xy * 9.0));
    _surface.diffuse.rgb *= 0.95 + 0.1 * grain;
    _surface.specular.rgb *= 0.7 + 0.6 * grain;
    """ }

    /// Dry ice (Ian 2026-12-28: "more like dry ice ... moving slowly, coming
    /// off the edge ... especially where the bumpers are supposed to be"). A
    /// sheet from a little way in on the road, over the edge and down the
    /// wall; this pours cloud across it, thick at the edge, thin either way.
    /// Sizes in ship radii: how far in it starts, how far out and down it
    /// falls, and how strong it is over a rail against over an open edge.
    static let mist = (inside: 3.0, out: 2.2, fall: 16.0, railed: 0.75, open: 1.0, glow: 0.2)
    static func spill(unit: Double) -> String { """
    float mistHash(vec2 p) {
        vec3 q = fract(vec3(p.xyx) * 0.1031);
        q += dot(q, q.yzx + 33.33);
        return fract((q.x + q.y) * q.z);
    }
    float mistNoise(vec2 p) {
        vec2 i = floor(p), f = fract(p);
        f = f * f * f * (f * (f * 6.0 - 15.0) + 10.0);
        return mix(mix(mistHash(i), mistHash(i + vec2(1.0, 0.0)), f.x),
                   mix(mistHash(i + vec2(0.0, 1.0)), mistHash(i + vec2(1.0, 1.0)), f.x), f.y);
    }
    float mistCloud(vec2 p) {
        float sum = 0.0, weight = 0.5;
        for (int k = 0; k < 3; k++) {
            sum += weight * mistNoise(p);
            p = p * 2.03 + vec2(17.0, 9.0);
            weight *= 0.5;
        }
        return sum / 0.875;
    }
    #pragma transparent
    #pragma body
    vec2 mistAt = _surface.diffuseTexcoord;
    float mistTime = scn_frame.time;
    float pour = mistAt.y * 1.5 - mistTime * 0.025;
    float banks = mistCloud(vec2(mistAt.x * 0.3 + mistTime * 0.006, pour * 1.5));
    float wisps = mistCloud(vec2(mistAt.x * 0.8 - mistTime * 0.01, pour * 2.4 + 4.0));
    float body = smoothstep(0.0, 0.4, mistAt.y) * pow(1.0 - smoothstep(0.42, 1.0, mistAt.y), 1.6);
    float cloud = banks * 0.7 + wisps * 0.3;
    float mist = smoothstep(0.5 - 0.42 * body, 1.0 - 0.3 * body, cloud) * body * _output.color.a;
    _output.color = vec4(vec3(0.4, 0.47, 0.53) * mist, mist);
    """ }

    /// A road over the pilot does not go to glass a whole piece at a time
    /// (Ian 2026-12-28: "I don't like how clean-cut I can see the pieces ...
    /// feather in and out"): it thins in a soft round window about the
    /// middle of the screen, where the pilot is, `reach` radii wide, down to
    /// `floor` at its middle. How far a span has faded in rides its
    /// materials' shininess, over `sheen.tight` (`cover`): a shader argument
    /// of our own (`#pragma arguments`) would not compile here, and a
    /// `uniform` reads 0.
    static let hole = (reach: 18.0, floor: 0.35)
    static func holeBody(unit: Double) -> String { """
    float holeGap = length(_surface.position.xy) / \(Float(hole.reach * unit));
    float holeEdge = smoothstep(0.25, 1.0, holeGap);
    _output.color *= mix(1.0, mix(\(Float(hole.floor)), 1.0, holeEdge * holeEdge * (3.0 - 2.0 * holeEdge)), holeCover);
    """ }
    static func fade(unit: Double, cover: Float) -> String { """
    #pragma body
    float holeCover = \(cover);
    \(holeBody(unit: unit))
    """ }
    /// How far a span has thinned is written into its shader's text, one of
    /// these steps (b220): on device neither a shader argument nor a value
    /// carried in the material's shininess reached the shader, and roads
    /// overhead stayed opaque. The node's own opacity carries half the fade
    /// (`coverOpacity`), which needs no shader at all.
    static let coverSteps: [Float] = [0, 0.34, 0.67, 1]
    static let coverOpacity: Float = 0.45
    static let mistName = "mist"

    static func order(tier: Int, paint: Bool) -> Int { tier * 20 + (paint ? 10 : 0) }

    /// Hangs a mesh on the span it belongs to, so a faded deck takes its
    /// paint and rails with it.
    private func hang(_ mesh: Race3DMesh, _ finish: Race3DMesh.Finish, on span: Int, shadow: Bool = false, order: Int? = nil, dress: (SCNMaterial) -> Void = { _ in }) {
        guard !mesh.isEmpty else { return }
        let geometry = mesh.geometry(finish)
        geometry.firstMaterial.map { skin($0, lit: finish == .lit) }
        geometry.firstMaterial.map(dress)
        let node = SCNNode(geometry: geometry)
        node.castsShadow = shadow
        node.renderingOrder = order ?? Self.order(tier: spans[span].tier, paint: finish == .paint)
        spans[span].node.addChildNode(node)
    }

    /// The arena's skin and the feathered fade, on every material of a span.
    private func skin(_ material: SCNMaterial, lit: Bool) {
        material.shininess = Self.sheen.tight
        guard lit else { return }
        // A little sheen, so the arena is not matt plastic (Ian 2026-12-28).
        material.lightingModel = .blinn
        material.specular.contents = UIColor(white: Self.sheen.light, alpha: 1)
        material.shaderModifiers = [.surface: Self.frost(unit: radius * scale)]
    }

    /// Fades a span's materials toward the window about the pilot: 0 whole, 1 thinned.
    /// The length every shader here measures in.
    var fadeUnit: Double { radius * scale }

    /// Sets how far a span's material has thinned: a step of `coverSteps`.
    static func cover(_ material: SCNMaterial, step: Int, unit: Double) {
        let share = coverSteps[min(coverSteps.count - 1, max(0, step))]
        var inks = material.shaderModifiers ?? [:]
        if material.name == mistName {
            inks[.fragment] = spill(unit: unit) + (share > 0 ? "\nfloat holeCover = \(share);\n" + holeBody(unit: unit) : "")
        } else {
            inks[.fragment] = share > 0 ? fade(unit: unit, cover: share) : nil
        }
        material.shaderModifiers = inks
    }

    private func span(of i: Int) -> Int { spans.firstIndex { $0.range.contains(i) } ?? 0 }

    /// Every span, road 2's after the lap's own.
    var allSpans: [Span] { spans + (second?.spans ?? []) }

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
            let tier = surface.level[i]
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
                let h = surface.road(i, offset)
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
                // Supercross mounds: warm amber takeoff face, bright lip/crest
                // line, and cool mint landing downside so rhythms read at a glance.
                let m = surface.moundFeature(i)
                if m.takeoff > 0 || m.landing > 0 || m.crest > 0 || m.plateau > 0 {
                    let sxTakeoff = SIMD3<Float>(0.95, 0.42, 0.08)
                    let sxLanding = SIMD3<Float>(0.08, 0.78, 0.56)
                    let sxDeck = SIMD3<Float>(0.22, 0.36, 0.48)
                    let sxCrest = SIMD3<Float>(1.0, 0.96, 0.85)
                    c = mixed(c, sxTakeoff, 0.55 * m.takeoff)
                    c = mixed(c, sxLanding, 0.50 * m.landing)
                    c = mixed(c, sxDeck, 0.35 * m.plateau)
                    c = mixed(c, sxCrest, 0.85 * m.crest)
                }
                // Panels up a banked face, so its climb can be read.
                c *= Self.panel(i, min(1, 2 * max(f.berm, f.hill, f.bank, m.takeoff * 0.6, m.landing * 0.6)))
                c = simd_mix(c, green, SIMD3(repeating: wash))
                // The road is dark tarmac; lift it so a lit face is not black.
                // Panel seams across and along the road: under a tilted camera
                // they bend with the surface, so its shape shows.
                let seam: Float = (i % 8 == 0 || (j % 6 == 0 && j != 0 && j != columns)) ? 1.5 : 1
                colours.append(SIMD4((c * 1.6 + 0.006) * seam, 1))
            }
        }
        floor = Float(min(heights.min() ?? 0, surface.second.first?.base.min() ?? .infinity) * scale)
        var low = track.samples[0].point, high = low
        for sample in track.samples + track.forks.flatMap(\.samples) { low = simd_min(low, sample.point); high = simd_max(high, sample.point) }
        extent = SIMD3(high - low, (heights.max() ?? 0) - (heights.min() ?? 0))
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
                let k = i * (columns + 1) + j
                colours[k] *= SIMD4(SIMD3(repeating: relief(normals[k], i)), 1)
            }
        }
        var start = stretch.lowerBound
        for i in start + 1 ... stretch.upperBound where i == stretch.upperBound || i - start == Self.spanSize || surface.level[i] != surface.level[i - 1] {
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
                let i = wrap(range.lowerBound + Int(k)), n = wrap(i + 1)
                let cuts = track.insideLanes.indices.filter { surface.slot($0, i).half > 0 || surface.slot($0, n).half > 0 }
                // Road 2 begins where road 1 ends: in a Y's throat they are one floor.
                let throat = stretch.count < count && (surface.beside[i] != nil || surface.beside[n] != nil)
                for j in 0 ..< UInt32(columns) {
                    if cuts.isEmpty, !throat { mesh.indices += [a + j, b + j, b + j + 1, a + j, b + j + 1, a + j + 1]; continue }
                    // The road is cut away over a slot, along its own edges.
                    func corner(_ v: UInt32, _ m: Int, _ t: Double, _ j: UInt32) -> Corner {
                        Corner(position: mesh.positions[Int(v)], colour: mesh.colours[Int(v)], normal: lit[Int(v)], along: t, offset: across(m, Int(j)))
                    }
                    var pieces = [[corner(a + j, i, 0, j), corner(b + j, n, 1, j), corner(b + j + 1, n, 1, j + 1), corner(a + j + 1, i, 0, j + 1)]]
                    if throat {
                        let lap = radius * 0.05
                        pieces = pieces.map { piece in
                            Self.clip(piece) { surface.outside(i, $0.offset) * (1 - $0.along) + surface.outside(n, $0.offset) * $0.along + lap }
                        }.filter { $0.count > 2 }
                    }
                    for lane in cuts {
                        let at = cutLine(lane, i, n)
                        pieces = pieces.flatMap { piece in
                            [Self.clip(piece) { at.low($0.along) - $0.offset }, Self.clip(piece) { $0.offset - at.high($0.along) }]
                        }.filter { $0.count > 2 }
                    }
                    for piece in pieces {
                        let first = UInt32(mesh.positions.count)
                        mesh.positions += piece.map(\.position)
                        mesh.colours += piece.map(\.colour)
                        lit += piece.map(\.normal)
                        for v in 1 ..< UInt32(piece.count - 1) { mesh.indices += [first, first + v, first + v + 1] }
                    }
                }
            }
            let holder = SCNNode()
            let tier = surface.level[range.lowerBound]
            let road = SCNNode(geometry: mesh.geometry(.lit, normals: lit))
            road.geometry?.firstMaterial.map { skin($0, lit: true) }
            road.renderingOrder = Self.order(tier: tier, paint: false)
            holder.addChildNode(road)
            root.addChildNode(holder)
            spans.append(Span(range: range, tier: tier, node: holder))
        }
    }

    /// Where strip edge `j` of the road runs at a sample.
    private func across(_ i: Int, _ j: Int) -> Double {
        -surface.right[i] + (surface.left[i] + surface.right[i]) * (0.5 - 0.5 * cos(Double.pi * Double(j) / Double(Self.columns)))
    }

    private struct Corner {
        var position: SIMD3<Float>, colour: SIMD4<Float>, normal: SIMD3<Float>
        /// 0...1 from one sample to the next, and how far across the road.
        var along: Double, offset: Double
    }

    /// The part of a flat piece of road where `inside` is not negative.
    private static func clip(_ piece: [Corner], _ inside: (Corner) -> Double) -> [Corner] {
        var out: [Corner] = []
        for k in piece.indices {
            let a = piece[k], b = piece[(k + 1) % piece.count], da = inside(a), db = inside(b)
            if da >= 0 { out.append(a) }
            guard (da >= 0) != (db >= 0) else { continue }
            let t = da / (da - db), f = Float(t)
            out.append(Corner(position: a.position + (b.position - a.position) * f, colour: a.colour + (b.colour - a.colour) * f,
                              normal: simd_normalize(a.normal + (b.normal - a.normal) * f), along: a.along + (b.along - a.along) * t,
                              offset: a.offset + (b.offset - a.offset) * t))
        }
        return out
    }

    /// The middle of a lane's slot. Past its ends the lane's own offset falls
    /// back to the centreline, so a slot closes where it last ran.
    private func slotMiddle(_ lane: Int, _ i: Int, beside other: Int) -> Double {
        track.insideLanes[lane].offset[surface.slot(lane, i).half > 0 ? i : other]
    }

    /// Both edges of a slot between two samples.
    private func cutLine(_ lane: Int, _ i: Int, _ n: Int) -> (low: (Double) -> Double, high: (Double) -> Double) {
        let a = slotMiddle(lane, i, beside: n), b = slotMiddle(lane, n, beside: i), p = surface.slot(lane, i).half, q = surface.slot(lane, n).half
        return ({ (a - p) * (1 - $0) + (b - q) * $0 }, { (a + p) * (1 - $0) + (b + q) * $0 })
    }

    /// Light that always shows the ground's shape (Ian 2026-12-26: "I still
    /// wish that the lighting was just always benefiting the terrain"). One sun
    /// flatters the banks that face it and flattens the rest, so each face's
    /// colour makes up the difference between what the scene's lights give it
    /// and a light that rakes the road from where it stands: brighter the
    /// steeper a bank is, whichever way it faces, a climb lighter than the
    /// flat and a drop darker. The sun is left with the shadows.
    /// How bright the arena's own surfaces are (Ian 2026-12-27: "darken the
    /// arena so that the lights light up more instead of everything being
    /// blown out"). The neon is not lit by this.
    static let arena: Float = 0.3
    private func relief(_ normal: SIMD3<Float>, _ i: Int) -> Float {
        let sample = track.samples[i]
        let across = abs(normal.x * Float(sample.normal.x) + normal.y * Float(sample.normal.y))
        let climb = -(normal.x * Float(sample.tangent.x) + normal.y * Float(sample.tangent.y))
        let want = Self.arena * (0.72 + 1.5 * across + (climb > 0 ? 1.2 : 0.9) * climb)
        return min(2.6, max(0.25 * Self.arena, want / Race3DStage.daylight(normal)))
    }

    /// A lit face of something standing on the road, under the same light.
    private func face(_ mesh: inout Race3DMesh, _ i: Int, _ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>, _ d: SIMD3<Float>, _ colour: SIMD3<Float>) {
        let n = simd_cross(c - a, d - b)
        guard simd_length_squared(n) > 1e-12 else { return }
        mesh.quad(a, b, c, d, colour * relief(simd_normalize(n.z < 0 ? -n : n), i))
    }

    /// Alternate panels along the road, `share` 0...1 of the way to full.
    private static func panel(_ i: Int, _ share: Double) -> Float {
        (i / 12).isMultiple(of: 2) ? 1 + 0.1 * Float(share) : 1 - 0.22 * Float(share)
    }

    // MARK: Mist

    /// The dry-ice sheet along every edge that has no berm on it.
    private func layMist() {
        let count = track.samples.count
        var along = [Double](repeating: 0, count: count + 1)
        for i in 0 ..< count { along[i + 1] = along[i] + track.segmentLength[i] / radius }
        let m = Self.mist
        // Across the sheet: how far from the edge (in is negative), how far
        // it has dropped, and where that is from 0 to 1 across the cloud.
        let rungs: [(off: Double, drop: Double, v: Float)] = [
            (-m.inside, 0, 0), (-m.inside * 0.45, 0, 0.2), (-0.3, 0, 0.36), (0.3, 0, 0.46),
            (m.out * 0.6, 0.12, 0.58), (m.out * 0.9, 0.45, 0.76), (m.out, 1, 1),
        ]
        for side in RailSide.allCases {
            var strength = (0 ..< count).map { i -> Double in
                if surface.lip(side, i) != nil || surface.meets(side, i) { return 0 }
                return configuration.openEdges && TrackEngine.edgeIsOpen(side, at: i, track: track) ? m.open : m.railed
            }
            for _ in 0 ..< 3 {
                let source = strength
                for i in 0 ..< count {
                    strength[i] = (-2 ... 2).reduce(0) { $0 + source[wrap(i + $1)] } / 5
                }
            }
            func section(_ i: Int) -> [SIMD3<Float>] {
                let half = side == .left ? surface.left[i] : -surface.right[i]
                let sample = track.samples[i]
                let base = spot(i, half, lift: 0)
                // Over a rail the cloud has to clear it.
                let crest = strength[i] > m.railed + 0.01 ? 0.12 : 0.42
                return rungs.map { rung in
                    let offset = half + side.sign * rung.off * radius
                    if rung.off <= 0 {
                        let lift = 0.08 + (crest - 0.08) * (1 + rung.off / m.inside)
                        return spot(i, offset, lift: lift)
                    }
                    let out = sample.point + sample.normal * unfolded(i, offset)
                    let z = base.z + Float((crest * (1 - rung.drop) - m.fall * rung.drop) * radius * scale)
                    return SIMD3(Float(out.x * scale), Float(out.y * scale), z)
                }
            }
            for index in spans.indices {
                var mesh = Race3DMesh()
                for k in spans[index].range {
                    let n = wrap(k + 1)
                    guard strength[k] > 0.02 || strength[n] > 0.02 else { continue }
                    let a = section(k), b = section(n)
                    let ua = Float(along[k]), ub = Float(along[k + 1])
                    let sa = Float(strength[k] * m.glow), sb = Float(strength[n] * m.glow)
                    for j in 0 ..< rungs.count - 1 {
                        let base = UInt32(mesh.positions.count)
                        mesh.positions += [a[j], b[j], b[j + 1], a[j + 1]]
                        mesh.colours += [SIMD4(1, 1, 1, sa), SIMD4(1, 1, 1, sb), SIMD4(1, 1, 1, sb), SIMD4(1, 1, 1, sa)]
                        mesh.texcoords += [SIMD2(ua, rungs[j].v), SIMD2(ub, rungs[j].v), SIMD2(ub, rungs[j + 1].v), SIMD2(ua, rungs[j + 1].v)]
                        mesh.indices += [base, base + 1, base + 2, base, base + 2, base + 3]
                    }
                }
                hang(mesh, .paint, on: index, order: Self.order(tier: spans[index].tier, paint: true) + 6) { material in
                    material.blendMode = .alpha
                    material.name = Self.mistName
                    material.shaderModifiers = [.fragment: Self.spill(unit: self.radius * self.scale)]
                }
            }
        }
    }

    /// Dry ice pools where it would run to (Ian 2026-12-28): down a berm's
    /// face and out over the floor at its foot. The same cloud as the edge
    /// sheet, thickest at the foot. `up` is the share of the face it starts
    /// on, `out` how many radii of floor it spreads over.
    static let pool = (up: 0.5, out: 4.0, strength: 0.85)
    private func layPools() {
        let count = track.samples.count
        var along = [Double](repeating: 0, count: count + 1)
        for i in 0 ..< count { along[i + 1] = along[i] + track.segmentLength[i] / radius }
        let look = Self.pool
        // Across the sheet, -1 up the face to 0 at the foot to 1 out on the floor.
        let rungs: [(at: Double, v: Float)] = [(-1, 0), (-0.6, 0.2), (-0.25, 0.36), (0, 0.46), (0.25, 0.58), (0.6, 0.76), (1, 1)]
        for side in RailSide.allCases {
            var strength = (0 ..< count).map { surface.foot(side, $0) == nil ? 0 : look.strength * surface.grown(side, $0) }
            for _ in 0 ..< 3 {
                let source = strength
                for i in 0 ..< count { strength[i] = (-2 ... 2).reduce(0) { $0 + source[wrap(i + $1)] } / 5 }
            }
            func section(_ i: Int) -> [SIMD3<Float>]? {
                guard let bowl = surface.foot(side, i) else { return nil }
                return rungs.map { rung in
                    let off = rung.at < 0 ? bowl.foot - rung.at * bowl.depth * look.up : bowl.foot - rung.at * look.out * radius
                    return spot(i, side.sign * max(-0.0, off), lift: 0.14)
                }
            }
            for index in spans.indices {
                var mesh = Race3DMesh()
                for k in spans[index].range {
                    let n = wrap(k + 1)
                    guard strength[k] > 0.02 || strength[n] > 0.02, let a = section(k), let b = section(n) else { continue }
                    let ua = Float(along[k]) + 300, ub = Float(along[k + 1]) + 300
                    let sa = Float(strength[k] * Self.mist.glow), sb = Float(strength[n] * Self.mist.glow)
                    for j in 0 ..< rungs.count - 1 {
                        let base = UInt32(mesh.positions.count)
                        mesh.positions += [a[j], b[j], b[j + 1], a[j + 1]]
                        mesh.colours += [SIMD4(1, 1, 1, sa), SIMD4(1, 1, 1, sb), SIMD4(1, 1, 1, sb), SIMD4(1, 1, 1, sa)]
                        mesh.texcoords += [SIMD2(ua, rungs[j].v), SIMD2(ub, rungs[j].v), SIMD2(ub, rungs[j + 1].v), SIMD2(ua, rungs[j + 1].v)]
                        mesh.indices += [base, base + 1, base + 2, base, base + 2, base + 3]
                    }
                }
                hang(mesh, .paint, on: index, order: Self.order(tier: spans[index].tier, paint: true) + 6) { material in
                    material.blendMode = .alpha
                    material.name = Self.mistName
                    material.shaderModifiers = [.fragment: Self.spill(unit: self.radius * self.scale)]
                }
            }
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
                masks.teeth[s][i] ? 0.95 : masks.jumps[s][i] ? 0.75 : 0.3
            }
            // Ease the step up over a few samples.
            for _ in 0 ..< 2 {
                let source = tall
                for i in 0 ..< count { tall[i] = (source[wrap(i - 1)] + source[i] + source[wrap(i + 1)]) / 3 }
            }
            func ink(_ i: Int) -> SIMD3<Float> {
                masks.teeth[s][i] ? inks.teeth * 0.85 : masks.jumps[s][i] ? inks.jumps : inks.rails
            }
            func section(_ i: Int) -> [SIMD3<Float>] {
                let half = side == .left ? surface.left[i] : -surface.right[i]
                let sample = track.samples[i]
                let out = sample.point + sample.normal * unfolded(i, half + side.sign * thick)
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
                    // In a Y's throat this edge is on the other road.
                    if surface.meets(side, k) { a = b; continue }
                    // Where there is a berm there is no edge rail: its lip
                    // rail is the edge (`layDecks`).
                    if surface.lip(side, k) != nil, !masks.jumps[s][k], !masks.teeth[s][k] {
                        mesh.quad(a[0], b[0], b[3], a[3], slate)
                        mesh.quad(a[3], b[3], b[4], a[4], slate)
                        a = b
                        continue
                    }
                    // A side road opens here: no rail across its mouth.
                    if forkMouth(side, k) {
                        mesh.quad(a[0], b[0], b[3], a[3], slate)
                        a = b
                        continue
                    }
                    // Edge bumpers off: a bare edge has no rail, only a red
                    // line where the road ends.
                    if configuration.openEdges, TrackEngine.edgeIsOpen(side, at: k, track: track) {
                        mesh.quad(a[0], b[0], b[3], a[3], SIMD3<Float>(0.9, 0.08, 0.06))
                        mesh.quad(a[3], b[3], b[4], a[4], slate)
                        a = b
                        continue
                    }
                    mesh.quad(a[0], b[0], b[1], a[1], c * 0.85)
                    mesh.quad(a[1], b[1], b[2], a[2], c * 1.3)
                    mesh.quad(a[2], b[2], b[3], a[3], c * 0.85)
                    mesh.quad(a[3], b[3], b[4], a[4], slate)
                    a = b
                }
                hang(mesh, .lit, on: index, shadow: true)
            }
            layWall(side, thick: thick, slab: slab)
        }
        layAbutments(thick: thick, slab: slab)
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

    // MARK: Side roads

    /// True where this edge of the main road lies inside a side road.
    private func forkMouth(_ side: RailSide, _ i: Int) -> Bool {
        guard let fork = track.forks.first, fork.road == nil else { return false }
        var span = fork.joinArc - fork.splitArc
        if span < 0 { span += track.totalLength }
        var into = track.samples[i].arcLength - fork.splitArc
        if into < 0 { into += track.totalLength }
        guard into <= span else { return false }
        let edge = track.samples[i].point + track.samples[i].normal * (side == .left ? surface.left[i] : -surface.right[i])
        let on = track.placement(of: edge, near: i, forkBranch: 1)
        let room = on.offset >= 0 ? surface.left[on.sampleIndex] : surface.right[on.sampleIndex]
        return simd_distance(on.closest, edge) < room - radius * 0.2
    }

    /// A fork's side road: real road with its own rails, wearing the main
    /// road's own cross-section sample for sample (which is how it is flown).
    /// Until this it was not drawn at all, and ships left the road for it
    /// (Ian 2026-12-30: "I never saw a side road").
    private func layForks() {
        let slab = Float(radius * 1.1 * scale), thick = 0.24 * radius, strips = 8
        let slate = SIMD3<Float>(0.03, 0.032, 0.048)
        for fork in track.forks where fork.samples.count >= 2 && fork.road == nil {
            var span = fork.joinArc - fork.splitArc
            if span < 0 { span += track.totalLength }
            func main(_ k: Int) -> Int {
                min(track.samples.count - 1, track.sampleIndex(atArcLength: fork.splitArc + fork.into(at: fork.samples[k].arcLength, span: span)))
            }
            func at(_ k: Int, _ offset: Double, lift: Double = 0) -> SIMD3<Float> {
                let sample = fork.samples[k], m = main(k)
                let p = sample.point + sample.normal * offset
                let reach = min(surface.left[m], max(-surface.right[m], offset))
                let rise = surface.forkRise(at: sample.arcLength, base: surface.road(m, 0))
                return SIMD3(Float(p.x * scale), Float(p.y * scale), Float((surface.road(m, reach) + rise + lift * radius) * scale))
            }
            /// True where this edge of the side road lies on the main road.
            func onMain(_ k: Int, _ side: RailSide) -> Bool {
                let sample = fork.samples[k], m = main(k)
                let edge = sample.point + sample.normal * (side == .left ? surface.left[m] : -surface.right[m])
                let on = track.placement(of: edge, near: m)
                return on.offset < surface.left[on.sampleIndex] - radius * 0.2 && -on.offset < surface.right[on.sampleIndex] - radius * 0.2
            }
            var mesh = Race3DMesh()
            for k in 0 ..< fork.samples.count - 1 {
                let m = main(k), n = main(k + 1)
                for j in 0 ..< strips {
                    func across(_ i: Int, _ j: Int) -> Double { -surface.right[i] + (surface.left[i] + surface.right[i]) * Double(j) / Double(strips) }
                    mesh.quad(at(k, across(m, j)), at(k + 1, across(n, j)), at(k + 1, across(n, j + 1)), at(k, across(m, j + 1)), inks.road)
                }
                for side in RailSide.allCases {
                    guard !onMain(k, side) || !onMain(k + 1, side) else { continue }
                    func section(_ k: Int, _ i: Int) -> [SIMD3<Float>] {
                        let half = side == .left ? surface.left[i] : -surface.right[i]
                        let base = at(k, half), far = at(k, half + side.sign * thick)
                        let outer = SIMD3(far.x, far.y, base.z)
                        let up = SIMD3<Float>(0, 0, Float(0.3 * radius * scale))
                        return [base, base + up, outer + up, outer, outer - SIMD3(0, 0, slab)]
                    }
                    let a = section(k, m), b = section(k + 1, n)
                    if configuration.openEdges, TrackEngine.edgeIsOpen(side, at: m, track: track) {
                        mesh.quad(a[0], b[0], b[3], a[3], SIMD3<Float>(0.9, 0.08, 0.06))
                    } else {
                        mesh.quad(a[0], b[0], b[1], a[1], inks.rails * 0.85)
                        mesh.quad(a[1], b[1], b[2], a[2], inks.rails * 1.3)
                        mesh.quad(a[2], b[2], b[3], a[3], inks.rails * 0.85)
                    }
                    mesh.quad(a[3], b[3], b[4], a[4], slate)
                }
            }
            hang(mesh, .lit, on: self.span(of: main(0)), shadow: true)
        }
    }

    /// The track's side, from the road down to the ground, so how high the
    /// road is can be seen. Courses of equal height run level all round the
    /// lap: a slope cuts down through them. Bridges stay open underneath.
    private func layWall(_ side: RailSide, thick: Double, slab: Float) {
        func top(_ i: Int) -> SIMD3<Float> { wallTop(i, side == .left ? surface.left[i] : -surface.right[i], out: side.sign * thick, slab: slab) }
        for index in spans.indices where spans[index].tier == 0 {
            var mesh = Race3DMesh()
            var a = top(spans[index].range.lowerBound)
            for k in spans[index].range {
                let b = top(wrap(k + 1))
                if surface.meets(side, k) { a = b; continue }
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
            where surface.level[wrap(beyond)] > 0 {
                let low = -surface.right[i] - thick, high = surface.left[i] + thick
                func top(_ j: Int) -> SIMD3<Float> { wallTop(i, low + (high - low) * Double(j) / 8, out: 0, slab: slab) }
                for j in 0 ..< 8 { stack(&mesh, top(j), top(j + 1), facing: track.samples[i].tangent * way) }
            }
            hang(mesh, .flat, on: index)
        }
    }

    /// The top of a wall under the road's underside, `out` past `offset`.
    private func wallTop(_ i: Int, _ offset: Double, out: Double, slab: Float) -> SIMD3<Float> {
        let p = track.samples[i].point + track.samples[i].normal * unfolded(i, offset + out)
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
            // A line of light at the foot of each course (look sheet 8C).
            let line = low + course * 0.14
            mesh.quad(at(a, low), at(b, low), at(b, line), at(a, line), SIMD3(0.04, 0.5, 0.7))
            mesh.quad(at(a, line), at(b, line), at(b, next), at(a, next), stone * 0.3)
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
                    if !surface.isCut(i, 0), !surface.isCut(n, 0), surface.outside(i, 0) > 0 || stretch.count == track.samples.count { strip(-half, half, next: -half, half, dash) }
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
        guard stretch.count == track.samples.count else { return }
        var line = Race3DMesh()
        let square = 0.024
        let left = surface.left[0], right = surface.right[0]
        let columns = max(1, Int(((left + right) / square).rounded()))
        for column in 0 ..< columns {
            let a = -right + (left + right) * Double(column) / Double(columns), b = -right + (left + right) * Double(column + 1) / Double(columns)
            for row in 0 ..< 3 where !surface.isCut(0, (a + b) / 2) {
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
        let c = sample.point + sample.normal * offset, stand = surface.solid(i, offset)
        func p(_ x: Double, _ y: Double) -> SIMD3<Float> {
            spot(at: c + sample.tangent * (x * r) + sample.normal * (y * r), near: i, lift: lift + stand)
        }
        mesh.quad(p(-1, 0), p(0, -1), p(1, 0), p(0, 1), colour)
    }

    // MARK: What stands on the road

    /// A solid run along the road: its cross-section at each sample as
    /// (offset, height in ship radii), and a colour for each face of it.
    private func extrude(_ keep: (Int) -> Bool, _ section: (Int) -> [(Double, Double)], _ colour: (Int, Int) -> SIMD3<Float>) {
        for index in spans.indices {
            for i in spans[index].range where keep(i) || keep(wrap(i + 1)) {
                let n = wrap(i + 1), a = section(i), b = section(n)
                for k in 0 ..< a.count - 1 {
                    face(&solids[index], i, spot(i, a[k].0, lift: a[k].1), spot(n, b[k].0, lift: b[k].1),
                                       spot(n, b[k + 1].0, lift: b[k + 1].1), spot(i, a[k + 1].0, lift: a[k + 1].1), colour(i, k))
                }
            }
        }
    }

    /// Spines: a berm's panelled face up each side, in a berm's colours, to a
    /// thin mint bar along the top (`Race3DSurface.spineRise`).
    private func layRidges() {
        let climb = stride(from: 0.0, through: 1, by: 0.1).map { $0 }
        extrude({ surface.spine($0).height > 0 }, { i in
            let s = surface.spine(i), middle = track.spineOffset[i]
            let half = climb.map { t in (s.reach + (s.top - s.reach) * t, 0.03 + s.height * pow(t, Race3DSurface.spineCurve)) }
                + [(s.top, 0.03 + s.height + Race3DSurface.spineBar)]
            return half.map { (middle - $0.0, $0.1) } + half.reversed().map { (middle + $0.0, $0.1) }
        }, { i, k in
            // The bar: its two sides and its top.
            if (climb.count - 1 ... climb.count + 1).contains(k) { return Self.grind * (k == climb.count ? 1.2 : 0.8) }
            let up = Double(k < climb.count ? k : 2 * climb.count - k) / Double(climb.count - 1)
            let ink = simd_mix(inks.road, inks.berm, SIMD3(repeating: Float(0.6 * min(1, 0.25 + up))))
            return (ink * 1.6 + 0.006) * Self.panel(i, min(1, 0.3 + up))
        })
    }

    /// The flat deck on top of a berm, and the mint lip rail along its edge,
    /// level with the race floor.
    private func layDecks() {
        let plate = SIMD3<Float>(0.09, 0.1, 0.14), steps = 8
        let warnSamples = max(1, Int(Self.warning.length * radius / (track.totalLength / Double(track.samples.count))))
        for side in RailSide.allCases {
            for index in spans.indices {
                for i in spans[index].range {
                    let n = wrap(i + 1)
                    guard let a = surface.lip(side, i), let b = surface.lip(side, n) else { continue }
                    func rail(_ m: Int) -> Double { side == .left ? surface.left[m] : -surface.right[m] }
                    func at(_ m: Int, _ lip: Double, _ share: Double, _ lift: Double) -> SIMD3<Float> {
                        spot(m, lip + (rail(m) - lip) * share, lift: lift)
                    }
                    let way = side.sign, size = Race3DSurface.lipRail
                    if !masks.jumps[side.rawValue][i], !masks.teeth[side.rawValue][i] {
                        // The rail thins to nothing where its berm runs out.
                        func bar(_ m: Int, _ share: Double, _ lift: Double) -> SIMD3<Float> {
                            let grown = surface.grown(side, m)
                            return spot(m, rail(m) - way * size.width * radius * share * grown, lift: lift * grown)
                        }
                        // The last stretch before the berm runs out glows a
                        // warning: a jump that comes down past it crashes.
                        var ahead = 0
                        while ahead < warnSamples, surface.lip(side, wrap(i + ahead + 1)) != nil { ahead += 1 }
                        let warn = Float(Self.warning.glow * (1 - Race3DSurface.smoothstep(0.2, 1, Double(ahead) / Double(warnSamples))))
                        let ink = simd_mix(Self.grind, SIMD3<Float>(1.6, 0.25, 0.05), SIMD3(repeating: warn))
                        face(&solids[index], i, bar(i, 1, 0), bar(n, 1, 0), bar(n, 0.94, 0.05 + size.height), bar(i, 0.94, 0.05 + size.height), ink)
                        face(&solids[index], i, bar(i, 0.94, 0.05 + size.height), bar(n, 0.94, 0.05 + size.height), bar(n, 0, 0.05 + size.height), bar(i, 0, 0.05 + size.height), ink * 1.2)
                    }
                    guard min(a.deck, b.deck) > radius * 0.2 else { continue }
                    for k in 0 ..< steps {
                        let p = Double(k) / Double(steps), q = Double(k + 1) / Double(steps)
                        face(&solids[index], i, at(i, a.offset, p, 0.05), at(n, b.offset, p, 0.05), at(n, b.offset, q, 0.05), at(i, a.offset, q, 0.05),
                             plate * Self.panel(i, 1))
                    }
                    // A round bar along the edge the ship locks onto.
                    let wide = 0.16 * radius
                    for (o0, l0, o1, l1) in [(-1.0, 0.0, -0.6, 0.16), (-0.6, 0.16, 0.6, 0.16), (0.6, 0.16, 1.0, 0.0)] {
                        solids[index].quad(spot(i, a.offset + o0 * wide, lift: l0 + 0.05), spot(n, b.offset + o0 * wide, lift: l0 + 0.05),
                                           spot(n, b.offset + o1 * wide, lift: l1 + 0.05), spot(i, a.offset + o1 * wide, lift: l1 + 0.05), Self.grind)
                    }
                }
            }
        }
    }

    /// Inside berms: a thin cut in the floor between two bright lips.
    private func laySlots() {
        let q = [1, 0.94, 0.8, 0.55, 0.25]
        let across = q.map { -$0 } + [0] + q.reversed()
        for lane in track.insideLanes.indices {
            for index in spans.indices {
                for i in spans[index].range {
                    let n = wrap(i + 1), a = surface.slot(lane, i), b = surface.slot(lane, n)
                    guard a.half > 0 || b.half > 0 else { continue }
                    let from = slotMiddle(lane, i, beside: n), to = slotMiddle(lane, n, beside: i)
                    func at(_ m: Int, _ middle: Double, _ s: (depth: Double, half: Double), _ k: Int) -> SIMD3<Float> {
                        spot(m, middle + across[k] * s.half, lift: 0.05 - s.depth / radius * (1 - across[k] * across[k]).squareRoot())
                    }
                    for k in 0 ..< across.count - 1 {
                        let up = Float(abs(across[k] + across[k + 1]) / 2)
                        solids[index].quad(at(i, from, a, k), at(n, to, b, k), at(n, to, b, k + 1), at(i, from, a, k + 1),
                                           inks.inside * (0.03 + 0.2 * up * up) * Self.panel(i, 1))
                    }
                    // The lip, a hair wider than the cut so no gap shows.
                    for side in [-1.0, 1.0] {
                        func edge(_ m: Int, _ middle: Double, _ half: Double, _ out: Double, _ lift: Double) -> SIMD3<Float> {
                            spot(m, middle + side * (half + out * radius), lift: lift)
                        }
                        let ink = inks.inside * 1.65, top = Race3DSurface.slotLip + 0.05
                        for (o0, l0, o1, l1) in [(0.0, 0.05, 0.04, top), (0.04, top, 0.12, 0.0)] {
                            let p = edge(i, from, a.half, o0, l0), r = edge(n, to, b.half, o0, l0), s = edge(n, to, b.half, o1, l1), t = edge(i, from, a.half, o1, l1)
                            if side > 0 { solids[index].quad(p, r, s, t, ink) } else { solids[index].quad(t, s, r, p, ink) }
                        }
                    }
                }
            }
        }
    }

    /// Ramps up against a jump's rail (5C), and a low kerb along bunker teeth
    /// (Ian 2026-12-26: "a less noisy, less busy look").
    private func layRamps() {
        for side in RailSide.allCases {
            let s = side.rawValue, way = side.sign
            extrude({ self.surface.ramps[s][$0] > 0 }, { i in
                let edge = side == .left ? self.surface.left[i] : -self.surface.right[i]
                let up = self.surface.ramps[s][i]
                let size = self.surface.rampSize(side, i), top = size.height * up
                return [(edge - way * self.radius * size.width * up, 0.04), (edge + way * self.radius * 0.3 * up, top + 0.04),
                        (edge + way * self.radius * 0.6 * up, top + 0.04), (edge + way * self.radius * 0.6 * up, -0.5 * up)]
            }, { i, k in
                let light = (i / 6).isMultiple(of: 2)
                guard masks.teeth[s][i] else { return inks.jumps * (k == 0 ? (light ? 1 : 0.55) : 1.3) }
                return (simd_mix(inks.road, inks.teeth, SIMD3(repeating: 0.05)) * 1.6 + 0.006) * (light ? 1 : 0.6)
            })
        }
    }

    // MARK: Islands

    /// A solid block: its real footprint stood up, with a bevelled top.
    private func layIslands() {
        for block in track.blocks where !block.spine.isEmpty && stretch.contains(block.sampleIndex) {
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
            // A pylon (6D): a dark foot, sides leaning in to a steel cap, and
            // a band of light round it.
            let outer = ring(block.radius), r = Float(radius * scale)
            // Every spot on it stands on the road beside it: a long island on a
            // slope runs down with the slope.
            let near = outer.map { q in spine.min { simd_distance_squared($0, q) < simd_distance_squared($1, q) } ?? q }
            let ground = near.map { spot(at: $0, near: block.sampleIndex, lift: 0).z }
            let steel = SIMD3<Float>(0.45, 0.5, 0.58)
            var glow = Race3DMesh()
            for k in outer.indices {
                let n = (k + 1) % outer.count
                func at(_ k: Int, _ grow: Double, _ z: Float) -> SIMD3<Float> {
                    let q = near[k] + (outer[k] - near[k]) * grow
                    return SIMD3(Float(q.x * scale), Float(q.y * scale), ground[k] + z * r)
                }
                func band(_ mesh: inout Race3DMesh, _ g0: Double, _ z0: Float, _ g1: Double, _ z1: Float, _ c: SIMD3<Float>) {
                    mesh.quad(at(k, g0, z0), at(n, g0, z0), at(n, g1, z1), at(k, g1, z1), c)
                }
                mesh.quad(spot(at: outer[k], near: block.sampleIndex, lift: -0.3), spot(at: outer[n], near: block.sampleIndex, lift: -0.3),
                          at(n, 1, 0), at(k, 1, 0), SIMD3(0.05, 0.06, 0.1))
                band(&mesh, 1, 0, 0.9, 1.1, SIMD3(0.05, 0.06, 0.1))
                band(&mesh, 0.9, 1.1, 0.35, 3, inks.island * 1.6 + 0.02)
                band(&mesh, 0.35, 3, 0, 3, steel)
                band(&glow, 0.92, 1.05, 0.84, 1.4, SIMD3(1, 0.45, 0.05))
            }
            hang(mesh, .lit, on: span(of: block.sampleIndex), shadow: true)
            hang(glow, .flat, on: span(of: block.sampleIndex))
        }
    }

    // MARK: Time warps

    /// A glass dome over the pocket (7C). It holds a ship back but never
    /// pulls it, so the road under it stays flat.
    private func layWarps() {
        let violet = SIMD3<Float>(0.2, 0.05, 0.85), rim = SIMD3<Float>(0.17, 0.9, 1)
        let rings = 14, turns = 56
        for pad in track.pads.indices where track.isWarp(pad) && stretch.contains(track.pads[pad].centre) {
            let field = track.pads[pad]
            let run = track.samples.indices.filter { field.weights[$0] > 0.5 }
            guard run.count > 1 else { continue }
            // A pocket over the start line runs on from the end of the lap.
            let start = run.first { field.weights[wrap($0 - 1)] <= 0.5 } ?? run[0]
            // No taller than it is wide: over a narrow pocket a full dome was a fin.
            let c = field.centre, wide = track.offset(across: min(1, field.across + field.half), at: c) - track.offset(across: max(-1, field.across - field.half), at: c)
            let tall = min(3.4, 0.6 * abs(wide) / radius)
            func at(_ m: Int, _ t: Int) -> SIMD3<Float> {
                let d = Double(m) / Double(rings), w = Double(t) / Double(turns) * 2 * .pi
                let i = wrap(start + Int(((d * cos(w) + 1) / 2 * Double(run.count - 1)).rounded()))
                let offset = track.offset(across: max(-1, min(1, field.across + field.half * d * sin(w))), at: i)
                return spot(i, offset, lift: 0.06 + tall * sqrt(max(0, 1 - d * d)))
            }
            var dome = Race3DMesh()
            for m in 0 ..< rings {
                let share = Float(pow(Double(m) / Double(rings), 4))
                for t in 0 ..< turns {
                    dome.quad(at(m, t), at(m, t + 1), at(m + 1, t + 1), at(m + 1, t), simd_mix(violet, rim, SIMD3(repeating: share)))
                }
            }
            let index = span(of: field.centre)
            // After the paint and the ships' lights, so all of it shows through.
            hang(dome, .paint, on: index, order: Self.order(tier: spans[index].tier, paint: true) + 3) {
                $0.transparency = CGFloat(0.3 + 0.2 * field.warp)
            }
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
                    func edge(_ m: Int, _ o: Double) -> SIMD3<Float> { spot(m, o, lift: 0.08 + surface.solid(m, o)) }
                    mesh.quad(edge(i, offsets[i] - half), edge(i, offsets[i] + half), edge(n, offsets[i] + half), edge(n, offsets[i] - half), colour * 0.7)
                case .centre:
                    guard track.insideLanes.indices.contains(lanes[i]) else { continue }
                    // Both lips of the slot light up.
                    let lane = lanes[i], a = surface.slot(lane, i), b = surface.slot(lane, n)
                    guard a.half > 0, b.half > 0 else { continue }
                    let line = track.insideLanes[lane].offset
                    for side in [-1.0, 1.0] {
                        func edge(_ m: Int, _ half: Double, _ out: Double) -> SIMD3<Float> { spot(m, line[m] + side * (half + out * radius), lift: 0.12) }
                        mesh.quad(edge(i, a.half, -0.04), edge(n, b.half, -0.04), edge(n, b.half, 0.24), edge(i, a.half, 0.24), colour)
                    }
                case .spine:
                    // The green top lights up under a ship on it.
                    let a = surface.spine(i), b = surface.spine(n)
                    guard a.height > 0.1, b.height > 0.1 else { continue }
                    func edge(_ m: Int, _ s: (height: Double, top: Double, reach: Double), _ q: Double) -> SIMD3<Float> {
                        spot(m, track.spineOffset[m] + q * s.top, lift: 0.1 + s.height + Race3DSurface.spineBar)
                    }
                    mesh.quad(edge(i, a, -0.8), edge(n, b, -0.8), edge(n, b, 0.8), edge(i, a, 0.8), Self.grind * (0.3 + 0.9 * level))
                }
            }
        }
        return mesh
    }

    // MARK: Bridges over the pilot

    /// Which stretches of road stand between the camera and a ship. The
    /// camera looks up the screen by `tilt`, so its line of sight leaves the
    /// ship down the screen, climbing as it goes: a deck hides the ship where
    /// that line passes its height, a road on walls anywhere it is higher.
    /// Counted in `allSpans`; `onSecond` when the ship is on road 2, and
    /// `sample` is then road 2's.
    func covering(_ position: SIMD2<Double>, at sample: Int, onSecond: Bool, tilt: Double) -> Set<Int> {
        guard let second, let fork = track.forks.first else {
            return covering(position, at: sample, height: surface.base[sample], tier: surface.level[sample], tilt: tilt)
        }
        let on = onSecond ? second.surface : surface
        let height = on.base[sample], tier = on.level[sample]
        let mine = covering(position, at: onSecond ? fork.mainIndex[sample] : sample, height: height, tier: tier, tilt: tilt)
        let other = second.covering(position, at: onSecond ? sample : fork.roadIndex[sample], height: height, tier: tier, tilt: tilt)
        return mine.union(other.map { $0 + spans.count })
    }

    private func covering(_ position: SIMD2<Double>, at sample: Int, height: Double, tier: Int, tilt: Double) -> Set<Int> {
        var hit: Set<Int> = []
        let slope = tan(tilt)
        for index in spans.indices {
            let walled = spans[index].tier == 0
            for i in stride(from: spans[index].range.lowerBound, to: spans[index].range.upperBound, by: 4) {
                let rise = surface.base[i] - height
                guard rise > radius else { continue }
                // Never the slope the pilot is on.
                if spans[index].tier <= tier {
                    let apart = abs(track.samples[i].arcLength - track.samples[sample].arcLength)
                    guard min(apart, track.totalLength - apart) > radius * 24 else { continue }
                }
                let far = slope * rise, near = walled ? 0 : far
                let sample = track.samples[i], to = position - sample.point
                func covers(_ down: Double) -> Bool {
                    let gap = to - SIMD2(0, down)
                    guard abs(simd_dot(gap, sample.tangent)) < radius * 3 else { return false }
                    let offset = simd_dot(gap, sample.normal)
                    // Wide of the deck by a good lead, so it is glass before the ship is
                    // under it (Ian 2026-12-27: "for a split second I can't see").
                    return offset < surface.left[i] + radius * 10 && offset > -surface.right[i] - radius * 10
                }
                // Past the far end of the line, or up the screen: not in the way.
                guard to.y > -radius * 12, to.y < far + radius * 12 else { continue }
                if stride(from: near, through: far, by: radius * 2).contains(where: covers) || covers(far) { hit.insert(index); break }
            }
        }
        return hit
    }

    /// Whether the pilot's own berm, spine or ramp stands between the camera
    /// and their ship at `lift`.
    func hides(_ position: SIMD2<Double>, at sample: Int, lift: Double, tilt: Double) -> Bool {
        let climb = 1 / max(tan(tilt), 0.05)
        var i = sample
        for step in 2 ... 24 {
            let down = Double(step) * radius * 0.5, point = position - SIMD2(0, down)
            for _ in 0 ..< 400 {
                let run = simd_dot(point - track.samples[i].point, track.samples[i].tangent)
                if run > track.segmentLength[i] * 0.5 { i = wrap(i + 1) } else if run < -track.segmentLength[wrap(i - 1)] * 0.5 { i = wrap(i - 1) } else { break }
            }
            let offset = simd_dot(point - track.samples[i].point, track.samples[i].normal)
            guard offset < surface.left[i], offset > -surface.right[i] else { return false }
            // A face as steep as the camera's own line is edge on: its rail and
            // back wall hide the ship all the same (Oval's bottom bend, Ian
            // 2026-12-27), so count a face within a fifth of that line.
            if surface.height(i, offset) > lift + down * climb * 0.8 { return true }
        }
        return false
    }
}
