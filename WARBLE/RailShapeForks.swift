import SwiftUI
import simd
import WARBLECore

/// The Forks tool: a side road is drawn, like a ride line (Ian 2026-12-30:
/// "I never saw a side road ... build it that way"). Drag from the road, out
/// and back onto it; the points it keeps can be dragged afterwards.
extension RailShapeEditor {
    static let forkOrange = Color(red: 1.0, green: 0.62, blue: 0.2)
    /// How far the finger moves before the stroke takes another point.
    static let forkStrokeStep = 0.08
    /// The shortest and longest stretch of the lap a side road may span.
    static let forkSpan = (least: 0.8, mostShare: 0.6)

    func forkPanel(_ fork: TrackBlueprint.TrackFork) -> some View {
        let laid = track.forks.first
        let main = TrackBlueprint.TrackFork.mainSpanLength(split: fork.split, join: fork.join, arcLength: { track.arcLength(of: $0) }, totalLength: track.totalLength)
        return panel("Side road", close: { forkPanelShown = false }, accent: Self.forkOrange) {
            if let laid, let main {
                Text(String(format: "Main road %.1f · side road %.1f", main, laid.totalLength))
                    .font(.figure(11))
                Text(laid.totalLength < main - 0.05 ? "A short cut: \(Int(((1 - laid.totalLength / main) * 100).rounded()))% shorter."
                    : laid.totalLength > main + 0.05 ? "The long way: \(Int(((laid.totalLength / main - 1) * 100).rounded()))% longer."
                    : "The same distance as the main road.")
                    .font(.text(10))
                    .foregroundStyle(.white.opacity(0.7))
            }
            if fork.path == nil {
                Text("This one was made with the old bypass buttons. Draw it again to shape it by hand.")
                    .font(.text(10))
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("Drag a point to reshape it. Draw again to replace it.")
                    .font(.text(10))
                    .foregroundStyle(.white.opacity(0.7))
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button(role: .destructive) {
                blueprint.forks = []
                notice = "Side road removed"
            } label: {
                Label("Remove side road", systemImage: "trash")
                    .font(.text(11, .semibold))
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.bordered)
            .tint(.red)
        }
    }

    // MARK: Drawing it

    func grabFork(_ start: CGPoint, _ view: MapView) -> Drag? {
        forkPanelShown = true
        // On one of its points: move it.
        if let path = blueprint.forks.first?.path {
            let near = path.enumerated().map { (index: $0.offset, gap: hypot(view.screen($0.element).x - start.x, view.screen($0.element).y - start.y)) }
                .min { $0.gap < $1.gap }
            if let near, near.gap < 24 {
                FeedbackCenter.shared.tap()
                return hold(.forkAnchor(near.index), at: path[near.index], near: nil)
            }
        }
        // On the road: a fresh side road starts here.
        guard roadPlacement(start, view) != nil else { return nil }
        forkStroke = [view.world(start)]
        return hold(.forkStroke, at: view.world(start), near: nil)
    }

    func extendForkStroke(to point: SIMD2<Double>) {
        guard let last = forkStroke.last, simd_distance(last, point) >= Self.forkStrokeStep else { return }
        forkStroke.append(point)
    }

    func moveForkAnchor(_ index: Int, to point: SIMD2<Double>) {
        guard blueprint.forks.indices.contains(0), var path = blueprint.forks[0].path, path.indices.contains(index) else { return }
        path[index] = SIMD2((point.x * 100).rounded() / 100, (point.y * 100).rounded() / 100)
        blueprint.forks[0].path = path
    }

    func finishForkStroke() {
        defer { forkStroke = [] }
        guard let first = forkStroke.first, let last = forkStroke.last, forkStroke.count >= 4 else {
            notice = "Drag from the road, out and back onto it"
            return
        }
        let from = track.placement(of: first), to = track.placement(of: last)
        guard to.offset <= track.halfWidth(.left, index: to.sampleIndex), -to.offset <= track.halfWidth(.right, index: to.sampleIndex) else {
            notice = "End the side road back on the main road"
            return
        }
        // Whichever end is earlier on the lap is the split; the stroke may be
        // drawn either way round.
        var points = forkStroke
        var splitArc = from.progress * track.totalLength, joinArc = to.progress * track.totalLength
        var span = joinArc - splitArc
        if span < 0 { span += track.totalLength }
        if span > track.totalLength / 2 {
            points.reverse()
            swap(&splitArc, &joinArc)
            span = track.totalLength - span
        }
        guard span >= Self.forkSpan.least else {
            notice = "Too short · end it further along the road"
            return
        }
        guard span <= track.totalLength * Self.forkSpan.mostShare else {
            notice = "Too long · a side road spans part of the lap"
            return
        }
        // Keep only the points that carry its shape, and none on the main
        // road itself: the curve leaves and rejoins along the road by itself.
        let inner = points.dropFirst().dropLast().filter { point in
            let placement = track.placement(of: point)
            return abs(placement.offset) > track.halfWidth(placement.offset >= 0 ? .left : .right, index: placement.sampleIndex) * 0.6
        }
        var kept = Self.thinned(Array(inner), tolerance: 0.12)
        while kept.count > 8 { kept = Self.thinned(kept, tolerance: 0.12 * Double(kept.count) / 6) }
        guard !kept.isEmpty else {
            notice = "Draw it out past the edge of the road"
            return
        }
        var next = blueprint
        next.forks = [TrackBlueprint.TrackFork(
            split: track.spot(atArcLength: splitArc),
            join: track.spot(atArcLength: joinArc),
            alternate: [],
            path: kept.map { SIMD2(($0.x * 100).rounded() / 100, ($0.y * 100).rounded() / 100) }
        )]
        guard TrackGeometry(blueprint: next).forks.first != nil else {
            notice = "That side road didn't take · try again"
            return
        }
        blueprint = next
        forkPanelShown = true
        notice = "Side road drawn · drag a point to reshape it"
        FeedbackCenter.shared.controlPressed()
    }

    /// The fewest points that stay within `tolerance` of the drawn line.
    static func thinned(_ points: [SIMD2<Double>], tolerance: Double) -> [SIMD2<Double>] {
        guard points.count > 2 else { return points }
        var keep = [Bool](repeating: false, count: points.count)
        keep[0] = true
        keep[points.count - 1] = true
        var spans = [(0, points.count - 1)]
        while let (a, b) = spans.popLast() {
            guard b > a + 1 else { continue }
            let edge = points[b] - points[a], length = simd_length(edge)
            var worst = a, most = 0.0
            for k in a + 1 ..< b {
                let d = points[k] - points[a]
                let gap = length > 1e-9 ? abs(d.x * edge.y - d.y * edge.x) / length : simd_length(d)
                if gap > most { most = gap; worst = k }
            }
            if most > tolerance {
                keep[worst] = true
                spans.append((a, worst))
                spans.append((worst, b))
            }
        }
        // One point in the middle at least, so a plain bow keeps its bulge.
        if !keep[1 ..< points.count - 1].contains(true) { keep[points.count / 2] = true }
        return points.indices.filter { keep[$0] }.map { points[$0] }
    }

    // MARK: On the map

    /// The side road as road, always; its points and ends with the tool open.
    func drawForks(in context: inout GraphicsContext, view: MapView) {
        let editing = tool == .forks
        for fork in track.forks where fork.samples.count >= 2 {
            var span = fork.joinArc - fork.splitArc
            if span < 0 { span += track.totalLength }
            var left: [CGPoint] = [], right: [CGPoint] = []
            for sample in fork.samples {
                let main = track.sampleIndex(atArcLength: fork.splitArc + sample.arcLength / fork.totalLength * span)
                left.append(view.screen(sample.point + sample.normal * track.leftWidth[main]))
                right.append(view.screen(sample.point - sample.normal * track.rightWidth[main]))
            }
            var tarmac = Path()
            tarmac.addLines(left + right.reversed())
            tarmac.closeSubpath()
            context.fill(tarmac, with: .color(.white.opacity(0.12)))
            var rails = Path()
            rails.addLines(left)
            rails.move(to: right[0])
            rails.addLines(right)
            context.stroke(rails, with: .color(Self.forkOrange.opacity(editing ? 0.95 : 0.7)), lineWidth: editing ? 1.8 : 1.2)
            guard editing else { continue }
            var middle = Path()
            middle.addLines(fork.samples.map { view.screen($0.point) })
            context.stroke(middle, with: .color(Self.forkOrange.opacity(0.6)), style: StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
            for end in [fork.samples[0].point, fork.samples[fork.samples.count - 1].point] {
                let point = view.screen(end)
                let dot = Path(ellipseIn: CGRect(x: point.x - 5, y: point.y - 5, width: 10, height: 10))
                context.fill(dot, with: .color(Self.forkOrange))
                context.stroke(dot, with: .color(.white), lineWidth: 1.5)
            }
        }
        guard editing else { return }
        for anchor in blueprint.forks.first?.path ?? [] {
            let point = view.screen(anchor)
            let dot = Path(ellipseIn: CGRect(x: point.x - 7, y: point.y - 7, width: 14, height: 14))
            context.fill(dot, with: .color(.white))
            context.stroke(dot, with: .color(Self.forkOrange), lineWidth: 2.5)
        }
        if forkStroke.count >= 2 {
            var path = Path()
            path.addLines(forkStroke.map { view.screen($0) })
            context.stroke(path, with: .color(.white), style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round, dash: [6, 4]))
        }
    }
}
