import UIKit
import WARBLECore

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
    // A rail clip is a thing that happens all race. It gets a duller, lighter
    // voice than `slam` so it never shouts over a pad press -- the press is
    // the one the thumb is asking about.
    private let scuff = UIImpactFeedbackGenerator(style: .medium)
    private let selection = UISelectionFeedbackGenerator()

    private init() {
        controlTick.prepare()
        releaseTick.prepare()
        detentTick.prepare()
        slam.prepare()
        scuff.prepare()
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
    /// Only a genuine hit gets the clip.
    ///
    /// The hand and the screen disagree on purpose. The screen still answers
    /// to `severity`; the hand answers to the angle of attack, and only in
    /// the band around 45 degrees. That is the clip that costs you the
    /// corner and is worth feeling. Running parallel is a ride, and going
    /// square in is a stop you can already see -- neither needs the hand.
    func railHit(severity: Double, angle: Double, positionX: Double) {
        if severity > Self.impactSeverity {
            // Hard impact
            SoundBank.shared.play(.railScrape, positionX: Float(positionX), volume: Float(0.45 + 0.55 * severity))
            guard hapticsEnabled else { return }
            let band = Self.strikeBand(angle: angle)
            if band > 0 {
                slam.impactOccurred(intensity: (0.4 + 0.6 * severity) * band)
                slam.prepare()
            }
        } else if severity > 0.15 {
            // Shallow graze
            SoundBank.shared.play(.railScrape, positionX: Float(positionX), volume: Float(0.1 + 0.3 * severity))
            // The settings' Glance Haptics slider; 0 leaves glances silent
            // in the hand.
            let strength = UserDefaults.standard.object(forKey: "glanceHaptics") as? Double ?? PreferenceDefaults.glanceHaptics
            guard hapticsEnabled, strength > 0 else { return }
            scuff.impactOccurred(intensity: min(1, (0.2 + 0.3 * severity) * strength))
            scuff.prepare()
        }
    }

    /// How much of the hand a rail strike earns, from the sine of its
    /// incidence off the rail. Full at `strikeBandCenter`, fading to nothing
    /// `strikeBandWidth` either side of it.
    static func strikeBand(angle: Double) -> Double {
        let degrees = asin(min(1, max(0, angle))) * 180 / .pi
        return max(0, 1 - abs(degrees - strikeBandCenter) / strikeBandWidth)
    }

    /// The angle of attack a rail clip is felt at, in degrees off the rail.
    static let strikeBandCenter = 45.0
    static let strikeBandWidth = 20.0

    /// Rail-strike severity above which it is a crash rather than a ride.
    /// Screen only -- the hand goes by `strikeBand(angle:)`.
    static let impactSeverity = 0.5

    private var lastRidge = 0.0
    /// Riding the cyan inside berm: a run of firm ticks, faster and harder
    /// the more berm and speed, so the ridge is felt through the hull.
    func ridgeBump(strength: Double) {
        guard hapticsEnabled, strength > 0.05 else { return }
        let now = CACurrentMediaTime()
        guard now - lastRidge > 0.09 - 0.04 * min(1, strength) else { return }
        lastRidge = now
        detentTick.impactOccurred(intensity: min(1, 0.45 + 0.55 * strength))
        detentTick.prepare()
    }

    /// Hull damage tick from the HUD (distinct from a wall strike).
    func damageTaken() {
        guard hapticsEnabled else { return }
        controlTick.impactOccurred(intensity: 0.72)
        controlTick.prepare()
    }

    /// Hull on hull, with the pilot's ship in it.
    func shipContact(severity: Double, positionX: Double) {
        SoundBank.shared.play(.impactThud, positionX: Float(positionX), volume: Float(0.4 + 0.6 * severity))
        guard hapticsEnabled else { return }
        slam.impactOccurred(intensity: 0.4 + 0.6 * severity)
        slam.prepare()
    }

    private var shiftTicks: Task<Void, Never>?
    /// A gear went in: as many firm clicks as the gear's number, so the hand
    /// can count it. A perfect shift lands the first as a thump.
    func gearShift(to gear: Int, grade: ShiftGrade) {
        guard hapticsEnabled else { return }
        shiftTicks?.cancel()
        shiftTicks = Task { @MainActor in
            for click in 0 ..< gear {
                if click > 0 { try? await Task.sleep(for: .milliseconds(65)) }
                guard !Task.isCancelled else { return }
                let tick = click == 0 && grade == .perfect ? slam : controlTick
                tick.impactOccurred(intensity: 1)
                tick.prepare()
            }
        }
    }

    /// Menu selection or a lap banked: haptic only, no tone.
    func tap() {
        guard hapticsEnabled else { return }
        selection.selectionChanged()
        selection.prepare()
    }

    /// The clock runs up to full speed on a sprint straight: one firm kick.
    func sprint() {
        guard hapticsEnabled else { return }
        slam.impactOccurred(intensity: 0.7)
        slam.prepare()
    }

    /// A start light: a firm tick for 3, 2, 1 and a full thump for GO.
    func startLight(go: Bool) {
        guard hapticsEnabled else { return }
        slam.impactOccurred(intensity: go ? 1 : 0.55)
        slam.prepare()
    }

    func win() {
        SoundBank.shared.play(.chime)
        guard hapticsEnabled else { return }
        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }

    func lose() {
        SpatialAudioCenter.shared.play(frequency: 180, duration: 0.3, positionX: 0)
        guard hapticsEnabled else { return }
        UINotificationFeedbackGenerator().notificationOccurred(.warning)
    }
}
