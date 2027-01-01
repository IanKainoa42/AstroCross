import SwiftUI
import WARBLECore

/// Guard rails: stretches of edge that hold a ship in with the bumpers off
/// (Ian 2027-01-01: "I should be able to lay out like guard rails"). Laid like
/// a berm: two taps on a rail, drag the ends, hold to remove.
extension RailShapeEditor {
    static let guardWhite = Color(red: 0.95, green: 0.97, blue: 1.0)

    func tappedGuard(_ point: CGPoint, _ view: MapView) {
        guard let mark = nearestRail(to: point, view) else {
            notice = bermStart == nil ? "Tap on an edge to start a guard rail" : "Guard rail cancelled"
            bermStart = nil
            return
        }
        guard let start = bermStart, start.side == mark.side else {
            bermStart = mark
            notice = "Tap further along the same edge to end it"
            return
        }
        guard let run = stretch(from: start.arc, to: mark.arc) else {
            notice = "Tap further along the edge to end the guard rail"
            return
        }
        guard blueprint.guardRails.count < TrackBlueprint.guardRailLimit else {
            notice = "That is as many guard rails as a track can carry"
            bermStart = nil
            return
        }
        blueprint.guardRails.append(.init(side: mark.side, from: track.spot(atArcLength: run.from), to: track.spot(atArcLength: run.to)))
        bermStart = nil
        FeedbackCenter.shared.controlPressed()
    }

    func heldGuard(_ point: CGPoint, _ view: MapView) {
        guard let mark = nearestRail(to: point, view),
              let hit = blueprint.guardRails.lastIndex(where: { $0.side == mark.side && covers($0, mark.arc) }) else {
            notice = "No guard rail there to remove"
            return
        }
        blueprint.guardRails.remove(at: hit)
        bermStart = nil
        FeedbackCenter.shared.controlPressed()
    }

    func grabGuard(_ start: CGPoint, _ view: MapView) -> Drag? {
        var best: (drag: Drag, at: SIMD2<Double>, distance: CGFloat)?
        for (index, rail) in blueprint.guardRails.enumerated() {
            for (from, spot) in [(true, rail.from), (false, rail.to)] {
                guard let arc = track.arcLength(of: spot) else { continue }
                let at = track.railPoint(rail.side, index: track.sampleIndex(atArcLength: arc))
                let distance = start.distance(to: view.screen(at))
                if distance < Self.reach, distance < (best?.distance ?? .infinity) { best = (.guardEnd(index, from: from), at, distance) }
            }
        }
        guard let best else { return nil }
        bermStart = nil
        return hold(best.drag, at: best.at, near: nil)
    }

    func dragGuard(_ index: Int, from: Bool, toArc arc: Double) {
        guard blueprint.guardRails.indices.contains(index),
              let other = track.arcLength(of: from ? blueprint.guardRails[index].to : blueprint.guardRails[index].from) else { return }
        var run = (from ? other - arc : arc - other).truncatingRemainder(dividingBy: track.totalLength)
        if run < 0 { run += track.totalLength }
        guard run >= 0.1, run <= track.totalLength / 2 else { return }
        let spot = track.spot(atArcLength: arc)
        if from { blueprint.guardRails[index].from = spot } else { blueprint.guardRails[index].to = spot }
    }

    /// Drawn whatever tool is open: a white rail with posts, just outside the edge.
    func drawGuards(in context: inout GraphicsContext, view: MapView) {
        let count = track.samples.count
        var rail = Path(), posts = Path()
        for side in RailSide.allCases {
            let laid = side == .left ? track.guardLeft : track.guardRight
            func at(_ i: Int, _ out: Double) -> CGPoint {
                view.screen(track.railPoint(side, index: i) + track.samples[i].normal * (side.sign * out))
            }
            for i in 0 ..< count where laid[i] {
                let next = (i + 1) % count
                if laid[next] {
                    rail.move(to: at(i, 0.03))
                    rail.addLine(to: at(next, 0.03))
                }
                if i.isMultiple(of: 6) {
                    posts.move(to: at(i, 0))
                    posts.addLine(to: at(i, 0.07))
                }
            }
        }
        let share = tool == .guards ? 1 : 0.75
        context.stroke(rail, with: .color(Self.guardWhite.opacity(share)), style: StrokeStyle(lineWidth: 3.5, lineCap: .round))
        context.stroke(posts, with: .color(Self.guardWhite.opacity(share)), style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
        guard tool == .guards else { return }
        for stretch in blueprint.guardRails {
            for spot in [stretch.from, stretch.to] {
                guard let arc = track.arcLength(of: spot) else { continue }
                let point = view.screen(track.railPoint(stretch.side, index: track.sampleIndex(atArcLength: arc)))
                let dot = Path(ellipseIn: CGRect(x: point.x - 5, y: point.y - 5, width: 10, height: 10))
                context.fill(dot, with: .color(.white))
                context.stroke(dot, with: .color(.red), lineWidth: 2)
            }
        }
        if let start = bermStart {
            let point = view.screen(track.railPoint(start.side, index: track.sampleIndex(atArcLength: start.arc)))
            let ring = Path(ellipseIn: CGRect(x: point.x - 9, y: point.y - 9, width: 18, height: 18))
            context.fill(ring, with: .color(.red))
            context.stroke(ring, with: .color(.white), lineWidth: 2)
        }
    }
}
