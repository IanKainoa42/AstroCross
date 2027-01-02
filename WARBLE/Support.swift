import QuartzCore
import SpriteKit
import SwiftUI
import UIKit
import WARBLECore

/// What this board's display can hold, for the online handshake. The agreed
/// match rate is the lowest of every board's ceiling (`OnlineFrameRate.agreed`).
enum DisplayCapability {
    /// `UIScreen.maximumFramesPerSecond` of the screen the game is on (60 on a
    /// non-ProMotion iPad however high a race asks; 120 on ProMotion).
    static var maximumFramesPerSecond: Int {
        let screen = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first?.screen
        return screen?.maximumFramesPerSecond ?? 60
    }

    /// The fastest match rate this board can hold right now: its panel's
    /// maximum, and 60 in Low Power Mode.
    static var ceiling: Int {
        OnlineFrameRate.deviceCeiling(
            maximumFramesPerSecond: maximumFramesPerSecond,
            lowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled
        )
    }
}

/// A display link that hands its timestamp back on the main actor.
@MainActor
final class FrameDriver: NSObject {
    private let onFrame: @MainActor (CFTimeInterval) -> Void
    private var displayLink: CADisplayLink?
    /// Full ProMotion in the race; cap at 60 on the pause card to save power.
    var racing = true { didSet { applyPreferredRate() } }
    /// Online: the match rate every board agreed (30/60/120), held as a fixed
    /// rate on every board, iPad included. `nil` is solo's ProMotion behaviour.
    var onlineRate: Int? { didSet { applyPreferredRate() } }
    /// The rate this board settled on, and whether Low Power Mode lowered
    /// it, each time it is applied.
    var onRateApplied: (@MainActor (_ rate: Int, _ lowPowered: Bool) -> Void)?

    init(onFrame: @escaping @MainActor (CFTimeInterval) -> Void) {
        self.onFrame = onFrame
    }

    func start() {
        let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
        link.add(to: .main, forMode: .common)
        displayLink = link
        applyPreferredRate()
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(powerStateChanged),
            name: .NSProcessInfoPowerStateDidChange,
            object: nil
        )
    }

    @objc private func powerStateChanged() {
        applyPreferredRate()
    }

    /// Re-read Low Power Mode after `start()` if the race loop is already running.
    func refreshPreferredRate() {
        applyPreferredRate()
    }

    private func applyPreferredRate() {
        guard let displayLink else { return }
        let lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        if let onlineRate {
            let rate = OnlineFrameRate.renderRate(
                agreed: OnlineFrameRate.effective(chosen: onlineRate, lowPowerMode: lowPower),
                displayMaximum: DisplayCapability.maximumFramesPerSecond
            )
            let fixed = Float(rate)
            displayLink.preferredFrameRateRange = CAFrameRateRange(minimum: fixed, maximum: fixed, preferred: fixed)
            displayLink.preferredFramesPerSecond = rate
            onRateApplied?(rate, rate < OnlineFrameRate.clamped(onlineRate))
            return
        }
        if !racing || lowPower {
            displayLink.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
        } else {
            // A minimum of 60 tells iOS it may hold ProMotion at 60 Hz for power.
            displayLink.preferredFrameRateRange = CAFrameRateRange(minimum: 120, maximum: 120, preferred: 120)
            displayLink.preferredFramesPerSecond = 120
        }
    }

    func stop() {
        NotificationCenter.default.removeObserver(self)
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

/// SpriteKit view that asks for ProMotion frame pacing on the render thread.
struct RaceSpriteView: UIViewRepresentable {
    var scene: SKScene
    /// Online: the host's rate, so SpriteKit draws no faster than the link.
    var onlineFrameRate: Int? = nil

    func makeUIView(context: Context) -> SKView {
        let view = SKView()
        view.ignoresSiblingOrder = true
        view.isPaused = false
        applyFrameRate(to: view)
        view.presentScene(scene)
        return view
    }

    func updateUIView(_ view: SKView, context: Context) {
        applyFrameRate(to: view)
        if view.scene !== scene {
            view.presentScene(scene)
        }
    }

    private func applyFrameRate(to view: SKView) {
        if let onlineFrameRate {
            view.preferredFramesPerSecond = OnlineFrameRate.renderRate(
                agreed: OnlineFrameRate.effective(
                    chosen: onlineFrameRate,
                    lowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled
                ),
                displayMaximum: DisplayCapability.maximumFramesPerSecond
            )
        } else if ProcessInfo.processInfo.isLowPowerModeEnabled {
            view.preferredFramesPerSecond = 60
        } else {
            view.preferredFramesPerSecond = 120
        }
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
                    .font(.text(12))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
