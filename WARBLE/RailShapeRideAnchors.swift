import SwiftUI
import WARBLECore
import simd

/// The ride line as anchors a mouse can fix: drag one to move the curve,
/// tap the line to add one, hold one to remove it. The line runs a smooth
/// curve through every anchor (`RideLine.curve`).
extension RailShapeEditor {
    /// How close, in points, a press has to land to take an anchor.
    static let rideAnchorReach: CGFloat = 26
    /// Closest two anchors may sit along the lap.
    static let rideAnchorGap = 0.05

    struct RideAnchor {
        var index: Int
        var arc: Double
        var sampleIndex: Int
        var world: SIMD2<Double>
    }

    /// Where each anchor sits on the map, in lap order.
    func rideAnchors() -> [RideAnchor] {
        guard let line = blueprint.rideLine, line.curve == true else { return [] }
        return line.points.enumerated().compactMap { number, point in
            guard let arc = track.arcLength(of: point.at) else { return nil }
            let index = track.sampleIndex(atArcLength: arc)
            let sample = track.samples[index]
            return RideAnchor(index: number, arc: arc, sampleIndex: index,
                              world: sample.point + sample.normal * track.uncutOffset(across: point.across, at: index))
        }
    }

    func nearestRideAnchor(to point: CGPoint, _ view: MapView) -> RideAnchor? {
        rideAnchors()
            .map { ($0, hypot(view.screen($0.world).x - point.x, view.screen($0.world).y - point.y)) }
            .filter { $0.1 <= Self.rideAnchorReach }
            .min { $0.1 < $1.1 }?.0
    }

    /// A freehand stroke, or an old freehand line, as a few anchors.
    func anchoredRideLine(_ points: [(arc: Double, across: Double)], pull: Double, cut: Bool) -> TrackBlueprint.RideLine {
        let length = track.totalLength
        var unwrapped = points
        for index in unwrapped.indices.dropFirst() {
            var step = (unwrapped[index].arc - unwrapped[index - 1].arc).truncatingRemainder(dividingBy: length)
            if step > length / 2 { step -= length }
            if step < -length / 2 { step += length }
            unwrapped[index].arc = unwrapped[index - 1].arc + step
        }
        if let first = unwrapped.first, let last = unwrapped.last, last.arc < first.arc { unwrapped.reverse() }
        let kept = TrackGeometry.anchors(of: unwrapped.map { (at: $0.arc, across: $0.across) })
        return TrackBlueprint.RideLine(
            points: kept.map { index in
                let point = unwrapped[index]
                var arc = point.arc.truncatingRemainder(dividingBy: length)
                if arc < 0 { arc += length }
                return .init(at: track.spot(atArcLength: arc), across: (point.across * 100).rounded() / 100)
            },
            pull: pull, cut: cut, curve: true
        )
    }

    /// An old freehand line turns into anchors the first time it is edited.
    func makeRideLineEditable() {
        guard let line = blueprint.rideLine, line.curve != true else { return }
        let points = line.points.compactMap { point in track.arcLength(of: point.at).map { (arc: $0, across: point.across) } }
        guard points.count >= 2 else { return }
        blueprint.rideLine = anchoredRideLine(points, pull: line.pull, cut: line.cut)
    }

    /// Forward lap distance from `a` to `b`, 0 ..< lap.
    private func forward(_ a: Double, _ b: Double) -> Double {
        var gap = (b - a).truncatingRemainder(dividingBy: track.totalLength)
        if gap < 0 { gap += track.totalLength }
        return gap
    }

