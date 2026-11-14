import QuartzCore
import SwiftUI

/// A display link that hands its timestamp back on the main actor.
@MainActor
final class FrameDriver: NSObject {
    private let onFrame: @MainActor (CFTimeInterval) -> Void
    private var displayLink: CADisplayLink?
    /// Full ProMotion in the race; cap at 60 on the pause card to save power.
    var racing = true { didSet { applyPreferredRate() } }

    init(onFrame: @escaping @MainActor (CFTimeInterval) -> Void) {
        self.onFrame = onFrame
    }

    func start() {
        let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
        link.add(to: .main, forMode: .common)
        displayLink = link
        applyPreferredRate()
    }

    private func applyPreferredRate() {
        guard let displayLink else { return }
        displayLink.preferredFrameRateRange = racing
            ? CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
            : CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
    }

    func stop() {
        displayLink?.invalidate()
        displayLink = nil
    }

    @objc private func tick(_ link: CADisplayLink) {
        onFrame(link.timestamp)
    }
}

/// Where the pads live. In landscape the outer fifth of each side is thumb
/// territory; the track camera still draws under it, but the pads lay
/// themselves out against this box so a thumb never has to reach into the
/// middle of the screen.
enum ArenaLayout {
    static let controlMarginFraction: CGFloat = 0.20

    /// Centred on the origin, like the scene.
    static func arenaRect(in size: CGSize) -> CGRect {
        let inset = min(size.width, size.height) * 0.055
        let side = size.width > size.height ? max(inset, size.width * controlMarginFraction) : inset
        let width = max(1, size.width - side * 2)
        let height = max(1, size.height - inset * 2)
        return CGRect(x: -width / 2, y: -height / 2, width: width, height: height)
    }

    /// A window at least this tall (its short side, in landscape) is a slab
    /// held in two hands -- an iPad, or an iPhone Duo opened out -- and gets
    /// the corner stations; anything shorter (every phone, the Duo closed)
    /// is gripped with the thumbs in the lower corners. iPad mini is 744,
    /// the Duo's inner display 669, its outer 466, the largest phone 440.
    static let stationHeight: CGFloat = 600

    /// Which grip the circuit gets. Read off the window, never the idiom:
    /// a Duo is one idiom with two grips and changes between them when it
    /// folds, and Apple's foldable guidance retires idiom-driven layout.
    /// A Mac window keeps the stations whatever its size, as it always has.
    static func holdsLikeAPad(_ window: CGSize) -> Bool {
        #if targetEnvironment(macCatalyst)
        return true
        #else
        return min(window.width, window.height) >= stationHeight
        #endif
    }

    /// The arena box in global coordinates, for a `GeometryReader`.
    @MainActor
    static func arenaFrame(in geometry: GeometryProxy) -> CGRect {
        let window = TouchControls.windowFrame(in: geometry)
        let rect = arenaRect(in: window.size)
        return CGRect(
            x: window.midX + rect.minX,
            y: window.midY + rect.minY,
            width: rect.width,
            height: rect.height
        )
    }
}

struct TuningSlider: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double
    var readout: (Double) -> String = {
        $0.formatted(.number.precision(.fractionLength(2)))
    }
    /// One line under the slider saying what it changes.
    var detail: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(title)
                Spacer()
                Text(readout(value))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            Slider(value: $value, in: range, step: step)
                .accessibilityLabel(title)
                .accessibilityValue(readout(value))
                .accessibilityHint(detail ?? "")
            if let detail {
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
