import SwiftUI
import WARBLECore
import simd

/// The ride line as anchors a mouse can fix: drag one to move the curve,
/// tap the line to add one, hold one (or Delete) to remove it; a focused
/// anchor's two arms move on their own. The line runs a smooth
/// curve through every anchor (`RideLine.curve`).
extension RailShapeEditor {
    /// How close, in points, a press has to land to take an anchor.
    static let rideAnchorReach: CGFloat = 26
    /// Closest two anchors may sit along the lap.
    static let rideAnchorGap = 0.05
    /// Most anchors a stroke thins to, per lap: two or three a side.
    static let rideAnchorsPerLap = 10.0

    /// The ride line being edited, clamped so a stale pick (an undo, a
    /// delete) still lands on a line. nil with none drawn.
    var activeRide: Int? {
        if editingInside {
            return blueprint.insideLines.isEmpty ? nil : min(max(0, insideLineIndex), blueprint.insideLines.count - 1)
        }
        return blueprint.rideLines.isEmpty ? nil : min(max(0, rideLineIndex), blueprint.rideLines.count - 1)
    }

    /// The Inside tool edits drawn inside lines with the same anchors,
    /// arms and taps as ride lines (Ian, 2026-12-15).
    var editingInside: Bool { tool == .inside }

    /// Where line active runs across the road at a sample, for the tool
    /// being used. nil when the line isn't laid.
    func lineOffset(_ active: Int, at index: Int) -> Double? {
        if editingInside {
            let lanes = track.insideLanes
            guard lanes.indices.contains(active + 1), lanes[active + 1].offset.indices.contains(index) else { return nil }
            return lanes[active + 1].offset[index]
        }
        guard track.rideOffsets.indices.contains(active), track.rideOffsets[active].indices.contains(index) else { return nil }
        return track.rideOffsets[active][index]
    }

    func lineStrength(_ line: Int, at index: Int) -> Double {
        if editingInside {
            let lanes = track.insideLanes
            guard lanes.indices.contains(line + 1), lanes[line + 1].strength.indices.contains(index) else { return 0 }
            return lanes[line + 1].strength[index]
        }
        guard track.rideStrengths.indices.contains(line), track.rideStrengths[line].indices.contains(index) else { return 0 }
        return track.rideStrengths[line][index]
    }

    /// The line being edited; setting nil deletes it.
    var rideLine: TrackBlueprint.RideLine? {
        get {
            if editingInside {
                return activeRide.map { number in
                    let line = blueprint.insideLines[number]
                    return TrackBlueprint.RideLine(points: line.points, pull: 0, cut: false, curve: line.curve, handles: line.handles)
                }
            }
            return activeRide.map { blueprint.rideLines[$0] }
        }
        nonmutating set {
            if editingInside {
                guard let active = activeRide else {
                    if let newValue {
                        blueprint.insideLines.append(.init(points: newValue.points, curve: newValue.curve, handles: newValue.handles))
                        insideLineIndex = blueprint.insideLines.count - 1
                    }
                    return
                }
                if let newValue {
                    // Keep the line's Width: the ride-line view of it has none.
                    blueprint.insideLines[active] = .init(points: newValue.points, curve: newValue.curve, handles: newValue.handles,
                                                          width: blueprint.insideLines[active].width)
                } else {
                    blueprint.insideLines.remove(at: active)
                    insideLineIndex = max(0, active - 1)
                    rideFocus = nil
                }
                return
            }
            guard let active = activeRide else {
                if let newValue { blueprint.rideLines.append(newValue); rideLineIndex = 0 }
                return
            }
            if let newValue {
                blueprint.rideLines[active] = newValue
            } else {
                blueprint.rideLines.remove(at: active)
                rideLineIndex = max(0, active - 1)
                rideFocus = nil
            }
        }
    }

    /// Where an anchor set `across` sits off the centreline: on the road an
    /// inside line is laid across (`TrackGeometry.lineWidth`), or the uncut
    /// road a ride line is laid on.
    func anchorOffset(across: Double, at index: Int) -> Double {
        editingInside ? track.insideLineOffset(across: across, at: index) : track.uncutOffset(across: across, at: index)
    }