    /// Moves anchor `index` to `arc`/`across`. Along the lap it stops short
    /// of its neighbours instead of refusing, so a sideways drag still bends.
    func moveRideAnchor(_ index: Int, arc: Double, across: Double) {
        guard var line = blueprint.rideLine, line.points.indices.contains(index) else { return }
        let arcs = line.points.map { track.arcLength(of: $0.at) ?? 0 }
        let length = track.totalLength
        // Room along the lap, measured forward from the previous anchor
        // (or from this one, half a lap back, for the first).
        let low = index > 0 ? arcs[index - 1] : arcs[index] - length / 4
        let high = index < arcs.count - 1 ? forward(low, arcs[index + 1]) : forward(low, arcs[index]) + length / 4
        let lo = index > 0 ? Self.rideAnchorGap : 0
        let hi = index < arcs.count - 1 ? high - Self.rideAnchorGap : high
        guard hi > lo else { return }
        var along = forward(low, arc)
        if along > (hi + length) / 2 { along = lo }   // dragged back past the start
        let placed = low + min(hi, max(lo, along))
        line.points[index] = .init(at: track.spot(atArcLength: (placed.truncatingRemainder(dividingBy: length) + length).truncatingRemainder(dividingBy: length)),
                                   across: (across * 100).rounded() / 100)
        blueprint.rideLine = line
    }

    /// A tap on the drawn line puts an anchor there, on the curve as it runs.
    /// Returns false when the tap was not on the line.
    func addRideAnchor(at point: CGPoint, _ view: MapView) -> Bool {
        guard track.hasRideLine else { return false }
        let placement = track.placement(of: view.world(point))
        let index = placement.sampleIndex
        guard track.rideStrength[index] > 0.05 else { return false }
        let sample = track.samples[index]
        let onLine = view.screen(sample.point + sample.normal * track.rideOffset[index])
        guard hypot(onLine.x - point.x, onLine.y - point.y) <= Self.rideAnchorReach else { return false }
        makeRideLineEditable()
        guard var line = blueprint.rideLine else { return false }
        let arcs = line.points.map { track.arcLength(of: $0.at) ?? 0 }
        guard let start = arcs.first else { return false }
        let arc = placement.progress * track.totalLength
        let along = forward(start, arc)
        guard let slot = arcs.indices.dropFirst().first(where: { forward(start, arcs[$0]) > along }),
              forward(arcs[slot - 1], arc) >= Self.rideAnchorGap, forward(arc, arcs[slot]) >= Self.rideAnchorGap else { return false }
        let across = track.uncutAcross(offset: track.rideOffset[index], at: index)
        line.points.insert(.init(at: track.spot(atArcLength: arc), across: (across * 100).rounded() / 100), at: slot)
        if line.handles != nil {
            // The new anchor takes the automatic arm; the others keep theirs.
            let fresh = TrackGeometry.autoHandles(laidAnchors(line))[slot]
            line.handles?.insert(fresh, at: slot)
        }
        blueprint.rideLine = line
        rideFocus = slot
        return true
    }

    /// The anchors as (arc length, across), unwrapped forward from the first.
    func laidAnchors(_ line: TrackBlueprint.RideLine) -> [(at: Double, across: Double)] {
        let arcs = line.points.map { track.arcLength(of: $0.at) ?? 0 }
        guard let start = arcs.first else { return [] }
        var at = start
        return zip(arcs, line.points).enumerated().map { number, pair in
            if number > 0 { at += forward(arcs[number - 1], pair.0) }
            return (at: number == 0 ? start : at, across: pair.1.across)
        }
    }

    /// Every anchor's arms: the stored ones, else the automatic ones.
    func rideArms(_ line: TrackBlueprint.RideLine) -> [TrackBlueprint.RideLine.Handle] {
        if let handles = line.handles, handles.count == line.points.count { return handles }
        return TrackGeometry.autoHandles(laidAnchors(line))
    }

    struct RideArm {
        var anchor: Int
        var forward: Bool
        var world: SIMD2<Double>
        var sampleIndex: Int
    }

