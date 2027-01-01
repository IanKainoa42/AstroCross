import Foundation

// MARK: - Actions & bindings

public enum ExperimentalControlAction: String, Codable, CaseIterable, Sendable {
    case steerLeft
    case steerRight
    case thrust
    case fire
    case rope
    case gearUp
    case gearDown
    case special
}

public enum ExperimentalGestureSlot: String, Codable, CaseIterable, Sendable, Identifiable {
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
}

public struct ExperimentalZoneBindings: Codable, Equatable, Sendable {
    public var map: [String: ExperimentalControlAction]

    public init(map: [ExperimentalGestureSlot: ExperimentalControlAction] = [:]) {
        self.map = Dictionary(uniqueKeysWithValues: map.map { ($0.key.rawValue, $0.value) })
    }

    public subscript(slot: ExperimentalGestureSlot) -> ExperimentalControlAction? {
        get { map[slot.rawValue] }
        set {
            if let newValue { map[slot.rawValue] = newValue } else { map.removeValue(forKey: slot.rawValue) }
        }
    }
}

public struct ExperimentalControlTuning: Codable, Equatable, Sendable {
    public var flickSpeedPointsPerSecond: Double
    public var flickRearmFraction: Double
    public var verticalFlickDominance: Double
    public var tapMovementPoints: Double
    public var doubleTapWindowSeconds: Double
    public var circleAngleTolerance: Double

    public static let defaults = ExperimentalControlTuning(
        flickSpeedPointsPerSecond: 560,
        flickRearmFraction: 0.30,
        verticalFlickDominance: 1.35,
        tapMovementPoints: 18,
        doubleTapWindowSeconds: 0.32,
        circleAngleTolerance: 0.55
    )
}

public struct ExperimentalControlLayout: Codable, Equatable, Sendable {
    public var schemaVersion: Int
    public var left: ExperimentalZoneBindings
    public var right: ExperimentalZoneBindings
    public var tuning: ExperimentalControlTuning

    public init(
        schemaVersion: Int = ExperimentalControlStorage.currentSchemaVersion,
        left: ExperimentalZoneBindings = .init(),
        right: ExperimentalZoneBindings = .init(),
        tuning: ExperimentalControlTuning = .defaults
    ) {
        self.schemaVersion = schemaVersion
        self.left = left
        self.right = right
        self.tuning = tuning
    }
}

public enum ExperimentalControlPreset: String, CaseIterable, Sendable {
    case classicPlusFlicks

    public var title: String { "Gas pad shifts (default)" }

    public func layout() -> ExperimentalControlLayout {
        // The gas thumb shifts; the bolt and beam have their own pads
        // (Ian 2027-01-01: "it doesn't leave me with anything to use").
        var right = ExperimentalZoneBindings()
        right[.flickUp] = .gearUp
        right[.flickDown] = .gearDown
        return ExperimentalControlLayout(right: right)
    }
}

// MARK: - Validation

public struct ExperimentalBindingConflict: Equatable, Sendable {
    public var zone: ExperimentalControlZone
    public var slots: [ExperimentalGestureSlot]
    public var action: ExperimentalControlAction
    public var message: String
}

public enum ExperimentalControlZone: String, Codable, CaseIterable, Sendable {
    case left
    case right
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
                let names = slots.map(\.displayName).joined(separator: ", ")
                found.append(ExperimentalBindingConflict(
                    zone: zone,
                    slots: slots,
                    action: action,
                    message: "\(zone.rawValue.capitalized): \(names) → \(action.rawValue)"
                ))
            }
        }
        return found
    }
}

// MARK: - Flick geometry

public enum ExperimentalCardinal: Sendable, Equatable {
    case up, down, left, right, upLeft, upRight, downLeft, downRight, neutral

    public static func from(dx: Double, dy: Double, dead: Double = 0.32) -> ExperimentalCardinal {
        let m = hypot(dx, dy)
        guard m >= dead else { return .neutral }
        let angle = atan2(dy, dx)
        let oct = (angle + .pi) / (.pi / 4)
        let bucket = (Int(oct.rounded()) % 8 + 8) % 8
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
}

// MARK: - Flick recognizer (one thumb on one pad)

public struct ExperimentalFlickPulse: Equatable, Sendable {
    public var action: ExperimentalControlAction
    public var slot: ExperimentalGestureSlot
    public var label: String
}

public struct ExperimentalFlickPadSample: Equatable, Sendable {
    public var active: Bool
    public var fingerX: Double
    public var fingerY: Double
    public var anchorX: Double
    public var anchorY: Double
    public var trail: [ExperimentalTrailPoint]

