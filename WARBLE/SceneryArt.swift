import UIKit
import WARBLECore

/// How a `Scenery` looks: each sky's colours, and every landmark painted
/// once into an image the race (SpriteKit) and the builder (Canvas) both
/// draw. Kept dim and behind the road -- ship colours are pilot identity and
/// nothing in the sky may compete with them.
@MainActor
enum SceneryArt {
    // MARK: Skies

    static func background(_ theme: Scenery.Theme) -> UIColor {
        switch theme {
        case .deepSpace: UIColor(red: 0.035, green: 0.008, blue: 0.09, alpha: 1)
        case .nebula: UIColor(red: 0.045, green: 0.015, blue: 0.075, alpha: 1)
        case .solar: UIColor(red: 0.065, green: 0.025, blue: 0.015, alpha: 1)
        case .frost: UIColor(red: 0.01, green: 0.04, blue: 0.065, alpha: 1)
        case .aurora: UIColor(red: 0.01, green: 0.045, blue: 0.035, alpha: 1)
        case .void: UIColor(red: 0.004, green: 0.004, blue: 0.008, alpha: 1)
        case .synthwave: UIColor(red: 0.05, green: 0.01, blue: 0.07, alpha: 1)
        case .toxic: UIColor(red: 0.02, green: 0.045, blue: 0.01, alpha: 1)
        case .crimson: UIColor(red: 0.06, green: 0.008, blue: 0.015, alpha: 1)
        case .abyss: UIColor(red: 0.003, green: 0.015, blue: 0.035, alpha: 1)
        case .dusk: UIColor(red: 0.045, green: 0.025, blue: 0.05, alpha: 1)
        }
    }

    /// The sky's strongest glow, as a colour a card can carry.
    static func accent(_ theme: Scenery.Theme) -> UIColor {
        guard let wash = washes(theme).max(by: { $0.alpha < $1.alpha }) else { return .white }
        return UIColor(hue: wash.hue, saturation: theme == .void ? 0.2 : 0.75, brightness: 0.6, alpha: 1)
    }

    /// The sky's big soft glows: hue, strength.
    private static func washes(_ theme: Scenery.Theme) -> [(hue: CGFloat, alpha: CGFloat)] {
        switch theme {
        case .deepSpace: [(0.62, 0.115)]
        case .nebula: [(0.86, 0.20), (0.74, 0.16), (0.95, 0.10)]
        case .solar: [(0.06, 0.24), (0.11, 0.12)]
        case .frost: [(0.53, 0.18), (0.58, 0.12)]
        case .aurora: [(0.38, 0.20), (0.47, 0.14), (0.80, 0.07)]
        case .void: []
        case .synthwave: [(0.88, 0.22), (0.55, 0.12), (0.78, 0.10)]
        case .toxic: [(0.27, 0.20), (0.18, 0.10)]
        case .crimson: [(0.99, 0.22), (0.93, 0.10)]
        case .abyss: [(0.58, 0.08), (0.50, 0.05)]
        case .dusk: [(0.04, 0.16), (0.80, 0.12), (0.62, 0.08)]
        }
    }

    static func starCount(_ scenery: Scenery) -> Int {
        let theme = scenery.theme
        let base = theme == .void ? 90 : theme == .abyss ? 140 : theme == .deepSpace ? 420 : 320
        return Int((Double(base) * (scenery.stars ?? 1)).rounded())
    }