    /// The focused anchor's two arm ends, where the curve actually uses them
    /// (an arm past `armReach` of its gap shows shortened).
    func rideArmEnds() -> [RideArm] {
        guard let focus = rideFocus, let line = blueprint.rideLine, line.curve == true,
              line.points.indices.contains(focus) else { return [] }
        let anchors = laidAnchors(line)
        let arm = rideArms(line)[focus]
        let slope = arm.across / max(arm.along, 1e-9)
        var ends: [RideArm] = []
        for forward in [true, false] {
            let neighbour = forward ? focus + 1 : focus - 1
            let gap = anchors.indices.contains(neighbour) ? abs(anchors[neighbour].at - anchors[focus].at) : track.totalLength / 4
            let length = min(forward ? arm.along : arm.back, TrackGeometry.armReach * gap)
            let at = anchors[focus].at + (forward ? length : -length)
            let across = anchors[focus].across + (forward ? 1 : -1) * slope * length
            var arc = at.truncatingRemainder(dividingBy: track.totalLength)
            if arc < 0 { arc += track.totalLength }
            let index = track.sampleIndex(atArcLength: arc)
            let sample = track.samples[index]
            ends.append(RideArm(anchor: focus, forward: forward, world: sample.point + sample.normal * track.uncutOffset(across: across, at: index), sampleIndex: index))
        }
        return ends
    }

    func nearestRideArm(to point: CGPoint, _ view: MapView) -> RideArm? {
        rideArmEnds()
            .map { ($0, hypot(view.screen($0.world).x - point.x, view.screen($0.world).y - point.y)) }
            .filter { $0.1 <= Self.rideAnchorReach }
            .min { $0.1 < $1.1 }?.0
    }

    /// Drags one arm end. Its length follows the finger along the lap (up to
    /// `armReach` of the gap); its rise sets the direction of both arms,
    /// so the curve stays smooth through the anchor.
    func moveRideArm(_ index: Int, forward isForward: Bool, arc: Double, across: Double) {
        guard var line = blueprint.rideLine, line.points.indices.contains(index) else { return }
        let anchors = laidAnchors(line)
        var arms = rideArms(line)
        let anchorArc = track.arcLength(of: line.points[index].at) ?? 0
        var length = isForward ? forward(anchorArc, arc) : forward(arc, anchorArc)
        if length > track.totalLength / 2 { length = 0 }   // dragged through the anchor
        let neighbour = isForward ? index + 1 : index - 1
        let gap = anchors.indices.contains(neighbour) ? abs(anchors[neighbour].at - anchors[index].at) : track.totalLength / 4
        length = max(0.02, min(length, TrackGeometry.armReach * gap))
        let rise = (across - line.points[index].across) * (isForward ? 1 : -1)
        let slope = rise / length
        if isForward {
            arms[index].along = (length * 1000).rounded() / 1000
        } else {
            arms[index].back = (length * 1000).rounded() / 1000
        }
        arms[index].across = (slope * arms[index].along * 1000).rounded() / 1000
        line.handles = arms
        blueprint.rideLine = line
    }

    /// Anchors as knobs over the curve: white, ringed in the line's green;
    /// the focused one shows its arms as squares on a thin bar.
    func drawRideAnchors(in context: inout GraphicsContext, view: MapView) {
        let ends = rideArmEnds()
        if let focus = rideAnchors().first(where: { $0.index == rideFocus }), ends.count == 2 {
            let centre = view.screen(focus.world)
            for end in ends {
                let at = view.screen(end.world)
                var bar = Path()
                bar.move(to: centre)
                bar.addLine(to: at)
                context.stroke(bar, with: .color(.white.opacity(0.8)), lineWidth: 1.5)
                let grabbed = drag == .rideArm(end.anchor, forward: end.forward)
                let side: CGFloat = grabbed ? 13 : 10
                let square = Path(CGRect(x: at.x - side / 2, y: at.y - side / 2, width: side, height: side))
                context.fill(square, with: .color(Self.slopeGreen))
                context.stroke(square, with: .color(.white), lineWidth: 1.5)
            }
        }
        for anchor in rideAnchors() {
            let at = view.screen(anchor.world)
            let grabbed = drag == .rideAnchor(anchor.index) || rideFocus == anchor.index
            let radius: CGFloat = grabbed ? 9 : 6.5
            let knob = Path(ellipseIn: CGRect(x: at.x - radius, y: at.y - radius, width: radius * 2, height: radius * 2))
            context.fill(knob, with: .color(.white))
            context.stroke(knob, with: .color(Self.slopeGreen), lineWidth: 2.5)
        }
    }
}
