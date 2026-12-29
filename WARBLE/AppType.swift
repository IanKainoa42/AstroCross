import SwiftUI
import UIKit

/// The app's two faces (Ian's pick off the menu look sheet, 2026-12-29):
/// Teko for the logo, headings, buttons and every figure; Barlow for
/// anything read as a sentence. Both SIL OFL, in `WARBLE/Fonts`.
enum AppType {
    /// Teko sets small for its point size: this keeps a heading the height
    /// the rounded system face had at the same number.
    static let displayScale: CGFloat = 1.22

    /// Teko along its weight axis (300...700).
    static func teko(_ size: CGFloat, weight: CGFloat = 600) -> UIFont {
        make(size, weight: weight)
    }

    static func barlow(_ size: CGFloat, weight: Font.Weight = .medium) -> UIFont {
        let name: String
        switch weight {
        case .regular, .light, .thin, .ultraLight: name = "Barlow-Regular"
        case .medium: name = "Barlow-Medium"
        case .semibold: name = "Barlow-SemiBold"
        default: name = "Barlow-Bold"
        }
        return UIFont(name: name, size: size) ?? .systemFont(ofSize: size, weight: .medium)
    }

    private static func make(_ size: CGFloat, weight: CGFloat) -> UIFont {
        let base = ["Teko-Light", "Teko-Regular", "Teko"].lazy.compactMap { UIFont(name: $0, size: size) }.first
        guard let base else { return .systemFont(ofSize: size, weight: .heavy) }
        let wght = 0x7767_6874
        let descriptor = base.fontDescriptor.addingAttributes([
            UIFontDescriptor.AttributeName(rawValue: kCTFontVariationAttribute as String): [wght: weight],
        ])
        return UIFont(descriptor: descriptor, size: size)
    }
}

extension Font {
    /// Headings, buttons, the logo. Teko past SemiBold clogs at label sizes.
    static func display(_ size: CGFloat, weight: CGFloat = 600) -> Font {
        Font(AppType.teko(size * AppType.displayScale, weight: min(weight, 600)))
    }

    /// Small capital labels and figures: Teko with digits that hold still.
    static func figure(_ size: CGFloat, weight: CGFloat = 600) -> Font {
        Font(AppType.teko(size * AppType.displayScale, weight: min(weight, 600))).monospacedDigit()
    }

    /// Sentences.
    static func text(_ size: CGFloat, _ weight: Font.Weight = .medium) -> Font {
        Font(AppType.barlow(size, weight: weight))
    }
}