    /// Every star on the glass baked into one image, one per sky and size:
    /// a single sprite costs the same at 400 stars as at 40, where a shape
    /// node of ellipses re-tessellated with every star added.
    static func starField(_ scenery: Scenery, size: CGSize, scale: CGFloat) -> UIImage? {
        let count = starCount(scenery)
        guard count > 0, size.width > 1, size.height > 1 else { return nil }
        // A big Mac window at 2x would be tens of megabytes of mostly
        // empty glass; a star is under two points across, so 1x does.
        let pixels = size.width * size.height * 4 > 2_000_000 ? 1 : min(scale, 2)
        let key = Self.starKey(scenery: scenery, count: count, size: size, pixels: pixels)
        if let stars = starsCache[key] { return stars }
        let tint = starTint(scenery.theme)
        var seed: UInt64 = 0x9E37_79B9_7F4A_7C15
        let format = UIGraphicsImageRendererFormat()
        format.scale = pixels
        format.opaque = false
        let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
            let cg = context.cgContext
            cg.setFillColor(tint.cgColor)
            for _ in 0 ..< count {
                let x = random(&seed) * size.width
                let y = random(&seed) * size.height
                let roll = random(&seed)
                // Mostly dust, a few in ten a little larger, one in
                // twenty-five a bright star with a soft halo.
                let r = roll > 0.96 ? 1.1 + random(&seed) * 0.5 : roll > 0.75 ? 0.75 + random(&seed) * 0.35 : 0.3 + random(&seed) * 0.45
                if roll > 0.96 {
                    radial(cg, centre: CGPoint(x: x, y: y), radius: r * 4, colors: [tint.withAlphaComponent(0.22), tint.withAlphaComponent(0)])
                    cg.setFillColor(UIColor(white: 1, alpha: min(0.85, tint.cgColor.alpha * 1.8)).cgColor)
                    cg.fillEllipse(in: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2))
                    cg.setFillColor(tint.cgColor)
                } else {
                    cg.fillEllipse(in: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2))
                }
            }
        }
        starsCache[key] = image
        return image
    }

    static func starTint(_ theme: Scenery.Theme) -> UIColor {
        switch theme {
        case .solar: UIColor(red: 1, green: 0.88, blue: 0.75, alpha: 0.32)
        case .frost: UIColor(red: 0.8, green: 0.95, blue: 1, alpha: 0.36)
        case .void: UIColor(white: 1, alpha: 0.18)
        case .deepSpace: UIColor(red: 0.243, green: 0.008, blue: 0.89, alpha: 0.9)
        default: UIColor(white: 1, alpha: 0.32)
        }
    }

    /// One field per theme and snapped size, so a lobby prewarm of every
    /// online track is still there at GO. The old single-slot cache was
    /// overwritten by the last track the lobby painted, and every other
    /// track baked a 300–420 star field on the first race frame.
    private static var starsCache = BoundedCache<String, UIImage>(maximum: 32)

    static func starKey(scenery: Scenery, count: Int, size: CGSize, pixels: CGFloat) -> String {
        let snapped = BoundedCache<String, UIImage>.snapped(size)
        return "stars-\(scenery.theme.rawValue)-\(count)-\(snapped.width)x\(snapped.height)@\(Int(pixels))"
    }


    /// The glass-fixed glow behind everything, one per sky and size.
    static func sky(_ scenery: Scenery, size: CGSize) -> UIImage? {
        let theme = scenery.theme
        // Capped: a strong glow must still leave the ships the brightest
        // thing on the glass.
        let strength = CGFloat(min(2, max(0, scenery.glow ?? 1)))
        let turn = CGFloat(scenery.tint ?? 0)
        let glows = washes(theme).map { (hue: ($0.hue + turn + 1).truncatingRemainder(dividingBy: 1), alpha: min(0.3, $0.alpha * strength)) }
        guard !glows.isEmpty, strength > 0, size.width > 1, size.height > 1 else { return nil }
        let key = Self.skyKey(theme: theme, strength: strength, turn: turn, size: size)
        if let cached = skies[key] { return cached }
        // Soft enough that a quarter-size image scaled up loses nothing.
        let small = CGSize(width: size.width / 4, height: size.height / 4)
        var seed = UInt64(truncatingIfNeeded: theme.rawValue.utf8.reduce(7) { $0 &* 31 &+ Int($1) })
        let image = UIGraphicsImageRenderer(size: small).image { context in
            let cg = context.cgContext
            for glow in glows {
                let centre = CGPoint(x: small.width * random(&seed), y: small.height * random(&seed))
                let radius = max(small.width, small.height) * (0.45 + 0.35 * random(&seed))
                radial(cg, centre: centre, radius: radius, colors: [
                    UIColor(hue: glow.hue, saturation: 0.75, brightness: 0.9, alpha: glow.alpha),
                    UIColor(hue: glow.hue, saturation: 0.75, brightness: 0.9, alpha: 0),
                ])
            }
        }
        skies[key] = image
        return image
    }

    /// Skies apart from the landmarks: keyed by glow, tint and glass size,
    /// so a slider sweep in the builder or a window resize must not pile
    /// them up. Room for every online track's sky the lobby prewarms.
    private static var skies = BoundedCache<String, UIImage>(maximum: 32)

    static func skyKey(theme: Scenery.Theme, strength: CGFloat, turn: CGFloat, size: CGSize) -> String {
        let snapped = BoundedCache<String, UIImage>.snapped(size)
        return "sky-\(theme.rawValue)-\(strength)-\(turn)-\(snapped.width)x\(snapped.height)"
    }


    // MARK: Landmarks

    /// Half the image's side, in landmark radii: room for rings and glows.
    static func extent(_ kind: Scenery.Kind) -> CGFloat {
        switch kind {
        case .planet: 1.2
        case .ringed: 2.1
        case .sun: 2.3
        case .blackHole: 2.1
        case .moon, .asteroids, .station: 1.12
        case .nebula, .galaxy, .comet, .cluster: 1
        case .pulsar: 2.2
        case .wormhole: 1.6
        case .satellite: 1.3
        }
    }

    /// How strongly a landmark shows over its sky.
    static func alpha(_ kind: Scenery.Kind) -> CGFloat {
        switch kind {
        case .nebula: 0.8
        case .sun, .galaxy, .pulsar, .cluster: 0.85
        case .moon: 0.32
        case .ringed: 0.43
        case .wormhole: 0.52
        default: 0.72
        }
    }

    /// How big a landmark is drawn against its authored size (Look Lab).
    static func scale(_ kind: Scenery.Kind) -> CGFloat {
        switch kind {
        case .moon: 1.1
        case .ringed: 0.7
        default: 1
        }
    }

    private static var cache: [String: UIImage] = [:]

    /// The landmark painted into a square `pixels` across, unturned.
    static func image(_ kind: Scenery.Kind, hue: Double, pixels: CGFloat) -> UIImage {
        // Buckets, so a slider drag doesn't paint a new image every frame.
        let side = min(1024, max(48, (pixels / 48).rounded(.up) * 48))
        let tone = CGFloat((hue * 40).rounded() / 40)
        let key = "\(kind.rawValue)-\(tone)-\(Int(side))"
        if let cached = cache[key] { return cached }
        if cache.count > 160 { cache.removeAll() }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let size = CGSize(width: side, height: side)
        let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
            let cg = context.cgContext
            let centre = CGPoint(x: side / 2, y: side / 2)
            let r = side / 2 / extent(kind)
            paint(kind, hue: tone, in: cg, centre: centre, r: r)
        }
        cache[key] = image
        return image
    }

    private static func paint(_ kind: Scenery.Kind, hue h: CGFloat, in cg: CGContext, centre c: CGPoint, r: CGFloat) {
        var seed = UInt64(truncatingIfNeeded: kind.rawValue.utf8.reduce(11) { $0 &* 131 &+ Int($1) })
        switch kind {
        case .planet:
            radial(cg, centre: c, radius: r * 1.2, colors: [
                UIColor(hue: h, saturation: 0.6, brightness: 1, alpha: 0.0),
                UIColor(hue: h, saturation: 0.6, brightness: 1, alpha: 0.28),
                UIColor(hue: h, saturation: 0.6, brightness: 1, alpha: 0),
            ], locations: [0.7, 0.83, 1])
            globe(cg, centre: c, r: r, hue: h, saturation: 0.65, bands: true, seed: &seed)
        case .ringed:
            ring(cg, centre: c, r: r, hue: h, front: false)
            globe(cg, centre: c, r: r, hue: (h + 0.06).truncatingRemainder(dividingBy: 1), saturation: 0.55, bands: true, seed: &seed)
            ring(cg, centre: c, r: r, hue: h, front: true)
        case .moon:
            globe(cg, centre: c, r: r, hue: h, saturation: 0.1, bands: false, seed: &seed)
            cg.saveGState()
            cg.addEllipse(in: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r))
            cg.clip()
            for _ in 0 ..< 9 {
                let a = random(&seed) * 2 * .pi
                let d = sqrt(random(&seed)) * r * 0.8
                let cr = r * (0.06 + 0.14 * random(&seed))
                let p = CGPoint(x: c.x + cos(a) * d, y: c.y + sin(a) * d)
                cg.setFillColor(UIColor(white: 0, alpha: 0.22).cgColor)
                cg.fillEllipse(in: CGRect(x: p.x - cr, y: p.y - cr, width: 2 * cr, height: 2 * cr))
                cg.setStrokeColor(UIColor(white: 1, alpha: 0.12).cgColor)
                cg.setLineWidth(max(1, cr * 0.15))
                cg.strokeEllipse(in: CGRect(x: p.x - cr, y: p.y - cr + cr * 0.12, width: 2 * cr, height: 2 * cr))
            }
            cg.restoreGState()
        case .sun:
            radial(cg, centre: c, radius: r * 2.3, colors: [
                UIColor(hue: h, saturation: 0.7, brightness: 1, alpha: 0.55),
                UIColor(hue: h, saturation: 0.8, brightness: 1, alpha: 0.12),
                UIColor(hue: h, saturation: 0.8, brightness: 1, alpha: 0),
            ], locations: [0, 0.45, 1])
            radial(cg, centre: c, radius: r, colors: [
                UIColor(white: 1, alpha: 1),
                UIColor(hue: h, saturation: 0.35, brightness: 1, alpha: 1),
                UIColor(hue: h, saturation: 0.85, brightness: 1, alpha: 1),
            ], locations: [0, 0.55, 1])
        case .blackHole:
            radial(cg, centre: c, radius: r * 2.1, colors: [
                UIColor(hue: h, saturation: 0.8, brightness: 1, alpha: 0.3),
                UIColor(hue: h, saturation: 0.8, brightness: 1, alpha: 0),
            ])
            // The disc behind, bent up over the top by the hole.
            cg.setLineCap(.round)
            for band in 0 ..< 5 {
                let t = CGFloat(band) / 4
                cg.setStrokeColor(UIColor(hue: (h + t * 0.06).truncatingRemainder(dividingBy: 1), saturation: 0.8 - t * 0.4, brightness: 1, alpha: 0.5 - t * 0.07).cgColor)
                cg.setLineWidth(r * 0.09)
                cg.addArc(center: c, radius: r * (0.68 + t * 0.14), startAngle: .pi * 1.05, endAngle: .pi * 1.95, clockwise: false)
                cg.strokePath()
            }
            disc(cg, centre: c, r: r, hue: h, front: false)
            cg.setFillColor(UIColor.black.cgColor)
            cg.fillEllipse(in: CGRect(x: c.x - r * 0.55, y: c.y - r * 0.55, width: r * 1.1, height: r * 1.1))
            cg.setStrokeColor(UIColor(hue: h, saturation: 0.3, brightness: 1, alpha: 0.9).cgColor)
            cg.setLineWidth(max(1, r * 0.03))
            cg.strokeEllipse(in: CGRect(x: c.x - r * 0.56, y: c.y - r * 0.56, width: r * 1.12, height: r * 1.12))
            disc(cg, centre: c, r: r, hue: h, front: true)
        case .asteroids:
            for _ in 0 ..< 11 {
                let a = random(&seed) * 2 * .pi
                let d = sqrt(random(&seed)) * r * 0.82
                let rr = r * (0.07 + 0.16 * random(&seed))
                let p = CGPoint(x: c.x + cos(a) * d, y: c.y + sin(a) * d)
                let path = CGMutablePath()
                let corners = 7
                for i in 0 ..< corners {
                    let angle = CGFloat(i) / CGFloat(corners) * 2 * .pi
                    let reach = rr * (0.7 + 0.3 * random(&seed))
                    let q = CGPoint(x: p.x + cos(angle) * reach, y: p.y + sin(angle) * reach)
                    i == 0 ? path.move(to: q) : path.addLine(to: q)
                }
                path.closeSubpath()
                cg.addPath(path)
                cg.setFillColor(UIColor(hue: h, saturation: 0.18, brightness: 0.35 + 0.2 * random(&seed), alpha: 1).cgColor)
                cg.fillPath()
                cg.addPath(path)
                cg.setStrokeColor(UIColor(hue: h, saturation: 0.2, brightness: 0.75, alpha: 0.6).cgColor)
                cg.setLineWidth(max(1, rr * 0.12))
                cg.strokePath()
            }
        case .nebula:
            for index in 0 ..< 16 {
                let a = random(&seed) * 2 * .pi
                let d = sqrt(random(&seed)) * r * 0.55
                let rr = r * (0.3 + 0.25 * random(&seed))
                let tone = (h + (index % 3 == 0 ? 0.08 : index % 3 == 1 ? -0.05 : 0) + 1).truncatingRemainder(dividingBy: 1)
                radial(cg, centre: CGPoint(x: c.x + cos(a) * d, y: c.y + sin(a) * d), radius: rr, colors: [
                    UIColor(hue: tone, saturation: 0.7, brightness: 1, alpha: 0.2),
                    UIColor(hue: tone, saturation: 0.7, brightness: 1, alpha: 0),
                ])
            }
            for _ in 0 ..< 14 {
                let p = CGPoint(x: c.x + (random(&seed) - 0.5) * r * 1.3, y: c.y + (random(&seed) - 0.5) * r * 1.3)
                let s = max(1, r * 0.018)
                cg.setFillColor(UIColor(white: 1, alpha: 0.7).cgColor)
                cg.fillEllipse(in: CGRect(x: p.x - s, y: p.y - s, width: 2 * s, height: 2 * s))
            }
        case .galaxy:
            cg.saveGState()
            cg.translateBy(x: c.x, y: c.y)
            cg.scaleBy(x: 1, y: 0.55)
            radial(cg, centre: .zero, radius: r, colors: [
                UIColor(hue: h, saturation: 0.4, brightness: 1, alpha: 0.35),
                UIColor(hue: h, saturation: 0.7, brightness: 1, alpha: 0),
            ])
            for arm in 0 ..< 2 {
                for step in 0 ..< 140 {
                    let t = CGFloat(step) / 140
                    let angle = CGFloat(arm) * .pi + t * 3.4 * .pi / 2 * 2
                    let reach = r * (0.08 + 0.85 * t) + (random(&seed) - 0.5) * r * 0.12
                    let p = CGPoint(x: cos(angle) * reach, y: sin(angle) * reach)
                    let s = max(1, r * (0.035 - 0.02 * t))
                    cg.setFillColor(UIColor(hue: (h + t * 0.1).truncatingRemainder(dividingBy: 1), saturation: 0.35 + 0.4 * t, brightness: 1, alpha: 0.55 - 0.3 * t).cgColor)
                    cg.fillEllipse(in: CGRect(x: p.x - s, y: p.y - s, width: 2 * s, height: 2 * s))
                }
            }
            radial(cg, centre: .zero, radius: r * 0.22, colors: [UIColor(white: 1, alpha: 0.9), UIColor(hue: h, saturation: 0.4, brightness: 1, alpha: 0)])
            cg.restoreGState()
        case .station:
            let metal = UIColor(hue: h, saturation: 0.08, brightness: 0.62, alpha: 1)
            cg.setStrokeColor(UIColor(white: 0.25, alpha: 1).cgColor)
            cg.setLineWidth(r * 0.22)
            cg.strokeEllipse(in: CGRect(x: c.x - r * 0.82, y: c.y - r * 0.82, width: r * 1.64, height: r * 1.64))
            cg.setStrokeColor(metal.cgColor)
            cg.setLineWidth(r * 0.15)
            cg.strokeEllipse(in: CGRect(x: c.x - r * 0.82, y: c.y - r * 0.82, width: r * 1.64, height: r * 1.64))
            cg.setLineWidth(r * 0.07)
            for spoke in 0 ..< 4 {
                let a = CGFloat(spoke) * .pi / 2 + .pi / 4
                cg.move(to: c)
                cg.addLine(to: CGPoint(x: c.x + cos(a) * r * 0.8, y: c.y + sin(a) * r * 0.8))
            }
            cg.strokePath()
            cg.setFillColor(metal.cgColor)
            cg.fillEllipse(in: CGRect(x: c.x - r * 0.24, y: c.y - r * 0.24, width: r * 0.48, height: r * 0.48))
            for light in 0 ..< 12 {
                let a = CGFloat(light) / 12 * 2 * .pi
                let p = CGPoint(x: c.x + cos(a) * r * 0.82, y: c.y + sin(a) * r * 0.82)
                let s = max(1, r * 0.04)
                cg.setFillColor(UIColor(hue: h, saturation: 0.8, brightness: 1, alpha: light % 3 == 0 ? 1 : 0.5).cgColor)
                cg.fillEllipse(in: CGRect(x: p.x - s, y: p.y - s, width: 2 * s, height: 2 * s))
            }
        case .comet:
            // Head on the right, tail streaming left; `turn` points it.
            let head = CGPoint(x: c.x + r * 0.72, y: c.y)
            let tail = CGMutablePath()
            tail.move(to: CGPoint(x: head.x, y: head.y - r * 0.1))
            tail.addQuadCurve(to: CGPoint(x: c.x - r, y: c.y - r * 0.32), control: CGPoint(x: c.x, y: c.y - r * 0.24))
            tail.addLine(to: CGPoint(x: c.x - r, y: c.y + r * 0.2))
            tail.addQuadCurve(to: CGPoint(x: head.x, y: head.y + r * 0.1), control: CGPoint(x: c.x, y: c.y + r * 0.14))
            tail.closeSubpath()
            cg.saveGState()
            cg.addPath(tail)
            cg.clip()
            let colors = [
                UIColor(hue: h, saturation: 0.4, brightness: 1, alpha: 0.75).cgColor,
                UIColor(hue: h, saturation: 0.7, brightness: 1, alpha: 0).cgColor,
            ] as CFArray
            if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: nil) {
                cg.drawLinearGradient(gradient, start: head, end: CGPoint(x: c.x - r, y: c.y), options: [])
            }
            cg.restoreGState()
            radial(cg, centre: head, radius: r * 0.28, colors: [
                UIColor(white: 1, alpha: 1),
                UIColor(hue: h, saturation: 0.5, brightness: 1, alpha: 0.6),
                UIColor(hue: h, saturation: 0.5, brightness: 1, alpha: 0),
            ], locations: [0, 0.3, 1])
        case .pulsar:
            // A hot point with two beams out of its poles and a soft halo.
            radial(cg, centre: c, radius: r * 1.1, colors: [
                UIColor(hue: h, saturation: 0.6, brightness: 1, alpha: 0.35),
                UIColor(hue: h, saturation: 0.7, brightness: 1, alpha: 0),
            ])
            for sign in [CGFloat(1), -1] {
                let beam = CGMutablePath()
                beam.move(to: c)
                beam.addLine(to: CGPoint(x: c.x + sign * r * 2.2, y: c.y - r * 0.22))
                beam.addLine(to: CGPoint(x: c.x + sign * r * 2.2, y: c.y + r * 0.22))
                beam.closeSubpath()
                cg.saveGState()
                cg.addPath(beam)
                cg.clip()
                let colors = [
                    UIColor(hue: h, saturation: 0.3, brightness: 1, alpha: 0.7).cgColor,
                    UIColor(hue: h, saturation: 0.7, brightness: 1, alpha: 0).cgColor,
                ] as CFArray
                if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: nil) {
                    cg.drawLinearGradient(gradient, start: c, end: CGPoint(x: c.x + sign * r * 2.2, y: c.y), options: [])
                }
                cg.restoreGState()
            }
            radial(cg, centre: c, radius: r * 0.3, colors: [
                UIColor(white: 1, alpha: 1),
                UIColor(hue: h, saturation: 0.5, brightness: 1, alpha: 0.7),
                UIColor(hue: h, saturation: 0.5, brightness: 1, alpha: 0),
            ], locations: [0, 0.35, 1])
        case .wormhole:
            // Rings shrinking into a dark throat, each a little off centre.
            for band in 0 ..< 9 {
                let t = CGFloat(band) / 8
                let reach = r * (1.5 - 1.25 * t)
                let shift = r * 0.18 * t
                let rect = CGRect(x: c.x - reach + shift, y: c.y - reach * 0.8, width: reach * 2, height: reach * 1.6)
                cg.setStrokeColor(UIColor(hue: (h + t * 0.12).truncatingRemainder(dividingBy: 1), saturation: 0.7, brightness: 1, alpha: 0.18 + 0.4 * t).cgColor)
                cg.setLineWidth(max(1, r * (0.08 - 0.05 * t)))
                cg.strokeEllipse(in: rect)
            }
            let throat = r * 0.22
            cg.setFillColor(UIColor.black.cgColor)
            cg.fillEllipse(in: CGRect(x: c.x - throat + r * 0.18, y: c.y - throat * 0.8, width: throat * 2, height: throat * 1.6))
        case .satellite:
            let metal = UIColor(hue: h, saturation: 0.1, brightness: 0.7, alpha: 1)
            let panel = UIColor(hue: 0.6, saturation: 0.6, brightness: 0.45, alpha: 1)
            cg.setStrokeColor(metal.cgColor)
            cg.setLineWidth(max(1, r * 0.06))
            cg.move(to: CGPoint(x: c.x - r * 1.2, y: c.y))
            cg.addLine(to: CGPoint(x: c.x + r * 1.2, y: c.y))
            cg.strokePath()
            for sign in [CGFloat(1), -1] {
                let wing = CGRect(x: sign > 0 ? c.x + r * 0.35 : c.x - r * 1.25, y: c.y - r * 0.3, width: r * 0.9, height: r * 0.6)
                cg.setFillColor(panel.cgColor)
                cg.fill(wing)
                cg.setStrokeColor(UIColor(hue: 0.6, saturation: 0.3, brightness: 0.85, alpha: 0.7).cgColor)
                cg.setLineWidth(max(1, r * 0.03))
                cg.stroke(wing)
                for line in 1 ..< 3 {
                    let x = wing.minX + wing.width * CGFloat(line) / 3
                    cg.move(to: CGPoint(x: x, y: wing.minY))
                    cg.addLine(to: CGPoint(x: x, y: wing.maxY))
                }
                cg.strokePath()
            }
            cg.setFillColor(metal.cgColor)
            cg.fill(CGRect(x: c.x - r * 0.3, y: c.y - r * 0.38, width: r * 0.6, height: r * 0.76))
            let s = max(1, r * 0.08)
            cg.setFillColor(UIColor(hue: h, saturation: 0.8, brightness: 1, alpha: 1).cgColor)
            cg.fillEllipse(in: CGRect(x: c.x - s, y: c.y - r * 0.5 - s, width: 2 * s, height: 2 * s))
        case .cluster:
            radial(cg, centre: c, radius: r, colors: [
                UIColor(hue: h, saturation: 0.3, brightness: 1, alpha: 0.22),
                UIColor(hue: h, saturation: 0.6, brightness: 1, alpha: 0),
            ])
            for _ in 0 ..< 60 {
                let a = random(&seed) * 2 * .pi
                let d = pow(random(&seed), 1.8) * r * 0.95
                let p = CGPoint(x: c.x + cos(a) * d, y: c.y + sin(a) * d)
                let s = max(1, r * (0.012 + 0.03 * random(&seed)))
                let tone = (h + (random(&seed) - 0.5) * 0.15 + 1).truncatingRemainder(dividingBy: 1)
                cg.setFillColor(UIColor(hue: tone, saturation: 0.25 * random(&seed), brightness: 1, alpha: 0.5 + 0.5 * random(&seed)).cgColor)
                cg.fillEllipse(in: CGRect(x: p.x - s, y: p.y - s, width: 2 * s, height: 2 * s))
            }
        }
    }

    // MARK: Pieces

    /// A lit sphere: light from the upper left, night side falling to black.
    private static func globe(_ cg: CGContext, centre c: CGPoint, r: CGFloat, hue h: CGFloat, saturation s: CGFloat, bands: Bool, seed: inout UInt64) {
        cg.saveGState()
        cg.addEllipse(in: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r))
        cg.clip()
        cg.setFillColor(UIColor(hue: h, saturation: s, brightness: 0.55, alpha: 1).cgColor)
        cg.fill(CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r))
        if bands {
            for _ in 0 ..< 6 {
                let y = c.y + (random(&seed) - 0.5) * 1.8 * r
                let height = r * (0.06 + 0.16 * random(&seed))
                let tone = (h + (random(&seed) - 0.5) * 0.08 + 1).truncatingRemainder(dividingBy: 1)
                cg.setFillColor(UIColor(hue: tone, saturation: s * 0.8, brightness: 0.4 + 0.5 * random(&seed), alpha: 0.35).cgColor)
                cg.fill(CGRect(x: c.x - r, y: y - height / 2, width: 2 * r, height: height))
            }
        }
        // Highlight, then the shadow side.
        radial(cg, centre: CGPoint(x: c.x - r * 0.4, y: c.y - r * 0.4), radius: r * 1.1, colors: [
            UIColor(white: 1, alpha: 0.38),
            UIColor(white: 1, alpha: 0),
        ])
        let shade = [UIColor(white: 0, alpha: 0).cgColor, UIColor(white: 0, alpha: 0.88).cgColor] as CFArray
        if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: shade, locations: [0.35, 1]) {
            cg.drawLinearGradient(gradient, start: CGPoint(x: c.x - r * 0.6, y: c.y - r * 0.6), end: CGPoint(x: c.x + r * 0.75, y: c.y + r * 0.75), options: [])
        }
        cg.restoreGState()
    }

    /// A planet's ring, flattened to an ellipse: the back half goes under
    /// the globe, the front half over it.
    private static func ring(_ cg: CGContext, centre c: CGPoint, r: CGFloat, hue h: CGFloat, front: Bool) {
        cg.saveGState()
        cg.clip(to: front
            ? CGRect(x: c.x - r * 3, y: c.y, width: r * 6, height: r * 3)
            : CGRect(x: c.x - r * 3, y: c.y - r * 3, width: r * 6, height: r * 3))
        for band in 0 ..< 4 {
            let reach = r * (1.35 + CGFloat(band) * 0.17)
            cg.setStrokeColor(UIColor(hue: (h + CGFloat(band) * 0.03).truncatingRemainder(dividingBy: 1), saturation: 0.35, brightness: 0.95, alpha: band == 1 ? 0.25 : 0.55).cgColor)
            cg.setLineWidth(r * 0.1)
            cg.strokeEllipse(in: CGRect(x: c.x - reach, y: c.y - reach * 0.3, width: reach * 2, height: reach * 0.6))
        }
        cg.restoreGState()
    }

    /// A black hole's accretion disc, seen nearly edge on.
    private static func disc(_ cg: CGContext, centre c: CGPoint, r: CGFloat, hue h: CGFloat, front: Bool) {
        cg.saveGState()
        cg.clip(to: front
            ? CGRect(x: c.x - r * 3, y: c.y, width: r * 6, height: r * 3)
            : CGRect(x: c.x - r * 3, y: c.y - r * 3, width: r * 6, height: r * 3))
        for band in 0 ..< 5 {
            let t = CGFloat(band) / 4
            let reach = r * (0.75 + t * 1.2)
            cg.setStrokeColor(UIColor(hue: (h + t * 0.05).truncatingRemainder(dividingBy: 1), saturation: 0.55 + t * 0.35, brightness: 1, alpha: 0.75 - t * 0.5).cgColor)
            cg.setLineWidth(r * 0.12)
            cg.strokeEllipse(in: CGRect(x: c.x - reach, y: c.y - reach * 0.16, width: reach * 2, height: reach * 0.32))
        }
        cg.restoreGState()
    }

    private static func radial(_ cg: CGContext, centre: CGPoint, radius: CGFloat, colors: [UIColor], locations: [CGFloat]? = nil) {
        guard let gradient = CGGradient(
            colorsSpace: CGColorSpaceCreateDeviceRGB(),
            colors: colors.map(\.cgColor) as CFArray,
            locations: locations
        ) else { return }
        cg.drawRadialGradient(gradient, startCenter: centre, startRadius: 0, endCenter: centre, endRadius: radius, options: [])
    }

    private static func random(_ seed: inout UInt64) -> CGFloat {
        seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return CGFloat(Double(seed >> 11) / Double(UInt64(1) << 53))
    }
}
