import CoreText
import SpriteKit
import UIKit

/// The race stats painted into the scene between the sky and the road, so
/// the track and ships fly over them. It rides the camera, fixed to the glass.
@MainActor
final class BackdropStats {
    struct Reading: Equatable {
        var place: String?
        var field: String
        var placeTint: UIColor
        var lap: String
        var laps: String
        var speed: String
        var speedUnit: String
        var speedTint: UIColor
        var speedHeat: Double
        var clock: String
        var best: String
        var bestSet: Bool
    }

    /// Exo 2 Black Italic, pulled to full weight along its `wght` axis.
    static func font(_ size: CGFloat) -> UIFont {
        if let font = fonts[size] { return font }
        let font = blackFont(size)
        fonts[size] = font
        return font
    }

    private static var fonts: [CGFloat: UIFont] = [:]

    private static func blackFont(_ size: CGFloat) -> UIFont {
        guard let base = UIFont(name: "Exo2-Italic_Thin-Italic", size: size) else { return .systemFont(ofSize: size, weight: .black) }
        let wght = 0x7767_6874
        let black = base.fontDescriptor.addingAttributes([
            UIFontDescriptor.AttributeName(rawValue: kCTFontVariationAttribute as String): [wght: 900],
        ])
        return UIFont(descriptor: black, size: size)
    }

    /// The picture each texture was made from, so the 3D view can hang the
    /// same ones without reading a texture back off the GPU.
    static let images = NSMapTable<SKTexture, UIImage>.weakToStrongObjects()

    private static func texture(_ image: UIImage) -> SKTexture {
        let texture = SKTexture(image: image)
        images.setObject(image, forKey: texture)
        return texture
    }

    /// 5× the SwiftUI HUD's sizes, two stats to a row.
    static let scale: CGFloat = 5
    let node = SKNode()
    private let row = SKNode()
    private var columns: [Column] = []
    private var last: Reading?
    private var laidOut: (CGSize, Bool)?

    init() {
        node.zPosition = -4
        node.alpha = 0.3
        node.addChild(row)
        columns = (0 ..< 4).map { _ in Column(scale: Self.scale) }
        columns.forEach { row.addChild($0.node) }
        // Speed and the lap clock tick every frame: small and faint, so the
        // fast-changing numbers never pull the eye off the road.
        for column in columns[2...] {
            column.node.setScale(Self.ticking)
        }
    }

    static let grey = UIColor(white: 0.32, alpha: 1)

    /// The bottom row's size against position and lap.
    static let ticking: CGFloat = 0.5

    /// How far the stats lag the camera's pan: a hair, so they read as a
    /// distant hologram rather than glass, never as something close.
    static let parallax: CGFloat = 0.003

    func show(_ reading: Reading, size: CGSize, viewScale: CGFloat, pan: CGPoint) {
        let zoom = max(viewScale, 0.01)
        node.setScale(1 / zoom)
        node.position = CGPoint(x: -pan.x * Self.parallax / zoom, y: -pan.y * Self.parallax / zoom)
        guard reading != last || laidOut?.0 != size else { return }
        // Only the place number wears colour; everything else is a dark grey
        // that sits in the sky. Speed lifts toward its tint as it nears terminal.
        columns[0].node.isHidden = reading.place == nil
        if let place = reading.place {
            columns[0].set(value: place, suffix: reading.field, caption: "POSITION", ink: reading.placeTint, glow: reading.placeTint)
        }
        columns[1].set(value: reading.lap, suffix: reading.laps, caption: "LAP", ink: Self.grey, glow: nil)
        let heat = CGFloat(reading.speedHeat)
        columns[2].set(value: reading.speed, suffix: reading.speedUnit, caption: "SPEED",
                       ink: Self.grey.blended(with: reading.speedTint, heat), glow: heat > 0 ? reading.speedTint.withAlphaComponent(heat) : nil,
                       valueAlpha: 0.5 + 0.5 * heat)
        columns[3].set(value: reading.clock, suffix: "S", caption: reading.best.uppercased(), ink: Self.grey, glow: nil, valueAlpha: 0.5)
        last = reading
        if laidOut?.0 != size || laidOut?.1 != (reading.place != nil) {
            layout(size: size, withPlace: reading.place != nil)
        }
    }

