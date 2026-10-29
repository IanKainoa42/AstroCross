import Observation
import SpriteKit
import SwiftUI

/// How the track's features are painted: a colour per feature and the
/// shape of a slope's marks, picked in the Style Sampler. Drawing only --
/// never read inside WARBLECore, so two boards with different looks still
/// race the same track. A feature with no pick wears its stock colour.
struct FeatureLook: Codable, Equatable {
    enum SlopeMarks: String, Codable, CaseIterable, Identifiable {
        case rings, chevrons, dots, stripes

        var id: Self { self }

        var title: String {
            switch self {
            case .rings: "Rings"
            case .chevrons: "Chevrons"
            case .dots: "Dots"
            case .stripes: "Stripes"
            }
        }
    }

    /// The colours on offer. A fixed set, so every pick stays bright enough
    /// to read on the road and none is a ship's exact colour.
    enum Swatch: String, Codable, CaseIterable, Identifiable {
        case violet, magenta, pink, red, orange, amber, yellow, lime, green, mint, cyan, sky, blue, white

        var id: Self { self }

        var rgb: (CGFloat, CGFloat, CGFloat) {
            switch self {
            case .violet: (0.72, 0.35, 1.0)
            case .magenta: (0.95, 0.30, 0.95)
            case .pink: (1.0, 0.45, 0.70)
            case .red: (1.0, 0.22, 0.20)
            case .orange: (1.0, 0.50, 0.15)
            case .amber: (1.0, 0.68, 0.15)
            case .yellow: (1.0, 0.92, 0.10)
            case .lime: (0.70, 1.0, 0.20)
            case .green: (0.40, 1.0, 0.50)
            case .mint: (0.35, 1.0, 0.78)
            case .cyan: (0.30, 0.95, 1.0)
            case .sky: (0.40, 0.72, 1.0)
            case .blue: (0.30, 0.45, 1.0)
            case .white: (0.92, 0.94, 1.0)
            }
        }

        var color: Color { Color(red: rgb.0, green: rgb.1, blue: rgb.2) }
    }

    enum Feature: String, Codable, CaseIterable, Identifiable {
        case road, rails, berm, hairpin, bank, inside, slope, bridge, kicker, teeth, jumps, island

        var id: Self { self }

        var title: String {
            switch self {
            case .road: "Road"
            case .rails: "Rails"
            case .berm: "Berms"
            case .hairpin: "Hairpin"
            case .bank: "Bank Turns"
            case .inside: "Inside Berms"
            case .slope: "Slopes"
            case .bridge: "Bridges"
            case .kicker: "Kickers"
            case .teeth: "Teeth"
            case .jumps: "Jumps"
            case .island: "Islands"
            }
        }

        /// What it wears with no pick: Ian's Look Lab picks (2026-10-21).
        var stock: SKColor {
            switch self {
            case .road: SKColor(hex: 0x232426)
            case .rails: SKColor(hex: 0x999B9E)
            case .berm: SKColor(hex: 0x421E67)
            // Hot orange, not the dusty violet of the Look Lab pick: the hill
            // must never read as a berm (Ian, 2026-10-29).
            case .hairpin: SKColor(hex: 0xFF7A1A)
            // Gold, a cousin of the hairpin's orange: the same U-turn, banked.
            case .bank: SKColor(hex: 0xFFD21A)
            case .inside: SKColor(hex: 0xB454CF)
            case .slope: SKColor(hex: 0x105AD1)
            case .bridge: SKColor(hex: 0xE580AC)
            case .kicker: SKColor(hex: 0x77D12E)
            case .teeth: SKColor(hex: 0xFF0059)
            case .jumps: SKColor(hex: 0x3FFDFA)
            case .island: SKColor(hex: 0x090420)
            }
        }

        /// How heavy its lines are drawn, against the old weights (Look Lab).
        var weight: CGFloat {
            switch self {
            case .berm: 1.45
            case .hairpin, .bank: 0.45
            case .inside: 0.5
            case .bridge: 1.85
            case .kicker: 1.25
            case .teeth: 0.4
            case .jumps: 1.15
            default: 1
            }
        }

