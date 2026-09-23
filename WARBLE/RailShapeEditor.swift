import SwiftUI
import UIKit
import WARBLECore
import simd

/// What a tap on the builder's map does.
enum ShapeTool: String, CaseIterable, Identifiable {
    case rails = "Shape Rails"
    case berms = "Paint Berms"
    case inside = "Paint Inside"

    var id: Self { self }

    var hint: String {
        switch self {
        case .rails: "Tap a rail: handle · drag it in/out · tap it: push & reach · hold: remove"
        case .berms: "Tap two points on a rail: berm · hold a berm: remove"
        case .inside: "Tap two points down the middle: inside berm · hold one: remove"
        }
    }
}

/// The builder's map. Pinch and drag to look around; tap a rail to put a
/// handle on it, drag the handle square to the road to push that rail out or
/// pull it in, hold it to take it off. In berm mode two taps on one rail
/// paint a berm between them, the short way round, and holding a berm
/// scrapes it off.
struct RailShapeEditor: View {
    @Binding var blueprint: TrackBlueprint
    let track: TrackGeometry
    let tool: ShapeTool
    var tint: Color = .cyan

    @State private var zoom: CGFloat = 1
    @State private var pan: CGSize = .zero
    @State private var pinchStart: (zoom: CGFloat, pan: CGSize, anchor: CGPoint)?
    @State private var panStart: CGSize = .zero
    @State private var dragging: Int?
    @State private var dragFrom = 0.0
    /// The map's fit, held still while a handle is dragged so the map never
    /// rescales under the finger as the rail moves out.
    @State private var dragFit: MapFit?
    @State private var bermStart: BermMark?
    /// The first tap of an inside berm being painted, in arc length.
    @State private var insideStart: Double?
    /// The handle whose push and reach sliders are up.
    @State private var selected: Int?
    @State private var notice: String?

    /// The first tap of a berm being painted.
    struct BermMark: Equatable {
        var side: RailSide
        var arc: Double
    }

    static let violet = Color(red: 0.82, green: 0.35, blue: 1.0)
    static let insideBlue = Color(red: 0.35, green: 0.85, blue: 1.0)
    static let mint = Color(red: 0.45, green: 1.0, blue: 0.75)
    static let maximumZoom: CGFloat = 12
    /// How close, in points, a tap has to land to a rail or a handle.
    static let reach: CGFloat = 26

