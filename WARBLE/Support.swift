import QuartzCore
import SwiftUI

/// A display link that hands its timestamp back on the main actor.
@MainActor
final class FrameDriver: NSObject {
    private let onFrame: @MainActor (CFTimeInterval) -> Void
    private var displayLink: CADisplayLink?

    init(onFrame: @escaping @MainActor (CFTimeInterval) -> Void) {
        self.onFrame = onFrame
    }

    func start() {
        let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        displayLink = link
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

struct CountdownView: View {
    let value: Int

    var body: some View {
        VStack(spacing: 8) {
            Text(value > 0 ? value.formatted() : "GO")
                .font(.system(size: 74, weight: .black, design: .rounded))
                .contentTransition(.numericText())
            Text("NO GRAVITY · NO GRIP")
                .font(.caption.monospaced().weight(.bold))
                .tracking(2)
                .foregroundStyle(.white.opacity(0.6))
        }
        .foregroundStyle(.white)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("countdown")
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
        }
    }
}
