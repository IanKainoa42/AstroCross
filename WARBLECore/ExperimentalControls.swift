import Foundation

// MARK: - Actions & layout

/// Player-facing bindings the experimental layout can assign.
public enum ExperimentalControlAction: String, Codable, CaseIterable, Sendable {
    case steerLeft
    case steerRight
    case thrust
    case fire
    case rope
    case gearUp
    case gearDown
    /// No dedicated special in sim yet; the app shows feedback when this fires.
    case special
}

public enum ExperimentalControlZone: String, Codable, CaseIterable, Sendable {
    case left
    case right
}

/// Every gesture slot Ian can wire to an action in settings.
public enum ExperimentalGestureSlot: String, Codable, CaseIterable, Sendable, Identifiable {
    case stickSteerLeft
    case stickSteerRight
    case stickThrust
    case holdDown
    case holdUp
    case holdLeft
    case holdRight
    case flickUp
    case flickDown
    case flickLeft
    case flickRight
    case flickUpLeft
    case flickUpRight
    case flickDownLeft
    case flickDownRight
    case tap
    case doubleTap
    case sequenceDownUp
    case quarterCircleForward
    case quarterCircleBack
    case halfCircleForward
    case halfCircleBack
    case fullCircle

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .stickSteerLeft: "Stick left"
        case .stickSteerRight: "Stick right"
        case .stickThrust: "Stick up (thrust)"
        case .holdDown: "Hold down"
        case .holdUp: "Hold up"
        case .holdLeft: "Hold left"
        case .holdRight: "Hold right"
        case .flickUp: "Flick up"
        case .flickDown: "Flick down"
        case .flickLeft: "Flick left"
        case .flickRight: "Flick right"
        case .flickUpLeft: "Flick up-left"
        case .flickUpRight: "Flick up-right"
        case .flickDownLeft: "Flick down-left"
        case .flickDownRight: "Flick down-right"
        case .tap: "Single tap"
        case .doubleTap: "Double tap"
        case .sequenceDownUp: "Down then up"
        case .quarterCircleForward: "Quarter circle (↘→)"
        case .quarterCircleBack: "Quarter circle (↙←)"
        case .halfCircleForward: "Half circle (↓↘→↑)"
        case .halfCircleBack: "Half circle (↑↖←↓)"
        case .fullCircle: "Full circle"
        }
    }

    public var zoneHint: ExperimentalControlZone? {
        switch self {
        case .stickSteerLeft, .stickSteerRight, .stickThrust: nil
        default: nil
        }
    }

    public static var stickSlots: [ExperimentalGestureSlot] {
        [.stickSteerLeft, .stickSteerRight, .stickThrust]
    }

    public static var gestureOnlySlots: [ExperimentalGestureSlot] {
        allCases.filter { !stickSlots.contains($0) }
    }
}

public struct ExperimentalZoneBindings: Codable, Equatable, Sendable {
    public var map: [String: ExperimentalControlAction]

    public init(map: [ExperimentalGestureSlot: ExperimentalControlAction] = [:]) {
        self.map = Dictionary(uniqueKeysWithValues: map.map { ($0.key.rawValue, $0.value) })
    }

    public subscript(slot: ExperimentalGestureSlot) -> ExperimentalControlAction? {
        get { map[slot.rawValue] }
        set {
            if let newValue {
                map[slot.rawValue] = newValue
            } else {
                map.removeValue(forKey: slot.rawValue)
            }
        }
    }
}

public struct ExperimentalControlTuning: Codable, Equatable, Sendable {
    /// Virtual stick radius in points; deflection is measured against this.
    public var stickRadiusPoints: Double
    /// Minimum flick speed (points per second) to count as a flick.
    public var flickSpeedPointsPerSecond: Double
    /// Hold must sit in a direction wedge this many seconds.
    public var holdSeconds: Double
    /// Max movement for a tap (fraction of stick radius).
    public var tapMovementFraction: Double
    /// Window between taps for double-tap (seconds).
    public var doubleTapWindowSeconds: Double
    /// Single-tap waits this long before arming, so a double can cancel it.
    public var singleTapDelaySeconds: Double
    /// Angular tolerance for circle gestures (radians).
    public var circleAngleTolerance: Double