    /// Columns are a fixed width (measured from wide templates), so digits
    /// ticking over never shove the row about.
    private func layout(size: CGSize, withPlace: Bool) {
        laidOut = (size, withPlace)
        // Two by two: position and lap over speed and the lap clock.
        let templates = ["P88", "8", "888", "88.88"]
        let tails = ["/88", "/88", "KM/H", "S"]
        let captions = ["POSITION", "LAP", "SPEED", "BEST LAP 88.88S"]
        // A column is as wide as its number or its caption, whichever is wider
        // ("BEST LAP --.--S" outruns the clock and ran off the glass).
        let widths = columns.indices.map {
            max(columns[$0].width(of: templates[$0]) + columns[$0].suffixWidth(of: tails[$0]), columns[$0].captionWidth(of: captions[$0]))
                * columns[$0].node.xScale
        }
        let gap = 14 * Self.scale
        let split = max(widths[0], widths[2]) + gap
        let rowHeight = 24 * Self.scale
        for (index, column) in columns.enumerated() {
            column.node.position = CGPoint(x: index % 2 == 0 ? 0 : split, y: index < 2 ? 0 : -rowHeight)
        }
        let width = split + max(widths[1], widths[3])
        let left = size.width * 0.09
        let fit = min(1, (size.width - left - 24) / max(width, 1), (size.height - 24) / (rowHeight + 34 * Self.scale))
        row.setScale(fit)
        row.position = CGPoint(x: -size.width / 2 + left, y: size.height / 2 - 12 - 26 * Self.scale * fit)
    }

    @MainActor private final class Column {
        let node = SKNode()
        /// The number, one sprite per character: the clock and speed change
        /// every frame, and repainting a texture each frame cost a third of the
        /// main thread (build 103, guests fell to a crawl). Glyphs are painted
        /// once and shared, so a new number only swaps textures.
        let value = SKNode()
        let suffix = SKSpriteNode()
        let caption = SKSpriteNode()
        let scale: CGFloat
        var valueSize: CGFloat = 24
        private struct State: Equatable {
            var value: String
            var suffix: String
            var caption: String
            var ink: UIColor
            var glow: UIColor?
            var valueAlpha: CGFloat
        }

        private struct GlyphKey: Hashable {
            var character: Character
            var pointSize: CGFloat
            var scale: CGFloat
            var inkRGBA: UInt32
            var glowRGBA: UInt32
        }

        private var glyphs: [SKSpriteNode] = []
        private var lastState: State?
        private var lastSuffix: String?
        private var lastCaption: String?

        init(scale: CGFloat) {
            self.scale = scale
            [value, suffix, caption].forEach(node.addChild)
            caption.position = CGPoint(x: 0, y: -10 * scale)
        }

        func set(value text: String, suffix tail: String, caption under: String, ink: UIColor, glow tint: UIColor?, valueAlpha: CGFloat = 1) {
            let next = State(value: text, suffix: tail, caption: under, ink: ink, glow: tint, valueAlpha: valueAlpha)
            guard next != lastState else { return }
            lastState = next
            let pointSize = valueSize * scale
            let inkRGBA = ink.rgbaBits
            let glowRGBA = tint?.rgbaBits ?? 0
            var x: CGFloat = 0
            for (index, character) in text.enumerated() {
                if index == glyphs.count {
                    let sprite = SKSpriteNode()
                    value.addChild(sprite)
                    glyphs.append(sprite)
                }
                let key = GlyphKey(character: character, pointSize: pointSize, scale: scale, inkRGBA: inkRGBA, glowRGBA: glowRGBA)
                let glyph = Self.glyph(for: key, ink: ink, glow: tint)
                let sprite = glyphs[index]
                sprite.isHidden = false
                if sprite.texture !== glyph.texture {
                    sprite.texture = glyph.texture
                    sprite.size = glyph.texture.size()
                    sprite.anchorPoint = glyph.anchor
                }
                sprite.position = CGPoint(x: x, y: 0)
                x += glyph.advance
            }
            for sprite in glyphs.dropFirst(text.count) { sprite.isHidden = true }
            value.alpha = valueAlpha
            let words = BackdropStats.grey.withAlphaComponent(0.7)
            if tail != lastSuffix {
                lastSuffix = tail
                paint(suffix, NSAttributedString(string: tail, attributes: [
                    .font: BackdropStats.font(13 * scale), .foregroundColor: words,
                ]))
            }
            suffix.position = CGPoint(x: x + scale, y: 0)
            if under != lastCaption {
                lastCaption = under
                paint(caption, NSAttributedString(string: under, attributes: [
                    .font: BackdropStats.font(9 * scale), .foregroundColor: words, .kern: 1.2 * scale,
                ]))
            }
        }