    var body: some View {
        GeometryReader { proxy in
            let view = mapView(size: proxy.size)
            ZStack(alignment: .topTrailing) {
                Canvas { context, _ in
                    if let view { draw(in: &context, view: view) }
                }
                MapGestureSurface(
                    onTap: { point in if let view { tapped(point, view) } },
                    onHold: { point in if let view { held(point, view) } },
                    onPan: { phase, start, move in if let view { panned(phase, start, move, view) } },
                    onPinch: { phase, scale, anchor in if let view { pinched(phase, scale, anchor, view) } },
                    onScroll: { phase, move in scrolled(phase, move) }
                )
                zoomControls
                    .padding(10)
            }
            .overlay(alignment: .bottomTrailing) {
                if tool == .rails, let index = selected, blueprint.handles.indices.contains(index) {
                    handlePanel(index)
                        .padding(10)
                }
            }
            .overlay(alignment: .bottomLeading) {
                Text(notice ?? tool.hint)
                    .font(.system(size: 10, weight: .semibold, design: .rounded))
                    .foregroundStyle(notice == nil ? .white.opacity(0.55) : .orange)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(Color.black.opacity(0.6)))
                    .padding(10)
                    .allowsHitTesting(false)
            }
        }
        .clipped()
        .onChange(of: tool) { bermStart = nil; insideStart = nil; selected = nil; notice = nil }
        .onChange(of: blueprint.pieces) { bermStart = nil; insideStart = nil; selected = nil }
    }

    /// Push and reach for the selected handle: how far it moves its rail,
    /// and how far along the rail the bulge eases out each way.
    private func handlePanel(_ index: Int) -> some View {
        let handle = blueprint.handles[index]
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Handle \(index + 1) · \(handle.side == .left ? "left" : "right") rail")
                    .font(.system(size: 11, weight: .bold, design: .rounded))
                Spacer()
                Button {
                    selected = nil
                } label: {
                    Image(systemName: "xmark.circle.fill").font(.system(size: 14))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close handle sliders")
            }
            slider("Push", value: Binding(
                get: { blueprint.handles[index].offset },
                set: { blueprint.handles[index].offset = ($0 * 100).rounded() / 100 }
            ), in: -0.4 ... 1.5, format: "%+.2f")
            slider("Reach", value: Binding(
                get: { blueprint.handles[index].reach ?? TrackGeometry.handleReach },
                set: { blueprint.handles[index].reach = ($0 * 20).rounded() / 20 }
            ), in: 0.2 ... 5, format: "%.2f")
        }
        .padding(10)
        .frame(width: 230)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.black.opacity(0.78)))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.cyan.opacity(0.5), lineWidth: 1))
        .foregroundStyle(.white)
    }

    private func slider(_ label: String, value: Binding<Double>, in range: ClosedRange<Double>, format: String) -> some View {
        HStack(spacing: 6) {
            Text(label)
                .font(.system(size: 10, weight: .semibold))
                .frame(width: 40, alignment: .leading)
            Slider(value: value, in: range)
                .tint(.cyan)
            Text(String(format: format, value.wrappedValue))
                .font(.system(size: 10, design: .monospaced))
                .frame(width: 40, alignment: .trailing)
        }
    }

    private var zoomControls: some View {
        VStack(spacing: 6) {
            zoomButton("plus", label: "Zoom In") { zoomBy(1.5) }
            zoomButton("minus", label: "Zoom Out") { zoomBy(1 / 1.5) }
            zoomButton("arrow.down.right.and.arrow.up.left", label: "Reset Zoom") {
                withAnimation(.easeOut(duration: 0.2)) {
                    zoom = 1
                    pan = .zero
                }
            }
        }
    }

    private func zoomButton(_ symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .bold))
                .frame(width: 30, height: 30)
                .background(Circle().fill(Color.black.opacity(0.7)))
                .overlay(Circle().stroke(Color.white.opacity(0.2), lineWidth: 1))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private func zoomBy(_ factor: CGFloat) {
        let next = min(Self.maximumZoom, max(1, zoom * factor))
        withAnimation(.easeOut(duration: 0.15)) {
            pan = CGSize(width: pan.width * next / zoom, height: pan.height * next / zoom)
            zoom = next
        }
    }

    // MARK: - Map

    /// World to screen and back, with the pinch and pan on top of a fit
    /// round the rails as they stand -- held still while a handle is being
    /// dragged, so the map never rescales under the finger.
    struct MapView {
        let fit: MapFit
        let zoom: CGFloat
        let pan: CGSize

        private var middle: CGPoint { CGPoint(x: fit.size.width / 2, y: fit.size.height / 2) }

        func screen(_ point: SIMD2<Double>) -> CGPoint {
            let base = fit.map(point)
            return CGPoint(
                x: middle.x + (base.x - middle.x) * zoom + pan.width,
                y: middle.y + (base.y - middle.y) * zoom + pan.height
            )
        }

        /// A drag on screen as a move on the track, y up.
        func world(_ move: CGSize) -> SIMD2<Double> {
            let perPoint = 1 / (fit.scale * Double(zoom))
            return SIMD2(Double(move.width) * perPoint, -Double(move.height) * perPoint)
        }
    }

    private func mapView(size: CGSize) -> MapView? {
        if let dragFit, dragFit.size == size { return MapView(fit: dragFit, zoom: zoom, pan: pan) }
        guard let first = track.samples.first else { return nil }
        // Both rails as they stand and every handle's knob, so a rail pushed
        // a long way out is still on the map at the widest zoom.
        var low = first.point
        var high = first.point
        for index in track.samples.indices {
            for side in RailSide.allCases {
                let point = track.railPoint(side, index: index)
                low = simd_min(low, point)
                high = simd_max(high, point)
            }
        }
        for handle in blueprint.handles {
            guard let knob = handlePoint(handle)?.knob else { continue }
            low = simd_min(low, knob)
            high = simd_max(high, knob)
        }
        let margin = 0.1
        guard let fit = MapFit(points: [low - margin, high + margin], size: size, inset: 12) else { return nil }
        return MapView(fit: fit, zoom: zoom, pan: pan)
    }

    /// Where a handle's rail landed, where the handle asked for it (the
    /// knob), how far the geometry held it short, and the sample it's on.
    private func handlePoint(_ handle: TrackBlueprint.RailHandle) -> (rail: SIMD2<Double>, knob: SIMD2<Double>, held: Double, index: Int)? {
        guard let arc = track.arcLength(of: handle.at) else { return nil }
        let index = track.sampleIndex(atArcLength: arc)
        let rail = track.railPoint(handle.side, index: index)
        let held = handle.side == .left ? track.heldLeft[index] : track.heldRight[index]
        let outward = track.samples[index].normal * handle.side.sign
        return (rail, rail + outward * held, held, index)
    }

    private func nearestHandle(to point: CGPoint, _ view: MapView) -> Int? {
        var best: (index: Int, distance: CGFloat)?
        for (index, handle) in blueprint.handles.enumerated() {
            guard let spot = handlePoint(handle) else { continue }
            let distance = point.distance(to: view.screen(spot.knob))
            if distance < Self.reach, distance < (best?.distance ?? .infinity) {
                best = (index, distance)
            }
        }
        return best?.index
    }

    /// The nearest point down the middle of the road, in arc length.
    private func nearestCentre(to point: CGPoint, _ view: MapView) -> Double? {
        var best: (arc: Double, distance: CGFloat)?
        for index in track.samples.indices {
            let distance = point.distance(to: view.screen(track.samples[index].point))
            if distance < Self.reach, distance < (best?.distance ?? .infinity) {
                best = (track.samples[index].arcLength, distance)
            }
        }
        return best?.arc
    }

    /// Two taps round the lap as a stretch the short way round.
    private func stretch(from start: Double, to end: Double) -> (from: Double, to: Double)? {
        let length = track.totalLength
        var ahead = (end - start).truncatingRemainder(dividingBy: length)
        if ahead < 0 { ahead += length }
        guard min(ahead, length - ahead) > 0.1 else { return nil }
        return ahead <= length / 2 ? (start, end) : (end, start)
    }

    private func nearestRail(to point: CGPoint, _ view: MapView) -> BermMark? {
        var best: (mark: BermMark, distance: CGFloat)?
        for index in track.samples.indices {
            for side in RailSide.allCases {
                let distance = point.distance(to: view.screen(track.railPoint(side, index: index)))
                if distance < Self.reach, distance < (best?.distance ?? .infinity) {
                    best = (BermMark(side: side, arc: track.samples[index].arcLength), distance)
                }
            }
        }
        return best?.mark
    }

    // MARK: - Gestures

    private func tapped(_ point: CGPoint, _ view: MapView) {
        notice = nil
        switch tool {
        case .rails:
            if let index = nearestHandle(to: point, view) {
                selected = selected == index ? nil : index
                return
            }
            guard let mark = nearestRail(to: point, view) else {
                selected = nil
                return
            }
            blueprint.handles.append(.init(side: mark.side, at: track.spot(atArcLength: mark.arc), offset: 0))
            selected = blueprint.handles.count - 1
        case .berms:
            guard let mark = nearestRail(to: point, view) else {
                bermStart = nil
                return
            }
            guard let start = bermStart, start.side == mark.side else {
                bermStart = mark
                return
            }
            guard let run = stretch(from: start.arc, to: mark.arc) else {
                notice = "Tap further along the rail to end the berm"
                return
            }
            blueprint.berms.append(.init(
                side: mark.side,
                from: track.spot(atArcLength: run.from),
                to: track.spot(atArcLength: run.to)
            ))
            bermStart = nil
        case .inside:
            guard let arc = nearestCentre(to: point, view) else {
                insideStart = nil
                return
            }
            guard let start = insideStart else {
                insideStart = arc
                return
            }
            guard let run = stretch(from: start, to: arc) else {
                notice = "Tap further along the road to end the inside berm"
                return
            }
            // A track still drawing its inside berms off the rail berms
            // takes them on as painted first, so this one adds to them.
            if blueprint.insideBerms == nil {
                blueprint = blueprint.paintingInsideBerms(from: track)
            }
            blueprint.insideBerms?.append(.init(
                side: .left,
                from: track.spot(atArcLength: run.from),
                to: track.spot(atArcLength: run.to)
            ))
            insideStart = nil
        }
    }

    private func held(_ point: CGPoint, _ view: MapView) {
        notice = nil
        switch tool {
        case .rails:
            guard let index = nearestHandle(to: point, view) else {
                notice = "No handle there to remove"
                return
            }
            blueprint.handles.remove(at: index)
            selected = nil
            FeedbackCenter.shared.controlPressed()
        case .berms:
            guard let mark = nearestRail(to: point, view) else { return }
            let before = blueprint.berms.count
            blueprint.berms.removeAll { $0.side == mark.side && covers($0, mark.arc) }
            if blueprint.berms.count == before {
                notice = "No berm painted there"
            } else {
                bermStart = nil
                FeedbackCenter.shared.controlPressed()
            }
        case .inside:
            guard let arc = nearestCentre(to: point, view) else { return }
            if blueprint.insideBerms == nil {
                blueprint = blueprint.paintingInsideBerms(from: track)
            }
            let before = blueprint.insideBerms?.count ?? 0
            blueprint.insideBerms?.removeAll { covers($0, arc) }
            if (blueprint.insideBerms?.count ?? 0) == before {
                notice = "No inside berm painted there"
            } else {
                insideStart = nil
                FeedbackCenter.shared.controlPressed()
            }
        }
    }

    private func covers(_ stretch: TrackBlueprint.BermStretch, _ arc: Double) -> Bool {
        guard let from = track.arcLength(of: stretch.from), var to = track.arcLength(of: stretch.to) else { return false }
        if to <= from { to += track.totalLength }
        let at = arc < from ? arc + track.totalLength : arc
        return at <= to
    }

    private func panned(_ phase: UIGestureRecognizer.State, _ start: CGPoint, _ move: CGSize, _ view: MapView) {
        switch phase {
        case .began:
            notice = nil
            if tool == .rails, let index = nearestHandle(to: start, view) {
                dragging = index
                selected = index
                dragFrom = blueprint.handles[index].offset
                dragFit = view.fit
            } else {
                panStart = pan
            }
        case .changed:
            if let index = dragging, blueprint.handles.indices.contains(index) {
                let handle = blueprint.handles[index]
                guard let spot = handlePoint(handle) else { return }
                let outward = track.samples[spot.index].normal * handle.side.sign
                // No limit: whatever the rail can't take, the geometry eases
                // back and the knob shows as asked → got.
                let offset = dragFrom + simd_dot(view.world(move), outward)
                blueprint.handles[index].offset = (offset * 200).rounded() / 200
            } else if dragging == nil {
                pan = CGSize(width: panStart.width + move.width, height: panStart.height + move.height)
            }
        default:
            dragging = nil
            dragFit = nil
        }
    }

    private func pinched(_ phase: UIGestureRecognizer.State, _ scale: CGFloat, _ anchor: CGPoint, _ view: MapView) {
        switch phase {
        case .began:
            pinchStart = (zoom, pan, anchor)
        case .changed:
            guard let start = pinchStart else { return }
            let next = min(Self.maximumZoom, max(1, start.zoom * scale))
            let middle = CGPoint(x: view.fit.size.width / 2, y: view.fit.size.height / 2)
            // Whatever was under the fingers when the pinch began stays under them.
            let ratio = next / start.zoom
            zoom = next
            pan = CGSize(
                width: anchor.x - middle.x - (start.anchor.x - middle.x - start.pan.width) * ratio,
                height: anchor.y - middle.y - (start.anchor.y - middle.y - start.pan.height) * ratio
            )
        default:
            pinchStart = nil
        }
    }

    private func scrolled(_ phase: UIGestureRecognizer.State, _ move: CGSize) {
        switch phase {
        case .began:
            panStart = pan
        case .changed:
            pan = CGSize(width: panStart.width + move.width, height: panStart.height + move.height)
        default:
            break
        }
    }

    // MARK: - Drawing

    private func draw(in context: inout GraphicsContext, view: MapView) {
        let count = track.samples.count
        let step = zoom > 3 ? 1 : 2
        let indices = Array(stride(from: 0, to: count, by: step))
        let left = indices.map { view.screen(track.railPoint(.left, index: $0)) }
        let right = indices.map { view.screen(track.railPoint(.right, index: $0)) }

        // The ground and everything on it first, then the decks, so a
        // bridge covers the road it crosses -- berms and all.
        let runs = track.levelRuns(indices, length: 8)
        for raised in [false, true] {
            // One fill per level: runs filled one by one each half-cleared
            // the seam they share, leaving a hairline of the berm beneath.
            var tarmac = Path()
            for run in runs where run.raised == raised {
                tarmac.addLines(run.slots.map { left[$0] } + run.slots.reversed().map { right[$0] })
                tarmac.closeSubpath()
            }
            if raised {
                context.blendMode = .clear
                context.fill(tarmac, with: .color(.black))
                context.blendMode = .normal
            }
            context.fill(tarmac, with: .color(.white.opacity(0.12)))
            for run in runs where run.raised == raised {
                var rails = Path()
                rails.addLines(run.slots.map { left[$0] })
                rails.move(to: right[run.slots[0]])
                rails.addLines(run.slots.map { right[$0] })
                context.stroke(rails, with: .color(tint.opacity(0.85)), lineWidth: 1.2)
            }
            // Berms as the rail actually carries them, merges and all.
            for side in RailSide.allCases {
                let berm = track.bermLine(side, indices: indices, rail: side == .left ? left : right, raised: raised)
                context.stroke(berm, with: .color(Self.violet.opacity(0.95)), style: StrokeStyle(lineWidth: 3.5, lineCap: .round))
            }
            // Inside berms down the middle, where they hold.
            var inside = Path()
            for (slot, index) in indices.enumerated() where track.isRaised(index) == raised {
                let next = indices[(slot + 1) % indices.count]
                guard track.centerBerm(at: index) >= 0.5, track.centerBerm(at: next) >= 0.5 else { continue }
                inside.move(to: view.screen(track.samples[index].point))
                inside.addLine(to: view.screen(track.samples[next].point))
            }
            context.stroke(inside, with: .color(Self.insideBlue.opacity(tool == .inside ? 1 : 0.7)), style: StrokeStyle(lineWidth: tool == .inside ? 3 : 2, lineCap: .round))
        }

        // Where each painted inside berm starts and ends.
        if tool == .inside {
            for stretch in blueprint.insideBerms ?? [] {
                for spot in [stretch.from, stretch.to] {
                    guard let arc = track.arcLength(of: spot) else { continue }
                    let point = view.screen(track.samples[track.sampleIndex(atArcLength: arc)].point)
                    context.fill(Path(ellipseIn: CGRect(x: point.x - 4, y: point.y - 4, width: 8, height: 8)), with: .color(.white))
                    context.stroke(Path(ellipseIn: CGRect(x: point.x - 4, y: point.y - 4, width: 8, height: 8)), with: .color(Self.insideBlue), lineWidth: 2)
                }
            }
            if let start = insideStart {
                let point = view.screen(track.samples[track.sampleIndex(atArcLength: start)].point)
                let ring = Path(ellipseIn: CGRect(x: point.x - 9, y: point.y - 9, width: 18, height: 18))
                context.fill(ring, with: .color(Self.insideBlue))
                context.stroke(ring, with: .color(.white), lineWidth: 2)
            }
        }

        // Rhythm pockets: laid by their piece's sliders, not by hand.
        for handle in track.rhythmHandles {
            guard let spot = handlePoint(handle) else { continue }
            let knob = view.screen(spot.knob)
            let outward = track.samples[spot.index].normal * handle.side.sign
            let rest = view.screen(spot.knob - outward * handle.offset)
            var stalk = Path()
            stalk.move(to: rest)
            stalk.addLine(to: knob)
            context.stroke(stalk, with: .color(Self.mint.opacity(0.6)), style: StrokeStyle(lineWidth: 2, dash: [3, 3]))
            let dot = Path(ellipseIn: CGRect(x: knob.x - 5, y: knob.y - 5, width: 10, height: 10))
            context.fill(dot, with: .color(Self.mint.opacity(0.9)))
            context.stroke(dot, with: .color(.black.opacity(0.8)), lineWidth: 1.5)
        }

        // Where each painted stretch starts and ends.
        if tool == .berms {
            for stretch in blueprint.berms {
                for spot in [stretch.from, stretch.to] {
                    guard let arc = track.arcLength(of: spot) else { continue }
                    let point = view.screen(track.railPoint(stretch.side, index: track.sampleIndex(atArcLength: arc)))
                    context.fill(Path(ellipseIn: CGRect(x: point.x - 4, y: point.y - 4, width: 8, height: 8)), with: .color(.white))
                    context.stroke(Path(ellipseIn: CGRect(x: point.x - 4, y: point.y - 4, width: 8, height: 8)), with: .color(Self.violet), lineWidth: 2)
                }
            }
            if let start = bermStart {
                let point = view.screen(track.railPoint(start.side, index: track.sampleIndex(atArcLength: start.arc)))
                let ring = Path(ellipseIn: CGRect(x: point.x - 9, y: point.y - 9, width: 18, height: 18))
                context.fill(ring, with: .color(Self.violet))
                context.stroke(ring, with: .color(.white), lineWidth: 2)
            }
        }

        // Handles: a stalk from where the rail would be to the knob, where
        // the handle asks it to be. Held short, a ring marks where the rail
        // actually landed and the label reads asked → got.
        for (index, handle) in blueprint.handles.enumerated() {
            guard let spot = handlePoint(handle) else { continue }
            let knob = view.screen(spot.knob)
            let outward = track.samples[spot.index].normal * handle.side.sign
            let rest = view.screen(spot.knob - outward * handle.offset)
            let colour: Color = handle.offset > 0.004 ? .cyan : handle.offset < -0.004 ? .orange : .white
            let active = tool == .rails
            let heldBack = abs(spot.held) > 0.01
            var stalk = Path()
            stalk.move(to: rest)
            stalk.addLine(to: knob)
            context.stroke(stalk, with: .color(colour.opacity(active ? 0.8 : 0.35)), style: StrokeStyle(lineWidth: 2, dash: [3, 3]))
            if heldBack {
                let landed = view.screen(spot.rail)
                let ring = Path(ellipseIn: CGRect(x: landed.x - 5, y: landed.y - 5, width: 10, height: 10))
                context.stroke(ring, with: .color(.yellow.opacity(active ? 1 : 0.4)), lineWidth: 2)
            }
            let radius: CGFloat = dragging == index ? 11 : active ? 8 : 5
            let dot = Path(ellipseIn: CGRect(x: knob.x - radius, y: knob.y - radius, width: radius * 2, height: radius * 2))
            context.fill(dot, with: .color(colour.opacity(active ? 1 : 0.4)))
            context.stroke(dot, with: .color(.black.opacity(0.8)), lineWidth: 1.5)
            if active, selected == index {
                let ring = Path(ellipseIn: CGRect(x: knob.x - radius - 4, y: knob.y - radius - 4, width: (radius + 4) * 2, height: (radius + 4) * 2))
                context.stroke(ring, with: .color(.white), lineWidth: 2)
            }
            if active, dragging == index || heldBack {
                let label = heldBack
                    ? String(format: "%+.2f → %+.2f", handle.offset, handle.offset - spot.held)
                    : String(format: "%+.2f", handle.offset)
                context.draw(
                    Text(label)
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                        .foregroundStyle(heldBack ? .yellow : colour),
                    at: CGPoint(x: knob.x, y: knob.y - 22)
                )
            }
        }

        let line = track.startLine
        var start = Path()
        start.move(to: view.screen(line.0))
        start.addLine(to: view.screen(line.1))
        context.stroke(start, with: .color(.white), lineWidth: 3)
    }
}