    public static let defaults = ExperimentalControlTuning(
        stickRadiusPoints: 72,
        flickSpeedPointsPerSecond: 520,
        holdSeconds: 0.12,
        tapMovementFraction: 0.22,
        doubleTapWindowSeconds: 0.32,
        singleTapDelaySeconds: 0.18,
        circleAngleTolerance: 0.55
    )
}

public struct ExperimentalControlLayout: Codable, Equatable, Sendable {
    public var left: ExperimentalZoneBindings
    public var right: ExperimentalZoneBindings
    public var tuning: ExperimentalControlTuning

    public init(
        left: ExperimentalZoneBindings = .init(),
        right: ExperimentalZoneBindings = .init(),
        tuning: ExperimentalControlTuning = .defaults
    ) {
        self.left = left
        self.right = right
        self.tuning = tuning
    }
}

// MARK: - Presets

public enum ExperimentalControlPreset: String, CaseIterable, Sendable {
    case classicPads
    case leftStickThrust
    case rightHoldThrust

    public var title: String {
        switch self {
        case .classicPads: "Classic-style (right hold = gas)"
        case .leftStickThrust: "Left stick gas (push up)"
        case .rightHoldThrust: "Right hold down = gas"
        }
    }

    public func layout() -> ExperimentalControlLayout {
        switch self {
        case .classicPads:
            var left = ExperimentalZoneBindings()
            left[.stickSteerLeft] = .steerLeft
            left[.stickSteerRight] = .steerRight
            var right = ExperimentalZoneBindings()
            right[.holdDown] = .thrust
            right[.flickUp] = .fire
            right[.flickLeft] = .rope
            right[.flickRight] = .rope
            right[.tap] = .gearUp
            right[.doubleTap] = .gearDown
            right[.sequenceDownUp] = .special
            right[.fullCircle] = .special
            return ExperimentalControlLayout(left: left, right: right)
        case .leftStickThrust:
            var left = ExperimentalZoneBindings()
            left[.stickSteerLeft] = .steerLeft
            left[.stickSteerRight] = .steerRight
            left[.stickThrust] = .thrust
            left[.tap] = .gearUp
            left[.doubleTap] = .gearDown
            var right = ExperimentalZoneBindings()
            right[.flickUp] = .fire
            right[.flickLeft] = .rope
            right[.flickRight] = .rope
            right[.quarterCircleForward] = .special
            right[.halfCircleForward] = .special
            right[.sequenceDownUp] = .special
            return ExperimentalControlLayout(left: left, right: right)
        case .rightHoldThrust:
            var left = ExperimentalZoneBindings()
            left[.stickSteerLeft] = .steerLeft
            left[.stickSteerRight] = .steerRight
            var right = ExperimentalZoneBindings()
            right[.holdDown] = .thrust
            right[.flickUp] = .fire
            right[.flickDownLeft] = .rope
            right[.flickDownRight] = .rope
            right[.tap] = .gearUp
            right[.doubleTap] = .gearDown
            right[.quarterCircleBack] = .special
            return ExperimentalControlLayout(left: left, right: right)
        }
    }
}

// MARK: - Conflict warnings

public struct ExperimentalBindingConflict: Equatable, Sendable {
    public var zone: ExperimentalControlZone
    public var slots: [ExperimentalGestureSlot]
    public var action: ExperimentalControlAction
    public var message: String
}

public enum ExperimentalBindingValidator {
    public static func conflicts(in layout: ExperimentalControlLayout) -> [ExperimentalBindingConflict] {
        var found: [ExperimentalBindingConflict] = []
        for zone in ExperimentalControlZone.allCases {
            let bindings = zone == .left ? layout.left : layout.right
            var byAction: [ExperimentalControlAction: [ExperimentalGestureSlot]] = [:]
            for slot in ExperimentalGestureSlot.allCases {
                guard let action = bindings[slot] else { continue }
                byAction[action, default: []].append(slot)
            }
            for (action, slots) in byAction where slots.count > 1 {
                let steerOverlap = action == .steerLeft || action == .steerRight
                let thrustOverlap = action == .thrust && slots.contains(where: { ExperimentalGestureSlot.stickSlots.contains($0) || $0 == .holdDown || $0 == .holdUp })
                if steerOverlap || thrustOverlap || slots.count > 2 {
                    let names = slots.map(\.displayName).joined(separator: ", ")
                    found.append(ExperimentalBindingConflict(
                        zone: zone,
                        slots: slots,
                        action: action,
                        message: "\(zone.rawValue.capitalized): \(names) all map to \(action.rawValue)."
                    ))
                }
            }
        }
        return found
    }
}