    /// The inverse of `anchorOffset`.
    func anchorAcross(offset: Double, at index: Int) -> Double {
        editingInside ? track.insideLineAcross(offset: offset, at: index) : track.uncutAcross(offset: offset, at: index)
    }

    /// The drawn line a press lands on, the edited one first. nil off every line.
    func rideLineHit(at point: CGPoint, _ view: MapView) -> Int? {
        let index = track.placement(of: view.world(point)).sampleIndex
        let sample = track.samples[index]
        let count = editingInside ? blueprint.insideLines.count : track.rideStrengths.count
        let order = (activeRide.map { [$0] } ?? []) + (0 ..< count).filter { $0 != activeRide }
        return order.first { line in
            guard lineStrength(line, at: index) > 0.05, let offset = lineOffset(line, at: index) else { return false }
            let on = view.screen(sample.point + sample.normal * offset)
            return hypot(on.x - point.x, on.y - point.y) <= Self.rideAnchorReach
        }
    }

    /// How many anchors a line spanning `span` of the lap may keep.
    func rideAnchorBudget(span: Double) -> Int {
        max(3, Int((span / track.totalLength * Self.rideAnchorsPerLap).rounded(.up)) + 1)
    }

    struct RideAnchor {
        var index: Int
        var arc: Double
        var sampleIndex: Int
        var world: SIMD2<Double>
    }

    /// Where each anchor sits on the map, in lap order.
    func rideAnchors() -> [RideAnchor] {
        guard let line = rideLine, line.curve == true else { return [] }
        return line.points.enumerated().compactMap { number, point in
            guard let arc = track.arcLength(of: point.at) else { return nil }
            let index = track.sampleIndex(atArcLength: arc)
            let sample = track.samples[index]
            return RideAnchor(index: number, arc: arc, sampleIndex: index,
                              world: sample.point + sample.normal * anchorOffset(across: point.across, at: index))
        }
    }

    func nearestRideAnchor(to point: CGPoint, _ view: MapView) -> RideAnchor? {
        rideAnchors()
            .map { ($0, hypot(view.screen($0.world).x - point.x, view.screen($0.world).y - point.y)) }
            .filter { $0.1 <= Self.rideAnchorReach }
            .min { $0.1 < $1.1 }?.0
    }

    /// A freehand stroke, or an old freehand line, as a few anchors.
    func anchoredRideLine(_ points: [(arc: Double, across: Double)], pull: Double, cut: Bool, limit: Int? = nil) -> TrackBlueprint.RideLine {
        let length = track.totalLength
        var unwrapped = points
        for index in unwrapped.indices.dropFirst() {
            var step = (unwrapped[index].arc - unwrapped[index - 1].arc).truncatingRemainder(dividingBy: length)
            if step > length / 2 { step -= length }
            if step < -length / 2 { step += length }
            unwrapped[index].arc = unwrapped[index - 1].arc + step
        }
        if let first = unwrapped.first, let last = unwrapped.last, last.arc < first.arc { unwrapped.reverse() }
        let span = (unwrapped.last?.arc ?? 0) - (unwrapped.first?.arc ?? 0)
        let kept = TrackGeometry.anchors(of: unwrapped.map { (at: $0.arc, across: $0.across) },
                                         limit: limit ?? rideAnchorBudget(span: span))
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
        if editingInside {
            for (number, line) in blueprint.insideLines.enumerated() where line.curve != true {
                let points = line.points.compactMap { point in track.arcLength(of: point.at).map { (arc: $0, across: point.across) } }
                guard points.count >= 2 else { continue }
                blueprint.insideLines[number] = .init(points: anchoredRideLine(points, pull: 0, cut: false).points, curve: true)
            }
            return
        }
        for (number, line) in blueprint.rideLines.enumerated() where line.curve != true {
            let points = line.points.compactMap { point in track.arcLength(of: point.at).map { (arc: $0, across: point.across) } }
            guard points.count >= 2 else { continue }
            blueprint.rideLines[number] = anchoredRideLine(points, pull: line.pull, cut: line.cut)
        }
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
        guard var line = rideLine, line.points.indices.contains(index) else { return }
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
        rideLine = line
    }