        /// A swatch worn by this feature. The road, rails and islands are
        /// surfaces, so they only take the swatch's hue, dark; everything
        /// else wears it full.
        func tone(_ swatch: Swatch) -> SKColor {
            let (r, g, b) = swatch.rgb
            let full = SKColor(red: r, green: g, blue: b, alpha: 1)
            var hue: CGFloat = 0, saturation: CGFloat = 0, brightness: CGFloat = 0, alpha: CGFloat = 0
            full.getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &alpha)
            let grey = swatch == .white
            switch self {
            case .road: return SKColor(hue: hue, saturation: grey ? 0.05 : 0.45, brightness: 0.15, alpha: 1)
            case .rails: return SKColor(hue: hue, saturation: grey ? 0.03 : 0.25, brightness: 0.6, alpha: 1)
            case .island: return SKColor(hue: hue, saturation: grey ? 0.05 : 0.3, brightness: 0.28, alpha: 1)
            default: return full
            }
        }
    }

    /// A whole look in one tap.
    enum Preset: String, CaseIterable, Identifiable {
        case stock, neon, sunset, ice, mono

        var id: Self { self }

        var title: String {
            switch self {
            case .stock: "Stock"
            case .neon: "Neon"
            case .sunset: "Sunset"
            case .ice: "Ice"
            case .mono: "Mono"
            }
        }

        var look: FeatureLook {
            switch self {
            case .stock: FeatureLook()
            case .neon: FeatureLook(colours: [
                .road: .violet, .rails: .magenta, .berm: .magenta, .hairpin: .yellow, .bank: .mint, .inside: .cyan,
                .slope: .lime, .bridge: .sky, .kicker: .yellow, .teeth: .red, .jumps: .mint, .island: .violet,
            ], slopeMarks: .chevrons)
            case .sunset: FeatureLook(colours: [
                .road: .red, .rails: .orange, .berm: .pink, .hairpin: .amber, .bank: .yellow, .inside: .yellow,
                .slope: .orange, .bridge: .pink, .kicker: .amber, .teeth: .red, .jumps: .yellow, .island: .orange,
            ], slopeMarks: .stripes)
            case .ice: FeatureLook(colours: [
                .road: .blue, .rails: .sky, .berm: .sky, .hairpin: .white, .bank: .mint, .inside: .cyan,
                .slope: .mint, .bridge: .white, .kicker: .white, .teeth: .blue, .jumps: .mint, .island: .sky,
            ], slopeMarks: .dots)
            case .mono: FeatureLook(colours: [
                .road: .white, .rails: .white, .berm: .white, .hairpin: .white, .bank: .white, .inside: .white,
                .slope: .white, .bridge: .white, .kicker: .white, .teeth: .white, .jumps: .white, .island: .white,
            ], grid: false)
            }
        }
    }

    var colours: [Feature: Swatch] = [:]
    var slopeMarks: SlopeMarks = .rings
    /// The faint dot grid on the ground past the road. Off by default
    /// (Look Lab); a look stored with it on keeps it.
    var grid = false

    func colour(_ feature: Feature) -> SKColor {
        colours[feature].map(feature.tone) ?? feature.stock
    }

    /// What the swatch strip shows for a feature: its pick, or its stock colour.
    func swatchColor(_ feature: Feature) -> Color {
        Color(uiColor: colour(feature))
    }
}

/// The look as SpriteKit reads it: plain stored colours, swapped whole when
/// the look changes, so drawing a chunk costs no lookups. The scene reads
/// these at build time; a change rebuilds it (`TrackScene.restyle`).
enum FeatureInk {
    nonisolated(unsafe) private(set) static var look = FeatureLook()
    nonisolated(unsafe) private(set) static var road = FeatureLook.Feature.road.stock
    nonisolated(unsafe) private(set) static var rails = FeatureLook.Feature.rails.stock
    nonisolated(unsafe) private(set) static var berm = FeatureLook.Feature.berm.stock
    nonisolated(unsafe) private(set) static var hairpin = FeatureLook.Feature.hairpin.stock
    nonisolated(unsafe) private(set) static var bank = FeatureLook.Feature.bank.stock
    nonisolated(unsafe) private(set) static var inside = FeatureLook.Feature.inside.stock
    nonisolated(unsafe) private(set) static var slope = FeatureLook.Feature.slope.stock
    nonisolated(unsafe) private(set) static var bridge = FeatureLook.Feature.bridge.stock
    nonisolated(unsafe) private(set) static var kicker = FeatureLook.Feature.kicker.stock
    nonisolated(unsafe) private(set) static var teeth = FeatureLook.Feature.teeth.stock
    nonisolated(unsafe) private(set) static var jumps = FeatureLook.Feature.jumps.stock
    nonisolated(unsafe) private(set) static var island = FeatureLook.Feature.island.stock

    static func apply(_ new: FeatureLook) {
        look = new
        road = new.colour(.road)
        rails = new.colour(.rails)
        berm = new.colour(.berm)
        hairpin = new.colour(.hairpin)
        bank = new.colour(.bank)
        inside = new.colour(.inside)
        slope = new.colour(.slope)
        bridge = new.colour(.bridge)
        kicker = new.colour(.kicker)
        teeth = new.colour(.teeth)
        jumps = new.colour(.jumps)
        island = new.colour(.island)
    }

    /// How strongly glows and halos show, against the old look (Look Lab).
    static let glow: CGFloat = 0.35

    /// The same colour, lighter: a berm's lip over its bank.
    static func lifted(_ colour: SKColor, by amount: CGFloat = 0.15) -> SKColor {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        colour.getRed(&r, green: &g, blue: &b, alpha: &a)
        return SKColor(red: min(1, r + amount), green: min(1, g + amount), blue: min(1, b + amount), alpha: a)
    }
}

extension SKColor {
    convenience init(hex: UInt32) {
        self.init(
            red: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: 1
        )
    }
}

/// The pilot's chosen look, kept on the phone. Only a pick is ever stored:
/// an untouched look writes nothing, so a later change to a stock colour
/// reaches everyone who never picked.
@MainActor
@Observable
final class FeatureLookStore {
    static let shared = FeatureLookStore()
    private static let key = "warble.featureLook1"

    var look: FeatureLook {
        didSet {
            guard look != oldValue else { return }
            FeatureInk.apply(look)
            if look == FeatureLook() {
                UserDefaults.standard.removeObject(forKey: Self.key)
            } else if let data = try? JSONEncoder().encode(look) {
                UserDefaults.standard.set(data, forKey: Self.key)
            }
        }
    }

    private init() {
        let saved = UserDefaults.standard.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(FeatureLook.self, from: $0) }
        look = saved ?? FeatureLook()
        FeatureInk.apply(look)
    }
}