private extension CGPoint {
    func distance(to other: CGPoint) -> CGFloat {
        hypot(x - other.x, y - other.y)
    }
}

/// Taps, holds, one-finger drags, pinches and trackpad scrolls on the map,
/// with where they happened. UIKit, because SwiftUI's long press doesn't
/// say where it landed.
private struct MapGestureSurface: UIViewRepresentable {
    let onTap: (CGPoint) -> Void
    let onHold: (CGPoint) -> Void
    /// Phase, where the drag started, and how far it has gone.
    let onPan: (UIGestureRecognizer.State, CGPoint, CGSize) -> Void
    let onPinch: (UIGestureRecognizer.State, CGFloat, CGPoint) -> Void
    let onScroll: (UIGestureRecognizer.State, CGSize) -> Void

    func makeUIView(context: Context) -> MapGestureView {
        let view = MapGestureView()
        update(view)
        return view
    }

    func updateUIView(_ view: MapGestureView, context: Context) {
        update(view)
    }

    private func update(_ view: MapGestureView) {
        view.onTap = onTap
        view.onHold = onHold
        view.onPan = onPan
        view.onPinch = onPinch
        view.onScroll = onScroll
    }
}

private final class MapGestureView: UIView, UIGestureRecognizerDelegate {
    var onTap: ((CGPoint) -> Void)?
    var onHold: ((CGPoint) -> Void)?
    var onPan: ((UIGestureRecognizer.State, CGPoint, CGSize) -> Void)?
    var onPinch: ((UIGestureRecognizer.State, CGFloat, CGPoint) -> Void)?
    var onScroll: ((UIGestureRecognizer.State, CGSize) -> Void)?

