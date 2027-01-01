import SwiftUI
import simd
import WARBLECore

/// A fork's second road on the builder's map. It is built with the Fork Y
/// piece and the ordinary tools (`TrackBuilderView.roadSwitch`).
extension RailShapeEditor {
    static let forkOrange = Color(red: 1.0, green: 0.62, blue: 0.2)

    /// Road 1 between the Ys while road 2 is being built, and the other way round.
    func drawOtherRoad(in context: inout GraphicsContext, view: MapView) {
        guard let course, let fork = course.forks.first, fork.road != nil else { return }
        let onSecond = track.blueprint.isSecondRoad
        if onSecond {
            let between = course.samples.indices.filter { course.samples[$0].arcLength >= fork.splitArc && course.samples[$0].arcLength <= fork.joinArc }
            let left = between.map { view.screen(course.samples[$0].point + course.samples[$0].normal * course.leftWidth[$0]) }
            let right = between.map { view.screen(course.samples[$0].point - course.samples[$0].normal * course.rightWidth[$0]) }
            layRoad(left, right, in: &context, edge: .white.opacity(0.45))
        }
        let edges = fork.edges(main: course)
        let left = edges.left.map(view.screen), right = edges.right.map(view.screen)
        if !onSecond { layRoad(left, right, in: &context, edge: Self.forkOrange.opacity(0.8)) }
        // A deck where it bridges, red where it cannot be.
        for (marked, ink, fill) in [(fork.lift.map { $0 > 0.5 }, Color.white.opacity(0.95), Color.white.opacity(0.14)), (fork.blocked, Color.red, Color.red.opacity(0.35))] {
            var k = 0
            while k < marked.count {
                guard marked[k] else { k += 1; continue }
                var end = k
                while end + 1 < marked.count, marked[end + 1] { end += 1 }
                if end > k { layRoad(Array(left[k ... end]), Array(right[k ... end]), in: &context, edge: ink, fill: fill, wide: 2.4) }
                k = end + 1
            }
        }
    }

    private func layRoad(_ left: [CGPoint], _ right: [CGPoint], in context: inout GraphicsContext, edge: Color, fill: Color = .white.opacity(0.10), wide: CGFloat = 1.2) {
        guard left.count > 1 else { return }
        var tarmac = Path()
        tarmac.addLines(left + right.reversed())
        tarmac.closeSubpath()
        context.fill(tarmac, with: .color(fill))
        var rails = Path()
        rails.addLines(left)
        rails.move(to: right[0])
        rails.addLines(right)
        context.stroke(rails, with: .color(edge), lineWidth: wide)
    }

    /// A fork from before the Y: its second road as road.
    func drawForks(in context: inout GraphicsContext, view: MapView) {
        for fork in track.forks where fork.samples.count >= 2 && fork.road == nil {
            let edges = fork.edges(main: track)
            layRoad(edges.left.map(view.screen), edges.right.map(view.screen), in: &context, edge: Self.forkOrange.opacity(0.7))
        }
    }
}