// MARK: - Geometry helpers

public enum ExperimentalCardinal: Sendable, Equatable {
    case up, down, left, right, upLeft, upRight, downLeft, downRight, neutral

    public static func from(dx: Double, dy: Double, dead: Double = 0.28) -> ExperimentalCardinal {
        let m = hypot(dx, dy)
        guard m >= dead else { return .neutral }
        let angle = atan2(dy, dx)
        let oct = (angle + .pi) / (.pi / 4)
        let bucket = Int((oct.rounded())) % 8
        switch bucket {
        case 0: return .left
        case 1: return .upLeft
        case 2: return .up
        case 3: return .upRight
        case 4: return .right
        case 5: return .downRight
        case 6: return .down
        default: return .downLeft
        }
    }

    public var flickSlot: ExperimentalGestureSlot? {
        switch self {
        case .up: .flickUp
        case .down: .flickDown
        case .left: .flickLeft
        case .right: .flickRight
        case .upLeft: .flickUpLeft
        case .upRight: .flickUpRight
        case .downLeft: .flickDownLeft
        case .downRight: .flickDownRight
        case .neutral: nil
        }
    }

    public var holdSlot: ExperimentalGestureSlot? {
        switch self {
        case .down: .holdDown
        case .up: .holdUp
        case .left: .holdLeft
        case .right: .holdRight
        default: nil
        }
    }
}

// MARK: - Touch engine

public struct ExperimentalTouchPoint: Equatable, Sendable {
    public var x: Double
    public var y: Double
    public var time: Double
}

public enum ExperimentalRecognizedGesture: String, Sendable, Equatable {
    case flick
    case hold
    case tap
    case doubleTap
    case sequenceDownUp
    case quarterCircleForward
    case quarterCircleBack
    case halfCircleForward
    case halfCircleBack
    case fullCircle
}

public struct ExperimentalZoneFrameOutput: Sendable {
    public var stickNX: Double
    public var stickNY: Double
    public var steerTorque: Double
    public var thrustHeld: Bool
    public var firePulse: Bool
    public var ropePulse: Bool
    public var ropeHeld: Bool
    public var gearStep: Int
    public var specialPulse: Bool
    public var lastGesture: (ExperimentalGestureSlot, ExperimentalRecognizedGesture)?
}

public struct ExperimentalControlFrameOutput: Sendable {
    public var torque: Double
    public var thrust: Bool
    public var fire: Bool
    public var rope: Bool
    public var gearStep: Int
    public var specialPulse: Bool
    public var debugLabel: String?
    public var left: ExperimentalZoneFrameOutput
    public var right: ExperimentalZoneFrameOutput
}

/// One invisible stick per screen half.
public struct ExperimentalZoneEngine: Sendable {
    public private(set) var active: Bool
    public private(set) var anchorX: Double
    public private(set) var anchorY: Double
    public private(set) var fingerX: Double
    public private(set) var fingerY: Double
    private var lastTime: Double
    private var holdCardinal: ExperimentalCardinal?
    private var holdBeganAt: Double
    private var path: [ExperimentalTouchPoint]
    private var flickArmed: Bool
    private var lastTapEndedAt: Double?
    private var pendingSingleTap: Bool
    private var singleTapFireAt: Double?
    private var sequenceStart: ExperimentalCardinal?
    private var consumedSlots: Set<ExperimentalGestureSlot>
    private var cumulativeAngle: Double
    private var angleCardinals: [ExperimentalCardinal]

    public init() {
        active = false
        anchorX = 0
        anchorY = 0
        fingerX = 0
        fingerY = 0
        lastTime = 0
        holdCardinal = nil
        holdBeganAt = 0
        path = []
        flickArmed = true
        lastTapEndedAt = nil
        pendingSingleTap = false
        singleTapFireAt = nil
        sequenceStart = nil
        consumedSlots = []
        cumulativeAngle = 0
        angleCardinals = []
    }