    public init(active: Bool, fingerX: Double, fingerY: Double, anchorX: Double, anchorY: Double, trail: [ExperimentalTrailPoint]) {
        self.active = active
        self.fingerX = fingerX
        self.fingerY = fingerY
        self.anchorX = anchorX
        self.anchorY = anchorY
        self.trail = trail
    }
}

public struct ExperimentalTrailPoint: Equatable, Sendable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }
}

/// Recognizes flicks on top of classic pad holds. Steering / gas are handled separately in UI.
public struct ExperimentalFlickRecognizer: Sendable {
    private var shifter = ShiftStroke()
    private(set) var active = false
    private(set) var fingerX = 0.0
    private(set) var fingerY = 0.0
    private(set) var anchorX = 0.0
    private(set) var anchorY = 0.0
    private var lastTime = 0.0
    private var trail: [ExperimentalTrailPoint] = []
    private var flickArmed = true
    private var cumulativeAngle = 0.0
    private var angleCardinals: [ExperimentalCardinal] = []
    private var maxTravel = 0.0
    private var lastTapEndedAt: Double?
    private var doubleTapPending = false
    private var circleCooldownUntil: Double = 0
    private var sequenceArmed = true
    private var lastSegmentTime = 0.0
    private var lastVX = 0.0
    private var lastVY = 0.0

    public init() {}

    public mutating func began(
        x: Double,
        y: Double,
        time: Double,
        doubleTapWindow: Double,
        previousTapEndedAt: Double? = nil
    ) {
        let previousTap = previousTapEndedAt ?? lastTapEndedAt
        if let last = previousTap, time - last <= doubleTapWindow {
            doubleTapPending = true
        } else {
            doubleTapPending = false
        }
        active = true
        shifter = ShiftStroke(x: x, y: y, time: time)
        anchorX = x
        anchorY = y
        fingerX = x
        fingerY = y
        lastTime = time
        trail = [ExperimentalTrailPoint(x: x, y: y)]
        flickArmed = true
        cumulativeAngle = 0
        angleCardinals = []
        maxTravel = 0
        circleCooldownUntil = 0
        sequenceArmed = true
        lastSegmentTime = time
        lastVX = 0
        lastVY = 0
    }

    public mutating func moved(x: Double, y: Double, time: Double) {
        guard active else { return }
        shifter.moved(x: x, y: y, time: time)
        let dt = max(1.0 / 240.0, time - lastSegmentTime)
        lastSegmentTime = time
        fingerX = x
        fingerY = y
        maxTravel = max(maxTravel, hypot(x - anchorX, y - anchorY))
        let prevPoint = trail.last ?? ExperimentalTrailPoint(x: x, y: y)
        trail.append(ExperimentalTrailPoint(x: x, y: y))
        if trail.count > 24 { trail.removeFirst(trail.count - 24) }

        let pdx = x - prevPoint.x
        let pdy = y - prevPoint.y
        if hypot(pdx, pdy) > 1.5 {
            lastVX = pdx / dt
            lastVY = pdy / dt
            if trail.count >= 2 {
                let prev = trail[trail.count - 2]
                let a0 = atan2(prev.y - anchorY, prev.x - anchorX)
                let a1 = atan2(y - anchorY, x - anchorX)
                var delta = a1 - a0
                while delta > .pi { delta -= 2 * .pi }
                while delta < -.pi { delta += 2 * .pi }
                cumulativeAngle += delta
                let card = ExperimentalCardinal.from(dx: pdx, dy: pdy, dead: 0.18)
                if card != .neutral, angleCardinals.last != card {
                    angleCardinals.append(card)
                    if angleCardinals.count > 14 { angleCardinals.removeFirst() }
                }
            }
        }
        lastTime = time
    }

    public mutating func ended(time: Double) {
        guard active else { return }
        active = false
        if maxTravel < 1 { maxTravel = hypot(fingerX - anchorX, fingerY - anchorY) }
        lastTapEndedAt = time
        flickArmed = true
    }

    public mutating func cancel() {
        active = false
        trail = []
        flickArmed = true
    }

    public func sample() -> ExperimentalFlickPadSample {
        ExperimentalFlickPadSample(
            active: active,
            fingerX: fingerX,
            fingerY: fingerY,
            anchorX: anchorX,
            anchorY: anchorY,
            trail: trail
        )
    }