    /// A tap on the drawn line puts an anchor there, on the curve as it runs.
    /// Returns false when the tap was not on the line.
    func addRideAnchor(at point: CGPoint, _ view: MapView) -> Bool {
        guard let active = activeRide, rideLineHit(at: point, view) == active else { return false }
        let placement = track.placement(of: view.world(point))
        let index = placement.sampleIndex
        makeRideLineEditable()
        guard var line = rideLine else { return false }
        let arcs = line.points.map { track.arcLength(of: $0.at) ?? 0 }
        guard let start = arcs.first else { return false }
        let arc = placement.progress * track.totalLength
        let along = forward(start, arc)
        guard let slot = arcs.indices.dropFirst().first(where: { forward(start, arcs[$0]) > along }),
              forward(arcs[slot - 1], arc) >= Self.rideAnchorGap, forward(arc, arcs[slot]) >= Self.rideAnchorGap else { return false }
        guard let offset = lineOffset(active, at: index) else { return false }
        let across = anchorAcross(offset: offset, at: index)
        line.points.insert(.init(at: track.spot(atArcLength: arc), across: (across * 100).rounded() / 100), at: slot)
        if line.handles != nil {
            // The new anchor takes the automatic arm; the others keep theirs.
            let fresh = TrackGeometry.autoHandles(laidAnchors(line))[slot]
            line.handles?.insert(fresh, at: slot)
        }
        rideLine = line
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

    /// Every anchor's two arm ends, where the curve actually uses them
    /// (an arm past `armReach` of its gap shows shortened). All of them
    /// show, so a mouse can grab a handle without a click on the point first.
    func rideArmEnds() -> [RideArm] {
        guard let line = rideLine, line.curve == true else { return [] }
        let anchors = laidAnchors(line)
        let arms = rideArms(line)
        guard anchors.count == arms.count else { return [] }
        var ends: [RideArm] = []
        for focus in anchors.indices {
            let arm = arms[focus]
            for forward in [true, false] {
                let neighbour = forward ? focus + 1 : focus - 1
                let gap = anchors.indices.contains(neighbour) ? abs(anchors[neighbour].at - anchors[focus].at) : track.totalLength / 4
                let full = max(forward ? arm.along : arm.back, 1e-6)
                let scale = min(1, TrackGeometry.armReach * gap / full)
                let at = anchors[focus].at + (forward ? full : -full) * scale
                let across = anchors[focus].across + (forward ? arm.across : arm.backRise) * scale
                var arc = at.truncatingRemainder(dividingBy: track.totalLength)
                if arc < 0 { arc += track.totalLength }
                let index = track.sampleIndex(atArcLength: arc)
                let sample = track.samples[index]
                ends.append(RideArm(anchor: focus, forward: forward, world: sample.point + sample.normal * anchorOffset(across: across, at: index), sampleIndex: index))
            }
        }
        return ends
    }

    func nearestRideArm(to point: CGPoint, _ view: MapView) -> RideArm? {
        rideArmEnds()
            .map { ($0, hypot(view.screen($0.world).x - point.x, view.screen($0.world).y - point.y)) }
            .filter { $0.1 <= Self.rideAnchorReach }
            .min { $0.1 < $1.1 }?.0
    }

    /// Drags one arm end on its own: its length follows the finger along
    /// the lap (up to `armReach` of the gap) and its end follows it across.
    /// The other arm stays exactly where it was, so the anchor can be a
    /// corner; Smooth lines the two up again.
    func moveRideArm(_ index: Int, forward isForward: Bool, arc: Double, across: Double) {
        guard var line = rideLine, line.points.indices.contains(index) else { return }
        let anchors = laidAnchors(line)
        var arms = rideArms(line)
        let anchorArc = track.arcLength(of: line.points[index].at) ?? 0
        var length = isForward ? forward(anchorArc, arc) : forward(arc, anchorArc)
        if length > track.totalLength / 2 { length = 0 }   // dragged through the anchor
        let neighbour = isForward ? index + 1 : index - 1
        let gap = anchors.indices.contains(neighbour) ? abs(anchors[neighbour].at - anchors[index].at) : track.totalLength / 4
        length = max(0.02, min(length, TrackGeometry.armReach * gap))
        let rise = ((across - line.points[index].across) * 1000).rounded() / 1000
        // Pin the other arm where it is drawn now before this one moves.
        arms[index].backAcross = arms[index].backRise
        if isForward {
            arms[index].along = (length * 1000).rounded() / 1000
            arms[index].across = rise
        } else {
            arms[index].back = (length * 1000).rounded() / 1000
            arms[index].backAcross = rise
        }
        line.handles = arms
        rideLine = line
    }

    /// Removes anchor `index` and its arms. A line keeps two anchors.
    func deleteRideAnchor(_ index: Int) {
        guard var line = rideLine, line.points.indices.contains(index) else { return }
        guard line.points.count > 2 else {
            notice = "A line needs two points · Delete line removes it"
            return
        }
        line.points.remove(at: index)
        if line.handles?.indices.contains(index) == true { line.handles?.remove(at: index) }
        rideLine = line
        rideFocus = nil
        notice = "Point removed · Undo puts it back"
        FeedbackCenter.shared.controlPressed()
    }

    /// Lines the focused anchor's arms up again: same lengths, one straight
    /// direction through the anchor (the two arms' averaged), so no corner.
    func smoothRideAnchor(_ index: Int) {
        guard var line = rideLine, line.points.indices.contains(index) else { return }
        var arms = rideArms(line)
        // Average the two directions so neither side jumps.
        let out = arms[index].across / max(arms[index].along, 1e-9)
        let back = -arms[index].backRise / max(arms[index].back, 1e-9)
        let slope = (out + back) / 2
        arms[index].across = ((slope * arms[index].along) * 1000).rounded() / 1000
        arms[index].backAcross = nil
        line.handles = arms
        rideLine = line
        notice = "Arms lined up · the curve runs smooth through the point"
        FeedbackCenter.shared.controlPressed()
    }

    /// Puts the focused anchor's arms back to the automatic ones.
    func resetRideAnchor(_ index: Int) {
        guard var line = rideLine, line.points.indices.contains(index) else { return }
        var arms = rideArms(line)
        arms[index] = TrackGeometry.autoHandles(laidAnchors(line))[index]
        line.handles = arms
        rideLine = line
        notice = "Arms reset"
        FeedbackCenter.shared.controlPressed()
    }

    // MARK: - Scissors

    /// Longest gap a single tap of the scissors snips, along the lap.
    static let snipGap = 0.14

    /// A tap with the scissors: snips a short gap out of the picked line
    /// where it was touched.
    func snipRideLine(at point: CGPoint, _ view: MapView) {
        guard let active = activeRide, rideLineHit(at: point, view) == active else {
            notice = "Scissors: tap the picked line to snip it, or drag along it to cut a stretch out"
            return
        }
        let arc = track.placement(of: view.world(point)).progress * track.totalLength
        cutRideLine(from: arc - Self.snipGap / 2, to: arc + Self.snipGap / 2)
    }

    /// A drag with the scissors ends: the stretch of the picked line between
    /// where the drag began and where it ended is cut out.
    func finishRideCut() {
        defer { stroke = [] }
        guard let first = stroke.first, let last = stroke.last else { return }
        if lapGap(first.arc, last.arc) < 0.03 {
            cutRideLine(from: first.arc - Self.snipGap / 2, to: first.arc + Self.snipGap / 2)
        } else {
            cutRideLine(from: first.arc, to: last.arc)
        }
    }

    /// Cuts the stretch between two places on the lap out of the picked ride
    /// line. The line is sampled off its curve as it runs and what is left
    /// either side becomes its own line, so a cut in the middle leaves two;
    /// a cut off an end just shortens it. A jump the line opened in the cut
    /// stretch closes with it (a line drawn past a rail cuts a jump there;
    /// no line there, no jump). Nothing here touches a ship: a line is a
    /// design guide only.
    func cutRideLine(from a: Double, to b: Double) {
        makeRideLineEditable()
        guard let active = activeRide, let line = rideLine, line.curve == true, line.points.count >= 2 else {
            notice = "Scissors: draw a ride line first"
            return
        }
        let curve = TrackGeometry.curved(laidAnchors(line), handles: rideArms(line))
        guard let first = curve.first, let last = curve.last else { return }
        let length = track.totalLength
        func unwrapped(_ arc: Double) -> Double {
            var x = arc
            while x < first.at { x += length }
            while x - length >= first.at { x -= length }
            return x
        }
        var low = unwrapped(a)
        var high = unwrapped(b)
        if high < low { swap(&low, &high) }
        guard low <= last.at, high >= first.at, high - low > 0.01 else {
            notice = "Scissors: drag along the picked line to cut a stretch out"
            return
        }
        let before = curve.filter { $0.at < low - 1e-6 }
        let after = curve.filter { $0.at > high + 1e-6 }
        func piece(_ points: [(at: Double, across: Double)]) -> TrackBlueprint.RideLine? {
            guard points.count >= 3, let start = points.first?.at, let end = points.last?.at, end - start >= 0.1 else { return nil }
            return anchoredRideLine(points.map { (arc: $0.at, across: $0.across) }, pull: line.pull, cut: line.cut)
        }
        let pieces = [piece(before), piece(after)].compactMap { $0 }
        blueprint.rideLines.replaceSubrange(active ... active, with: pieces)
        rideLineIndex = min(active, max(0, blueprint.rideLines.count - 1))
        rideFocus = nil
        FeedbackCenter.shared.controlPressed()
        notice = pieces.isEmpty
            ? "Line cut away · Undo puts it back"
            : pieces.count == 2 ? "Cut out · the line is now two · Undo puts it back" : "Cut out · Undo puts it back"
    }

    /// Thins the line to fewer anchors, refitted to the curve as it runs:
    /// down to two or three a side, then a third fewer per press.
    func simplifyRideLine() {
        makeRideLineEditable()
        guard let line = rideLine, line.curve == true, line.points.count > 2 else {
            notice = "Nothing to thin · a line keeps two points"
            return
        }
        let curve = TrackGeometry.curved(laidAnchors(line), handles: rideArms(line))
        guard let first = curve.first, let last = curve.last else { return }
        let budget = rideAnchorBudget(span: last.at - first.at)
        let limit = max(2, min(budget, line.points.count * 2 / 3))
        rideLine = anchoredRideLine(curve.map { (arc: $0.at, across: $0.across) },
                                              pull: line.pull, cut: line.cut, limit: limit)
        rideFocus = nil
        let kept = rideLine?.points.count ?? 0
        notice = "\(line.points.count) → \(kept) points · Undo puts them back"
        FeedbackCenter.shared.controlPressed()
    }

    /// Anchors as knobs over the curve, each with its two Bezier handles:
    /// a square on a bar. The one under the pointer is the large one.
    func drawRideAnchors(in context: inout GraphicsContext, view: MapView) {
        let anchors = rideAnchors()
        for end in rideArmEnds() {
            guard let focus = anchors.first(where: { $0.index == end.anchor }) else { continue }
            let centre = view.screen(focus.world)
            let at = view.screen(end.world)
            let hot = rideFocus == end.anchor || drag == .rideArm(end.anchor, forward: end.forward)
            var bar = Path()
            bar.move(to: centre)
            bar.addLine(to: at)
            context.stroke(bar, with: .color(.white.opacity(hot ? 0.9 : 0.45)), lineWidth: hot ? 1.5 : 1)
            let grabbed = drag == .rideArm(end.anchor, forward: end.forward)
            let side: CGFloat = grabbed ? 13 : hot ? 10 : 8
            let square = Path(CGRect(x: at.x - side / 2, y: at.y - side / 2, width: side, height: side))
            context.fill(square, with: .color(Self.slopeGreen.opacity(hot ? 1 : 0.85)))
            context.stroke(square, with: .color(.white.opacity(hot ? 1 : 0.7)), lineWidth: 1.5)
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