    public mutating func begin(x: Double, y: Double, time: Double, doubleTapWindow: Double = 0.32) {
        doubleTapPending = {
            if let last = lastTapEndedAt, time - last <= doubleTapWindow { return true }
            return false
        }()
        active = true
        anchorX = x
        anchorY = y
        fingerX = x
        fingerY = y
        lastTime = time
        holdCardinal = nil
        holdBeganAt = time
        path = [ExperimentalTouchPoint(x: 0, y: 0, time: time)]
        flickArmed = true
        sequenceStart = nil
        consumedSlots = []
        cumulativeAngle = 0
        angleCardinals = []
        pendingSingleTap = false
        singleTapFireAt = nil
    }

    private var doubleTapPending = false

    public mutating func move(x: Double, y: Double, time: Double) {
        guard active else { return }
        fingerX = x
        fingerY = y
        let dt = max(1e-4, time - lastTime)
        let dx = x - anchorX
        let dy = y - anchorY
        let prev = path.last
        path.append(ExperimentalTouchPoint(x: dx, y: dy, time: time))
        if path.count > 48 { path.removeFirst(path.count - 48) }
        if let prev {
            let pdx = dx - prev.x
            let pdy = dy - prev.y
            if hypot(pdx, pdy) > 2 {
                let a0 = atan2(prev.y, prev.x)
                let a1 = atan2(dy, dx)
                var delta = a1 - a0
                while delta > .pi { delta -= 2 * .pi }
                while delta < -.pi { delta += 2 * .pi }
                cumulativeAngle += delta
                let card = ExperimentalCardinal.from(dx: pdx, dy: pdy, dead: 0.15)
                if card != .neutral, angleCardinals.last != card {
                    angleCardinals.append(card)
                    if angleCardinals.count > 12 { angleCardinals.removeFirst() }
                }
            }
        }
        _ = dt
        lastTime = time
    }

    public mutating func end(time: Double) {
        guard active else { return }
        active = false
        let dx = fingerX - anchorX
        let dy = fingerY - anchorY
        let moved = hypot(dx, dy) / (tuningRadiusFallback)
        lastTime = time
        if moved < 0.22 {
            pendingSingleTap = true
            singleTapFireAt = time + 0.18
            lastTapEndedAt = time
        } else {
            pendingSingleTap = false
            singleTapFireAt = nil
        }
        holdCardinal = nil
        flickArmed = true
    }

    private var tuningRadiusFallback: Double { 72 }

    public mutating func cancel() {
        active = false
        holdCardinal = nil
        pendingSingleTap = false
        singleTapFireAt = nil
    }

    public func stickNormalized(radius: Double) -> (x: Double, y: Double) {
        guard radius > 0 else { return (0, 0) }
        let dx = (fingerX - anchorX) / radius
        let dy = -(fingerY - anchorY) / radius
        let m = hypot(dx, dy)
        if m <= 1 { return (dx, dy) }
        return (dx / m, dy / m)
    }