    public mutating func poll(
        bindings: ExperimentalZoneBindings,
        tuning: ExperimentalControlTuning,
        verticalOnly: Bool,
        time: Double
    ) -> [ExperimentalFlickPulse] {
        var pulses: [ExperimentalFlickPulse] = []

        if doubleTapPending {
            doubleTapPending = false
            if let action = bindings[.doubleTap] {
                pulses.append(ExperimentalFlickPulse(action: action, slot: .doubleTap, label: "Double tap → \(action.rawValue)"))
                return pulses
            }
        }

        guard active else { return pulses }

        // Gears go by the thumb's stroke, like a shift lever; every other
        // flick goes by its speed alone.
        if let slot = shifter.flick(speed: tuning.flickSpeedPointsPerSecond, dominance: verticalOnly ? tuning.verticalFlickDominance : 1),
           let action = bindings[slot], action.shiftsGear {
            pulses.append(ExperimentalFlickPulse(action: action, slot: slot, label: "\(slot.displayName) → \(action.rawValue)"))
            shifter.shifted(slot)
            return pulses
        }

        let speed = hypot(lastVX, lastVY)
        if speed < tuning.flickSpeedPointsPerSecond * tuning.flickRearmFraction {
            flickArmed = true
        }
        if flickArmed, speed >= tuning.flickSpeedPointsPerSecond {
            let vx = lastVX
            let vy = lastVY
            let card = ExperimentalCardinal.from(dx: vx, dy: vy, dead: 0.25)
            let isCardinal = card == .left || card == .right || card == .up || card == .down
            let isVertical = card == .up || card == .down
            let canFlick = isCardinal
                && (!verticalOnly || (isVertical && abs(vy) >= abs(vx) * tuning.verticalFlickDominance))
            if canFlick, let slot = card.flickSlot, let action = bindings[slot], !(isVertical && action.shiftsGear) {
                pulses.append(ExperimentalFlickPulse(action: action, slot: slot, label: "\(slot.displayName) → \(action.rawValue)"))
                flickArmed = false
                sequenceArmed = true
            }
        }

        if time >= circleCooldownUntil, let circle = detectCircle(bindings: bindings, tuning: tuning) {
            pulses.append(circle)
            cumulativeAngle = 0
            angleCardinals = []
            circleCooldownUntil = time + 0.12
        }

        if sequenceArmed, let seq = detectSequence(bindings: bindings) {
            pulses.append(seq)
            angleCardinals = []
            sequenceArmed = false
        }

        return pulses
    }

    private func detectSequence(bindings: ExperimentalZoneBindings) -> ExperimentalFlickPulse? {
        guard let action = bindings[.sequenceDownUp] else { return nil }
        guard angleCardinals.count >= 2 else { return nil }
        for i in 0 ..< angleCardinals.count - 1 where angleCardinals[i] == .down && angleCardinals[i + 1] == .up {
            return ExperimentalFlickPulse(action: action, slot: .sequenceDownUp, label: "Down↑ → \(action.rawValue)")
        }
        return nil
    }

