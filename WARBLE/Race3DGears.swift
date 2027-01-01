import SceneKit
import WARBLECore

/// The gearbox on the pilot's own ship. Ian's picks off the gear look sheet
/// (2027-01-01, 1D 2C 3B 4C 5C 6B): one diamond in the jet per gear, nozzles
/// that heat with the revs, a ring and a spike on a perfect shift, a sputter on
/// an early one, sparks on a late one, and a lunge on every shift. Drawing only.
@MainActor
final class Race3DGears {
    /// The jet with a gear picked: one blue, so the diamonds stand out.
    static let flame = UIColor(red: 0.16, green: 0.39, blue: 0.92, alpha: 1)
    /// A perfect shift's ring is in the new gear's colour, first to fourth.
    static let colours = [
        UIColor(red: 0.24, green: 0.55, blue: 1, alpha: 1), UIColor(red: 0.2, green: 0.94, blue: 0.43, alpha: 1),
        UIColor(red: 0.75, green: 0.35, blue: 1, alpha: 1), .white,
    ]

    /// Hangs on the hull, in the hull's own units.
    let node = SCNNode()
    private struct Nozzle { let metal: SCNNode, glow: SCNNode }
    private var nozzles: [Nozzle] = []
    /// One row down the middle, big enough to count at racing size: a row in
    /// each engine's own jet was specks.
    private var diamonds: [SCNNode] = []
    private var tail = SIMD3<Float>.zero
    private static let half: Float = 5
    private let metalInk = SCNMaterial(), glowInk = SCNMaterial()
    private var heat = 0.0
    private var last: (grade: ShiftGrade, age: Double)?

    init(jets: [(at: SIMD3<Float>, width: Float, length: Float)]) {
        for ink in [metalInk, glowInk] {
            ink.lightingModel = .constant
            ink.isDoubleSided = true
            ink.blendMode = .add
            ink.writesToDepthBuffer = false
        }
        glowInk.diffuse.contents = Self.ember
        if !jets.isEmpty {
            tail = jets.reduce(SIMD3<Float>.zero) { $0 + $1.at } / Float(jets.count)
            let half = Self.half
            var mesh = Race3DMesh()
            let tips = [SIMD3<Float>(half * 0.75, 0, 0), SIMD3(0, 0, half * 0.75), SIMD3(-half * 0.75, 0, 0), SIMD3(0, 0, -half * 0.75)]
            for k in 0 ..< 4 {
                for end in [SIMD3<Float>(0, half, 0), SIMD3(0, -half, 0)] {
                    mesh.quad(tips[k], tips[(k + 1) % 4], end, end, SIMD3(1, 1, 1))
                }
            }
            let shape = mesh.geometry(.flat)
            // Over the jet, which is clear and drawn at 75.
            diamonds = (0 ..< Gearbox.high).map { _ in part(shape, order: 76) }
        }
        for jet in jets {
            let tube = SCNCylinder(radius: CGFloat(jet.width * 1.15), height: 5)
            tube.materials = [metalInk]
            let metal = part(tube, order: 77)
            metal.simdPosition = jet.at + SIMD3(0, 1.5, 0)
            let sheet = SCNPlane(width: 1, height: 1)
            sheet.materials = [glowInk]
            let glow = part(sheet, order: 77)
            glow.simdPosition = jet.at + SIMD3(0, 1, jet.width + 0.5)
            nozzles.append(Nozzle(metal: metal, glow: glow))
        }
    }

    private func part(_ shape: SCNGeometry, order: Int) -> SCNNode {
        let part = SCNNode(geometry: shape)
        part.castsShadow = false
        part.renderingOrder = order
        part.isHidden = true
        node.addChildNode(part)
        return part
    }

    func shifted(_ grade: ShiftGrade) { last = (grade, 0) }

    /// How much longer a perfect shift's spike makes the jet.
    var spike: Double {
        guard let last, last.grade == .perfect, last.age < 0.45 else { return 1 }
        return 1 + 1.1 * (1 - last.age / 0.45)
    }

    /// An early shift cuts the jet out three times, quickly.
    var cut: Bool {
        guard let last, last.grade == .early, last.age < 0.48 else { return false }
        return last.age.truncatingRemainder(dividingBy: 0.16) < 0.08
    }

    /// How far ahead of itself the hull is drawn, in its own units: it squats
    /// back, then jumps.
    var lunge: Float {
        guard let last, last.age < 0.7 else { return 0 }
        let big = last.grade == .perfect ? 1.5 : last.grade == .late ? 1.25 : 0.8, d = last.age
        if d < 0.1 { return Float(-7 * big * d / 0.1) }
        let out = -7 + 21 * min(1, (d - 0.1) / 0.12)
        return Float(big * out * (d < 0.22 ? 1 : pow(1 - (d - 0.22) / 0.48, 2)))
    }

    /// `revs` is a share of the gear's limit; `jet` how long the flame is
    /// drawn, in hull units, or nil with no flame out.
    func show(gear: Int, revs: Double, jet: Float?, dt: Double) {
        if let age = last?.age { last?.age = age + dt }
        // Metal heats quickly and cools slowly.
        let want = gear > 0 ? min(1, max(0, (revs - 0.55) / 0.45)) : 0
        heat += (want - heat) * (1 - exp(-dt * (want > heat ? 10 : 3)))
        let hot = heat > 0.02
        if hot {
            // Dull orange, bright orange, nearly white.
            let white = min(1, max(0, (heat - 0.6) * 2))
            metalInk.diffuse.contents = UIColor(red: heat, green: heat * (0.31 + 0.61 * white), blue: heat * 0.75 * white, alpha: 1)
        }
        for (k, diamond) in diamonds.enumerated() {
            diamond.isHidden = jet == nil || k >= gear
            // Never closer than they can be counted.
            let apart = max(Self.half * 2.3, (jet ?? 0) * 0.17)
            diamond.simdPosition = tail - SIMD3(0, Self.half * 1.3 + Float(k) * apart, 0)
        }
        for nozzle in nozzles {
            nozzle.metal.isHidden = !hot
            nozzle.glow.isHidden = !hot
            nozzle.glow.opacity = CGFloat(0.9 * heat)
            nozzle.glow.simdScale = SIMD3(repeating: 2 * (10 + 16 * Float(heat)))
        }
    }

    private static let ember: UIImage = {
        let size = CGSize(width: 64, height: 64), format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor.black.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            let stops = stride(from: 0.0, through: 1, by: 0.1).map { $0 }
            let colours = stops.map { x -> CGColor in
                let a = pow(1 - x, 2.5)
                return UIColor(red: a, green: 0.5 * a, blue: 0.08 * a, alpha: 1).cgColor
            }
            guard let fade = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colours as CFArray, locations: stops.map { CGFloat($0) }) else { return }
            let middle = CGPoint(x: 32, y: 32)
            context.cgContext.drawRadialGradient(fade, startCenter: middle, startRadius: 0, endCenter: middle, endRadius: 32, options: [])
        }
    }()
}