    public mutating func frame(
        bindings: ExperimentalZoneBindings,
        tuning: ExperimentalControlTuning,
        time: Double
    ) -> ExperimentalZoneFrameOutput {
        var out = ExperimentalZoneFrameOutput(
            stickNX: 0,
            stickNY: 0,
            steerTorque: 0,
            thrustHeld: false,
            firePulse: false,
            ropePulse: false,
            ropeHeld: false,
            gearStep: 0,
            specialPulse: false,
            lastGesture: nil
        )
        let radius = tuning.stickRadiusPoints
        let stick = stickNormalized(radius: radius)
        out.stickNX = stick.x
        out.stickNY = stick.y

        if bindings[.stickSteerLeft] != nil || bindings[.stickSteerRight] != nil {
            let analog = max(-1, min(1, stick.x))
            if abs(analog) > 0.12 {
                out.steerTorque = analog
                if analog < 0, bindings[.stickSteerLeft] != nil {
                    apply(bindings[.stickSteerLeft], to: &out, slot: .stickSteerLeft, kind: .hold)
                }
                if analog > 0, bindings[.stickSteerRight] != nil {
                    apply(bindings[.stickSteerRight], to: &out, slot: .stickSteerRight, kind: .hold)
                }
            }
        }
        if bindings[.stickThrust] != nil, stick.y > 0.35 {
            apply(bindings[.stickThrust], to: &out, slot: .stickThrust, kind: .hold)
            out.thrustHeld = true
        }
        out.steerTorque = max(-1, min(1, out.steerTorque))

        guard active else {
            if let fireAt = singleTapFireAt, pendingSingleTap, time >= fireAt {
                if let action = bindings[.tap] {
                    applyAction(action, to: &out, pulse: true)
                    out.lastGesture = (.tap, .tap)
                }
                pendingSingleTap = false
                singleTapFireAt = nil
            }
            return out
        }

        if doubleTapPending, let action = bindings[.doubleTap] {
            doubleTapPending = false
            pendingSingleTap = false
            singleTapFireAt = nil
            applyAction(action, to: &out, pulse: true)
            out.lastGesture = (.doubleTap, .doubleTap)
        }

        let dx = fingerX - anchorX
        let dy = fingerY - anchorY
        let screenDy = dy
        let card = ExperimentalCardinal.from(dx: dx, dy: screenDy)

        if let holdSlot = card.holdSlot, let action = bindings[holdSlot] {
            apply(action, to: &out, slot: holdSlot, kind: .hold)
            out.lastGesture = (holdSlot, .hold)
        }

        if flickArmed, path.count >= 2 {
            let last = path[path.count - 1]
            let prev = path[path.count - 2]
            let dt = max(1e-4, last.time - prev.time)
            let vx = (last.x - prev.x) / dt
            let vy = (last.y - prev.y) / dt
            let speed = hypot(vx, vy)
            if speed < tuning.flickSpeedPointsPerSecond * 0.35 {
                flickArmed = true
            }
            if flickArmed, speed >= tuning.flickSpeedPointsPerSecond {
                let flickCard = ExperimentalCardinal.from(dx: vx, dy: vy, dead: 0.2)
                if let slot = flickCard.flickSlot, let action = bindings[slot] {
                    apply(action, to: &out, slot: slot, kind: .flick)
                    out.lastGesture = (slot, .flick)
                    flickArmed = false
                }
            }
        }

        if let seq = detectSequence(bindings: bindings), !consumedSlots.contains(seq.slot) {
            consumedSlots.insert(seq.slot)
            apply(seq.action, to: &out, slot: seq.slot, kind: .sequenceDownUp)
            out.lastGesture = (seq.slot, .sequenceDownUp)
            angleCardinals.removeAll()
        }

        if let circle = detectCircle(bindings: bindings, tuning: tuning), !consumedSlots.contains(circle.slot) {
            consumedSlots.insert(circle.slot)
            apply(circle.action, to: &out, slot: circle.slot, kind: circle.kind)
            out.lastGesture = (circle.slot, circle.kind)
            cumulativeAngle = 0
            angleCardinals.removeAll()
        }

        return out
    }

    private struct SequenceHit {
        var slot: ExperimentalGestureSlot
        var action: ExperimentalControlAction
    }

    private struct CircleHit {
        var slot: ExperimentalGestureSlot
        var action: ExperimentalControlAction
        var kind: ExperimentalRecognizedGesture
    }

    private func detectSequence(bindings: ExperimentalZoneBindings) -> SequenceHit? {
        guard let action = bindings[.sequenceDownUp] else { return nil }
        let cards = angleCardinals
        guard cards.count >= 2 else { return nil }
        for i in 0 ..< cards.count - 1 {
            if cards[i] == .down, cards[i + 1] == .up {
                return SequenceHit(slot: .sequenceDownUp, action: action)
            }
        }
        return nil
    }

    private func detectCircle(bindings: ExperimentalZoneBindings, tuning: ExperimentalControlTuning) -> CircleHit? {
        let angle = abs(cumulativeAngle)
        let tol = tuning.circleAngleTolerance
        if angle >= 2 * .pi - tol, let action = bindings[.fullCircle] {
            return CircleHit(slot: .fullCircle, action: action, kind: .fullCircle)
        }
        if angle >= .pi - tol {
            if let action = bindings[.halfCircleForward], passesForwardHalf() {
                return CircleHit(slot: .halfCircleForward, action: action, kind: .halfCircleForward)
            }
            if let action = bindings[.halfCircleBack], passesBackHalf() {
                return CircleHit(slot: .halfCircleBack, action: action, kind: .halfCircleBack)
            }
        }
        if angle >= .pi / 2 - tol {
            if let action = bindings[.quarterCircleForward], passesQuarter(forward: true) {
                return CircleHit(slot: .quarterCircleForward, action: action, kind: .quarterCircleForward)
            }
            if let action = bindings[.quarterCircleBack], passesQuarter(forward: false) {
                return CircleHit(slot: .quarterCircleBack, action: action, kind: .quarterCircleBack)
            }
        }
        return nil
    }

