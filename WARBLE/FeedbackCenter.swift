import UIKit

@MainActor
final class FeedbackCenter {
    static let shared = FeedbackCenter()
    var hapticsEnabled = true

    // Kept alive and prepared. A cold generator can take tens of milliseconds
    // to spin the engine up, and a control tick that lands late reads as a
    // tick for whatever the thumb did next.
    private let controlTick = UIImpactFeedbackGenerator(style: .soft)
    private let detentTick = UIImpactFeedbackGenerator(style: .rigid)
    private let glance = UIImpactFeedbackGenerator(style: .light)
    private let slam = UIImpactFeedbackGenerator(style: .heavy)

    private init() {
        controlTick.prepare()
        detentTick.prepare()
        glance.prepare()
        slam.prepare()
    }

    /// A flight-control pad took a press.
    func controlPressed() {
        guard hapticsEnabled else { return }
        controlTick.impactOccurred(intensity: 0.7)
        controlTick.prepare()
    }

    /// The steering thumb reached the stop.
    func steeringStop() {
        guard hapticsEnabled else { return }
        detentTick.impactOccurred(intensity: 0.45)
        detentTick.prepare()
    }

    /// The pilot's ship met a rail. `severity` is 0 for a kiss off a warble
    /// and 1 for nose-first into it: a glance is a light tick and no clip, so
    /// a rhythm section reads as rhythm rather than as a string of crashes.
    func railHit(severity: Double, positionX: Double) {
        if severity > 0.25 {
            SoundBank.shared.play(.offsideCyan, positionX: Float(positionX), volume: Float(0.45 + 0.55 * severity))
        }
        guard hapticsEnabled else { return }
        if severity > 0.25 {
            slam.impactOccurred(intensity: 0.5 + 0.5 * severity)
            slam.prepare()
        } else {
            glance.impactOccurred(intensity: 0.35 + severity)
            glance.prepare()
        }
    }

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
        UISelectionFeedbackGenerator().selectionChanged()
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