    private func detectCircle(bindings: ExperimentalZoneBindings, tuning: ExperimentalControlTuning) -> ExperimentalFlickPulse? {
        let angle = abs(cumulativeAngle)
        let tol = tuning.circleAngleTolerance
        if angle >= 2 * .pi - tol, let action = bindings[.fullCircle] {
            return ExperimentalFlickPulse(action: action, slot: .fullCircle, label: "Full circle → \(action.rawValue)")
        }
        if angle >= .pi - tol {
            if let action = bindings[.halfCircleForward], passesForwardHalf() {
                return ExperimentalFlickPulse(action: action, slot: .halfCircleForward, label: "Half circle → \(action.rawValue)")
            }
            if let action = bindings[.halfCircleBack], passesBackHalf() {
                return ExperimentalFlickPulse(action: action, slot: .halfCircleBack, label: "Half circle → \(action.rawValue)")
            }
        }
        if angle >= .pi / 2 - tol {
            if let action = bindings[.quarterCircleForward], passesQuarter(forward: true) {
                return ExperimentalFlickPulse(action: action, slot: .quarterCircleForward, label: "Quarter → \(action.rawValue)")
            }
            if let action = bindings[.quarterCircleBack], passesQuarter(forward: false) {
                return ExperimentalFlickPulse(action: action, slot: .quarterCircleBack, label: "Quarter → \(action.rawValue)")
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
}

/// The thumb as a shift lever: a quick stroke up or down is one shift, and
/// bringing the thumb back to where it started is not another. A held gas
/// thumb can so shift again and again without leaving the glass.
struct ShiftStroke: Sendable {
    /// How far a stroke must run to count, points.
    static let travel = 14.0
    /// How far back the thumb must come before the same shift can repeat.
    static let release = 8.0
    /// Still this long, the thumb may shift the same way again from there;
    /// still for `settle`, that is its new home.
    static let rest = 0.12, settle = 0.6
    /// A stroke is judged on its latest stretch, so a slow drift before the
    /// flick does not water it down.
    static let window = 0.08

    private var stroke: [(x: Double, y: Double, time: Double)] = []
    private var way = 0.0
    private var still = 0.0
    /// Where the thumb was before its first shift, and the last shift's way.
    private var home: Double?
    private var lastWay = 0.0, lastY = 0.0, locked = false

    init() {}
    init(x: Double, y: Double, time: Double) { stroke = [(x, y, time)] }

    mutating func moved(x: Double, y: Double, time: Double) {
        guard let last = stroke.last else { stroke = [(x, y, time)]; return }
        let gap = max(0, time - last.time)
        // A still finger sends nothing, then one move after a long gap.
        still = gap > Self.rest || hypot(x - last.x, y - last.y) < 80 * gap ? still + gap : 0
        if still >= Self.rest {
            locked = false
            if still >= Self.settle { home = nil }
            stroke = [(last.x, last.y, max(last.time, time - 1.0 / 60))]
            way = 0
        }
        if gap > Self.rest { still = 0 }
        let dy = y - last.y
        if abs(dy) >= 0.5 {
            let now = dy < 0 ? -1.0 : 1.0
            if now != way {
                way = now
                if let start = stroke.last { stroke = [start] }
            }
        }
        stroke.append((x, y, time))
        while stroke.count > 2, time - stroke[1].time > Self.window { stroke.removeFirst() }
        if locked, (y - lastY) * lastWay <= -Self.release { locked = false }
    }

    func flick(speed: Double, dominance: Double) -> ExperimentalGestureSlot? {
        guard way != 0, let from = stroke.first, let to = stroke.last else { return nil }
        let run = (to.y - from.y) * way
        guard run >= Self.travel, run >= abs(to.x - from.x) * dominance,
              run / max(1.0 / 120, to.time - from.time) >= speed else { return nil }
        if way == lastWay, locked { return nil }
        // Coming back is not a shift until it runs on past where it began.
        if let home, way != lastWay, (to.y - home) * way < Self.travel { return nil }
        return way < 0 ? .flickUp : .flickDown
    }

    mutating func shifted(_ slot: ExperimentalGestureSlot) {
        guard let from = stroke.first, let to = stroke.last else { return }
        if home == nil { home = from.y }
        lastWay = slot == .flickUp ? -1 : 1
        lastY = to.y
        locked = true
    }
}

extension ExperimentalControlAction {
    var shiftsGear: Bool { self == .gearUp || self == .gearDown }
}

// MARK: - Persistence

public enum ExperimentalControlStorage {
    public static let layoutKey = "experimentalControlLayout.v2"
    public static let modeKey = "touchControlMode"
    public static let showDebugKey = "experimentalControlShowDebug"
    public static let currentSchemaVersion = 3
    private static let legacyLayoutKey = "experimentalControlLayout.v1"

    public enum Mode: String, Codable, Sendable {
        case classic
        case experimental
    }

    public static func decodeLayout(from data: Data) -> ExperimentalControlLayout? {
        guard let layout = try? JSONDecoder().decode(ExperimentalControlLayout.self, from: data) else { return nil }
        if layout.schemaVersion == 2 { return shiftingOnGas(layout) }
        if layout.schemaVersion < currentSchemaVersion { return nil }
        return layout
    }

    /// A v2 layout fired weapons off the gas pad and shifted wherever it
    /// could. The weapons have pads again and the gas thumb shifts; any other
    /// gesture the pilot set, and the flick tuning, stay.
    private static func shiftingOnGas(_ old: ExperimentalControlLayout) -> ExperimentalControlLayout {
        var layout = old
        layout.schemaVersion = currentSchemaVersion
        layout.left.map = old.left.map.filter { !$0.value.shiftsGear }
        layout.right.map = old.right.map.filter { !$0.value.shiftsGear && $0.value != .fire && $0.value != .rope }
        layout.right[.flickUp] = .gearUp
        layout.right[.flickDown] = .gearDown
        return layout
    }

    public static func encodeLayout(_ layout: ExperimentalControlLayout) -> Data? {
        var copy = layout
        copy.schemaVersion = currentSchemaVersion
        // Sorted keys: a dictionary's own order changes from one encode to the
        // next, and every view that saw different bytes saved them again.
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try? encoder.encode(copy)
    }

  /// Drops saved v1 layouts so pilots get the new default bindings.
    public static func migratedLayoutData(existing: Data) -> Data {
        if let layout = decodeLayout(from: existing) { return encodeLayout(layout) ?? existing }
        return encodeLayout(ExperimentalControlPreset.classicPlusFlicks.layout()) ?? Data()
    }
}