        private struct Glyph {
            let texture: SKTexture
            let anchor: CGPoint
            let advance: CGFloat
        }

        /// Every glyph in every ink it has been drawn in, shared by all columns.
        private static var glyphCache: [GlyphKey: Glyph] = [:]

        private static func glyph(for key: GlyphKey, ink: UIColor, glow tint: UIColor?) -> Glyph {
            if let glyph = glyphCache[key] { return glyph }
            // A coloured number glows; grey text has no glow at all, so it
            // reads as part of the sky rather than lit glass.
            var shadow: [NSAttributedString.Key: Any] = [:]
            if let tint {
                let glow = NSShadow()
                glow.shadowColor = tint.withAlphaComponent(0.4 * tint.cgColor.alpha)
                glow.shadowBlurRadius = 6 * key.scale
                glow.shadowOffset = .zero
                shadow[.shadow] = glow
            }
            let core = tint == nil ? ink : ink.blended(with: .black, 0.4)
            let big = BackdropStats.font(key.pointSize)
            let attributes = shadow.merging([
                .font: big, .foregroundColor: core, .strokeColor: core, .strokeWidth: -4,
            ]) { $1 }
            let text = NSAttributedString(string: String(key.character), attributes: attributes)
            let (image, anchor) = render(text)
            let glyph = Glyph(texture: BackdropStats.texture(image), anchor: anchor, advance: text.size().width)
            glyphCache[key] = glyph
            return glyph
        }

        /// Draws the text into an image with room round it for the glow, which
        /// an SKLabelNode crops to the glyph box (it read as a grey card).
        /// The anchor sits on the baseline at the text's left edge.
        private static func render(_ text: NSAttributedString) -> (UIImage, CGPoint) {
            let font = text.attribute(.font, at: 0, effectiveRange: nil) as? UIFont
            let pad = 14 * BackdropStats.scale
            let size = text.size()
            let canvas = CGSize(width: ceil(size.width + pad * 2), height: ceil(size.height + pad * 2))
            let image = UIGraphicsImageRenderer(size: canvas).image { _ in text.draw(at: CGPoint(x: pad, y: pad)) }
            return (image, CGPoint(x: pad / canvas.width, y: 1 - (pad + (font?.ascender ?? 0)) / canvas.height))
        }

        private func paint(_ sprite: SKSpriteNode, _ text: NSAttributedString) {
            guard text.length > 0 else {
                sprite.texture = nil
                sprite.size = .zero
                return
            }
            let (image, anchor) = Self.render(text)
            sprite.texture = BackdropStats.texture(image)
            sprite.size = image.size
            sprite.anchorPoint = anchor
        }

        func width(of template: String) -> CGFloat {
            (template as NSString).size(withAttributes: [.font: BackdropStats.font(valueSize * scale)]).width
        }

        func captionWidth(of template: String) -> CGFloat {
            (template as NSString).size(withAttributes: [.font: BackdropStats.font(9 * scale), .kern: 1.2 * scale]).width
        }

        func suffixWidth(of template: String) -> CGFloat {
            (template as NSString).size(withAttributes: [.font: BackdropStats.font(13 * scale)]).width + scale
        }
    }
}

private extension UIColor {
    var rgbaBits: UInt32 {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        getRed(&r, green: &g, blue: &b, alpha: &a)
        let rb = UInt32(max(0, min(255, (r * 255).rounded())))
        let gb = UInt32(max(0, min(255, (g * 255).rounded())))
        let bb = UInt32(max(0, min(255, (b * 255).rounded())))
        let ab = UInt32(max(0, min(255, (a * 255).rounded())))
        return (rb << 24) | (gb << 16) | (bb << 8) | ab
    }

    func blended(with other: UIColor, _ amount: CGFloat) -> UIColor {
        var (r1, g1, b1, a1, r2, g2, b2, a2) = (CGFloat(0), CGFloat(0), CGFloat(0), CGFloat(0), CGFloat(0), CGFloat(0), CGFloat(0), CGFloat(0))
        getRed(&r1, green: &g1, blue: &b1, alpha: &a1)
        other.getRed(&r2, green: &g2, blue: &b2, alpha: &a2)
        return UIColor(red: r1 + (r2 - r1) * amount, green: g1 + (g2 - g1) * amount, blue: b1 + (b2 - b1) * amount, alpha: 1)
    }
}
