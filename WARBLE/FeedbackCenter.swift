import UIKit

@MainActor
final class FeedbackCenter {
    static let shared = FeedbackCenter()
    var hapticsEnabled = true

    // Kept alive and prepared. A cold generator can take tens of milliseconds
    // to spin the engine up, and a control tick that lands late reads as a
    // tick for whatever the thumb did next.
    // `.rigid` is a sharp click; `.soft` is a diffuse squish that a thumb
    // clamped to the glass mid-race does not reliably notice. Pads take the
    // click going down and a light `.soft` coming back up, so both edges of
    // a press land in the hand.
    private let controlTick = UIImpactFeedbackGenerator(style: .rigid)
    private let releaseTick = UIImpactFeedbackGenerator(style: .soft)
    private let detentTick = UIImpactFeedbackGenerator(style: .rigid)
    private let slam = UIImpactFeedbackGenerator(style: .heavy)
    private let selection = UISelectionFeedbackGenerator()

    private init() {
        controlTick.prepare()
        releaseTick.prepare()
        detentTick.prepare()
        slam.prepare()
        selection.prepare()
    }

    /// A flight-control pad took a press.
    func controlPressed() {
        guard hapticsEnabled else { return }
        controlTick.impactOccurred(intensity: 0.95)
        controlTick.prepare()
    }

    /// The thumb came off a flight-control pad. Lighter than the press so the
    /// two edges are tellable apart, and only on a real lift — a steering
    /// thumb sliding across the seam gets the press click alone, or holding
    /// a line would buzz.
    func controlReleased() {
        guard hapticsEnabled else { return }
        releaseTick.impactOccurred(intensity: 0.4)
        releaseTick.prepare()
    }

    /// The steering thumb reached the stop.
    func steeringStop() {
        guard hapticsEnabled else { return }
        detentTick.impactOccurred(intensity: 0.45)
        detentTick.prepare()
    }

    /// The pilot's ship met a rail. `severity` is 0 for a kiss off a warble
    /// and 1 for nose-first into it. Riding a rail is using it, not crashing:
    /// a glance is sparks and hot rail on screen and nothing in the hand.
    /// Only a genuine hit gets the clip and the slam.
    func railHit(severity: Double, positionX: Double) {
        guard severity > Self.impactSeverity else { return }
        SoundBank.shared.play(.offsideCyan, positionX: Float(positionX), volume: Float(0.45 + 0.55 * severity))
        guard hapticsEnabled else { return }
        slam.impactOccurred(intensity: 0.5 + 0.5 * severity)
        slam.prepare()
    }

    /// Rail-strike severity above which it is a crash rather than a ride.
    static let impactSeverity = 0.5

    /// Hull on hull, with the pilot's ship in it.
    func shipContact(severity: Double, positionX: Double) {
        SoundBank.shared.play(.offsideOrange, positionX: Float(positionX), volume: Float(0.4 + 0.6 * severity))
        guard hapticsEnabled else { return }
        slam.impactOccurred(intensity: 0.4 + 0.6 * severity)
        slam.prepare()
    }

    /// Menu selection or a lap banked: haptic only, no tone.
    func tap() {
        guard hapticsEnabled else { return }
        selection.selectionChanged()
        selection.prepare()
    }

    func win() {
        SoundBank.shared.play(.goal)
        guard hapticsEnabled else { return }
        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }

    func lose() {
        SpatialAudioCenter.shared.play(frequency: 180, duration: 0.3, positionX: 0)
        guard hapticsEnabled else { return }
        UINotificationFeedbackGenerator().notificationOccurred(.warning)
    }
}