    private var panOrigin: CGPoint = .zero

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isMultipleTouchEnabled = true

        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped))
        let hold = UILongPressGestureRecognizer(target: self, action: #selector(held))
        hold.minimumPressDuration = 0.45
        let pan = UIPanGestureRecognizer(target: self, action: #selector(panned))
        pan.maximumNumberOfTouches = 1
        pan.allowedScrollTypesMask = []
        let scroll = UIPanGestureRecognizer(target: self, action: #selector(scrolled))
        scroll.allowedScrollTypesMask = .all
        scroll.allowedTouchTypes = []
        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(pinched))
        for recognizer in [tap, hold, pan, scroll, pinch] as [UIGestureRecognizer] {
            recognizer.delegate = self
            addGestureRecognizer(recognizer)
        }
    }

    required init?(coder: NSCoder) { nil }

    @objc private func tapped(_ recognizer: UITapGestureRecognizer) {
        guard recognizer.state == .ended else { return }
        onTap?(recognizer.location(in: self))
    }

    @objc private func held(_ recognizer: UILongPressGestureRecognizer) {
        guard recognizer.state == .began else { return }
        onHold?(recognizer.location(in: self))
    }

    @objc private func panned(_ recognizer: UIPanGestureRecognizer) {
        let move = recognizer.translation(in: self)
        if recognizer.state == .began {
            let here = recognizer.location(in: self)
            panOrigin = CGPoint(x: here.x - move.x, y: here.y - move.y)
        }
        onPan?(recognizer.state, panOrigin, CGSize(width: move.x, height: move.y))
    }

    @objc private func pinched(_ recognizer: UIPinchGestureRecognizer) {
        onPinch?(recognizer.state, recognizer.scale, recognizer.location(in: self))
    }

    @objc private func scrolled(_ recognizer: UIPanGestureRecognizer) {
        let move = recognizer.translation(in: self)
        onScroll?(recognizer.state, CGSize(width: move.x, height: move.y))
    }

    /// A trackpad scroll can pan the map mid-pinch; nothing else overlaps.
    func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        let pair = [recognizer, other]
        return pair.contains { $0 is UIPinchGestureRecognizer } && pair.contains { $0.allowedTouchTypes.isEmpty }
    }
}