    private func passesQuarter(forward: Bool) -> Bool {
        let want: [ExperimentalCardinal] = forward ? [.down, .downRight, .right] : [.up, .upLeft, .left]
        return containsSubsequence(want, in: angleCardinals)
    }

    private func passesForwardHalf() -> Bool {
        containsSubsequence([.down, .right, .up], in: angleCardinals)
            || containsSubsequence([.down, .downRight, .right, .upRight, .up], in: angleCardinals)
    }

    private func passesBackHalf() -> Bool {
        containsSubsequence([.up, .left, .down], in: angleCardinals)
            || containsSubsequence([.up, .upLeft, .left, .downLeft, .down], in: angleCardinals)
    }

    private func containsSubsequence(_ needle: [ExperimentalCardinal], in hay: [ExperimentalCardinal]) -> Bool {
        guard !needle.isEmpty else { return false }
        var idx = 0
        for card in hay where card == needle[idx] {
            idx += 1
            if idx == needle.count { return true }
        }
        return false
    }

    private mutating func apply(
        _ action: ExperimentalControlAction?,
        to out: inout ExperimentalZoneFrameOutput,
        slot: ExperimentalGestureSlot,
        kind: ExperimentalRecognizedGesture
    ) {
        guard let action else { return }
        applyAction(action, to: &out, pulse: kind != .hold)
        out.lastGesture = (slot, kind)
    }

    private func applyAction(_ action: ExperimentalControlAction, to out: inout ExperimentalZoneFrameOutput, pulse: Bool) {
        switch action {
        case .steerLeft:
            out.steerTorque = max(-1, min(1, out.steerTorque + 1))
        case .steerRight:
            out.steerTorque = max(-1, min(1, out.steerTorque - 1))
        case .thrust:
            out.thrustHeld = true
        case .fire:
            if pulse { out.firePulse = true } else { out.firePulse = true }
        case .rope:
            if pulse { out.ropePulse = true }
            out.ropeHeld = true
        case .gearUp:
            if pulse { out.gearStep += 1 }
        case .gearDown:
            if pulse { out.gearStep -= 1 }
        case .special:
            if pulse { out.specialPulse = true }
        }
    }
}

public struct ExperimentalControlMixer: Sendable {
    public var left = ExperimentalZoneEngine()
    public var right = ExperimentalZoneEngine()

    public init() {}

    public mutating func frame(layout: ExperimentalControlLayout, time: Double) -> ExperimentalControlFrameOutput {
        let lt = left.frame(bindings: layout.left, tuning: layout.tuning, time: time)
        let rt = right.frame(bindings: layout.right, tuning: layout.tuning, time: time)
        var torque = lt.steerTorque + rt.steerTorque
        torque = max(-1, min(1, torque))
        let thrust = lt.thrustHeld || rt.thrustHeld
        let fire = lt.firePulse || rt.firePulse
        let rope = lt.ropePulse || rt.ropePulse || lt.ropeHeld || rt.ropeHeld
        let gear = lt.gearStep + rt.gearStep
        let special = lt.specialPulse || rt.specialPulse
        var label: String?
        if let g = lt.lastGesture ?? rt.lastGesture {
            label = "\(g.0.displayName)"
        }
        return ExperimentalControlFrameOutput(
            torque: torque,
            thrust: thrust,
            fire: fire,
            rope: rope,
            gearStep: gear,
            specialPulse: special,
            debugLabel: label,
            left: lt,
            right: rt
        )
    }
}

// MARK: - Persistence

public enum ExperimentalControlStorage {
    public static let layoutKey = "experimentalControlLayout.v1"
    public static let modeKey = "touchControlMode"
    public static let showDebugKey = "experimentalControlShowDebug"

    public enum Mode: String, Codable, Sendable {
        case classic
        case experimental
    }

    public static func decodeLayout(from data: Data) -> ExperimentalControlLayout? {
        try? JSONDecoder().decode(ExperimentalControlLayout.self, from: data)
    }

    public static func encodeLayout(_ layout: ExperimentalControlLayout) -> Data? {
        try? JSONEncoder().encode(layout)
    }
}