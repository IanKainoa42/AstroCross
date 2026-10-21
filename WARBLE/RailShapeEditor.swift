import SwiftUI
import UIKit
import WARBLECore
import simd

/// What a tap on the builder's map does.
enum ShapeTool: String, CaseIterable, Identifiable {
    case rails = "Rails"
    case berms = "Berms"
    case inside = "Inside"
    case jumps = "Jumps"
    case islands = "Islands"
    case slopes = "Slopes"
    case pads = "Pads"
    case scenery = "Scenery"

    var id: Self { self }

    var hint: String {
        switch self {
        case .rails: "Tap a rail: handle · drag it along or in/out · tap it: push & reach · hold: remove"
        case .berms: "Tap two points on a rail: berm · drag an end to slide it · hold a berm: remove"
        case .inside: "Draw on the road: inside line · two taps down the middle: straight one · hold: remove"
        case .jumps: "Tap a rail: add a double · drag a pin anywhere · tap a pin: sliders · hold: remove pin"
        case .islands: "Tap the road: island · drag it anywhere · tap it: size · hold: remove"
        case .slopes: "Tap two points on a rail to paint a slope · tap a slope: dial its pull · hold: remove"
        case .pads: "Tap the road: slope pad · drag it · tap it: size, dial & pull · hold: remove"
        case .scenery: "Tap empty sky: landmark · drag it · tap it: size & colour · hold: remove"
        }
    }
}

/// Whether the map has a slider panel up, so the builder can clear the
/// corner for it.
struct ShapePanelOpen: PreferenceKey {
    static let defaultValue = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) { value = value || nextValue() }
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
    @State private var drag: Drag?
    /// Where the grabbed thing sat when the drag began: in the world, on
    /// the lap, and (for a handle) how far it pushed.
    @State private var dragGrab: SIMD2<Double> = .zero
    @State private var dragStart: TrackGeometry.Placement?
    @State private var dragHint = 0
    @State private var dragFrom = 0.0
    /// An inside line being drawn: each point on the lap and across the road.
    @State private var stroke: [StrokePoint] = []
    /// The map's fit, held still while a handle is dragged so the map never
    /// rescales under the finger as the rail moves out.
    @State private var dragFit: MapFit?
    @State private var bermStart: BermMark?
    /// The first tap of an inside berm being painted, in arc length.
    @State private var insideStart: Double?
    /// The handle whose push and reach sliders are up.
    @State private var selected: Int?
    /// The rhythm, or the island, whose sliders are up.
    @State private var selectedRhythm: Int?
    @State private var selectedIsland: Int?
    /// The gravity slope whose strength slider is up.
    @State private var selectedSlope: Int?
    @State private var selectedPad: Int?
    /// The landmark whose sliders are up, and what a tap on empty sky hangs.
    @State private var selectedLandmark: Int?
    @State private var stamp: Scenery.Kind = .planet
    /// The sky's stars, glow and tint panel is up.
    @State private var tuningSky = false
    @State private var notice: String?

    /// What a one-finger drag has hold of.
    enum Drag: Equatable {
        case handle(Int)
        case bermEnd(Int, from: Bool)
        case pin(rhythm: Int, pocket: Int)
        case island(Int)
        case pad(Int)
        case landmark(Int)
        case stroke
    }

    struct StrokePoint: Equatable {
        var arc: Double
        var across: Double
        var sampleIndex: Int
    }

    private var draggingHandle: Int? {
        if case .handle(let index) = drag { index } else { nil }
    }

    /// The first tap of a berm being painted.
    struct BermMark: Equatable {
        var side: RailSide
        var arc: Double
    }

    static let violet = Color(red: 0.82, green: 0.35, blue: 1.0)
    static let insideBlue = Color(red: 0.35, green: 0.85, blue: 1.0)
    static let mint = Color(red: 0.45, green: 1.0, blue: 0.75)
    static let rock = Color(red: 0.78, green: 0.74, blue: 0.68)
    /// The race's slope green, so a slope reads the same in both places.
    static let hairpinAmber = Color(red: 1.0, green: 0.68, blue: 0.15)
    static let slopeGreen = Color(red: 0.40, green: 1.0, blue: 0.50)
    static let maximumZoom: CGFloat = 12
    /// How close, in points, a tap has to land to a rail or a handle.
    static let reach: CGFloat = 26

    var body: some View {
        GeometryReader { proxy in
            let view = mapView(size: proxy.size)
            ZStack(alignment: .topTrailing) {
                // The sky on its own layer: a bridge deck clears what's
                // under it, and that must not punch through to black.
                Canvas { context, _ in
                    if let view { drawScenery(in: &context, view: view) }
                }
                Canvas { context, _ in
                    guard let view else { return }
                    draw(in: &context, view: view)
                    if tool == .scenery { drawLandmarkMarks(in: &context, view: view) }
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
                } else if tool == .jumps, let index = selectedRhythm, blueprint.rhythms.indices.contains(index) {
                    rhythmPanel(index)
                        .padding(10)
                } else if tool == .islands, let index = selectedIsland, blueprint.islands.indices.contains(index) {
                    islandPanel(index)
                        .padding(10)
                } else if tool == .slopes, let index = selectedSlope, blueprint.slopes.indices.contains(index) {
                    slopePanel(index, view)
                        .padding(10)
                } else if tool == .pads, let index = selectedPad, blueprint.pads.indices.contains(index) {
                    padPanel(index, view)
                        .padding(10)
                } else if tool == .scenery, let index = selectedLandmark, scenery.landmarks.indices.contains(index) {
                    landmarkPanel(index)
                        .padding(10)
                } else if tool == .scenery, tuningSky {
                    skyPanel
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
        .overlay(alignment: .topLeading) {
            // Below the builder's tool chips, which sit over the map's top.
            if tool == .scenery { sceneryBar.padding(.leading, 10).padding(.top, 52) }
        }
        .clipped()
        .preference(key: ShapePanelOpen.self, value: panelOpen)
        .onChange(of: tool) { clearSelection(); notice = nil }
        .onChange(of: blueprint.pieces) { clearSelection() }
        // Selections are indices: one dropped (a remap, a removal) can
        // leave them pointing at the wrong entry. An append shifts nothing.
        .onChange(of: blueprint.handles.count) { old, new in if new < old { selected = nil } }
        .onChange(of: blueprint.rhythms.count) { old, new in if new < old { selectedRhythm = nil } }
        .onChange(of: blueprint.islands.count) { old, new in if new < old { selectedIsland = nil } }
        .onChange(of: blueprint.slopes.count) { old, new in if new < old { selectedSlope = nil } }
        .onChange(of: blueprint.pads.count) { old, new in if new < old { selectedPad = nil } }
        .onChange(of: scenery.landmarks.count) { old, new in if new < old { selectedLandmark = nil } }
        .onChange(of: selectedLandmark) { _, picked in if picked != nil { tuningSky = false } }
    }

    private var panelOpen: Bool {
        switch tool {
        case .rails: selected.map(blueprint.handles.indices.contains) ?? false
        case .jumps: selectedRhythm.map(blueprint.rhythms.indices.contains) ?? false
        case .islands: selectedIsland.map(blueprint.islands.indices.contains) ?? false
        case .slopes: selectedSlope.map(blueprint.slopes.indices.contains) ?? false
        case .pads: selectedPad.map(blueprint.pads.indices.contains) ?? false
        case .scenery: tuningSky || (selectedLandmark.map(scenery.landmarks.indices.contains) ?? false)
        case .berms, .inside: false
        }
    }

    private func clearSelection() {
        bermStart = nil
        insideStart = nil
        selected = nil
        selectedRhythm = nil
        selectedIsland = nil
        selectedSlope = nil
        selectedPad = nil
        selectedLandmark = nil
        tuningSky = false
        stroke = []
    }

    /// A panel of sliders over the map's corner.
    private func panel<Content: View>(_ title: String, close: @escaping () -> Void, accent: Color, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title)
                    .font(.system(size: 11, weight: .bold, design: .rounded))
                Spacer()
                Button(action: close) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 14))
                        .frame(width: 28, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close sliders")
            }
            content()
        }
        .padding(10)
        .frame(width: 250)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.black.opacity(0.78)))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(accent.opacity(0.5), lineWidth: 1))
        .foregroundStyle(.white)
    }

    /// A rhythm's sliders: how many pins, which rail first, how deep and
    /// wide each pocket, how hard the chicane closes and the toss throws.
    private func rhythmPanel(_ index: Int) -> some View {
        let rhythm = blueprint.rhythms[index]
        func update(_ change: (inout TrackBlueprint.Rhythm) -> Void) {
            guard blueprint.rhythms.indices.contains(index) else { return }
            change(&blueprint.rhythms[index])
        }
        return panel("Rhythm \(index + 1) · \(rhythm.count) pins", close: { selectedRhythm = nil }, accent: Self.mint) {
            HStack(spacing: 6) {
                Picker("Pins", selection: Binding(
                    get: { rhythm.count },
                    set: { count in update { $0 = track.resizing($0, to: count) } }
                )) {
                    Text("2").tag(2)
                    Text("3").tag(3)
                    Text("4").tag(4)
                }
                .pickerStyle(.segmented)
                Picker("First", selection: Binding(
                    get: { rhythm.startSide },
                    set: { side in update { $0.startSide = side } }
                )) {
                    Text("L").tag(RailSide.left)
                    Text("R").tag(RailSide.right)
                }
                .pickerStyle(.segmented)
                .frame(width: 64)
                Button {
                    blueprint.rhythms.remove(at: index)
                    selectedRhythm = nil
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 12))
                        .frame(width: 28, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.red)
                .accessibilityLabel("Remove rhythm")
            }
            HStack(spacing: 8) {
                Toggle("Berms", isOn: Binding(get: { rhythm.bermed }, set: { on in update { $0.bermed = on } }))
                Toggle("Chicane", isOn: Binding(get: { rhythm.chicane > 0 }, set: { on in update { $0.chicane = on ? 0.8 : 0 } }))
            }
            .toggleStyle(.button)
            .buttonStyle(.bordered)
            .controlSize(.small)
            .font(.system(size: 10, weight: .semibold))
            .tint(Self.mint)
            slider("Depth", value: Binding(get: { rhythm.depth }, set: { value in update { $0.depth = (value * 100).rounded() / 100 } }), in: 0.05 ... 0.6, format: "%.2f")
            slider("Width", value: Binding(get: { rhythm.width }, set: { value in update { $0.width = (value * 20).rounded() / 20 } }), in: 0.3 ... 4, format: "%.2f")
            if rhythm.chicane > 0 {
                slider("Close", value: Binding(get: { rhythm.chicane }, set: { value in update { $0.chicane = (value * 20).rounded() / 20 } }), in: 0.05 ... 1, format: "%.0f%%", scale: 100)
            }
            slider("Toss", value: Binding(get: { rhythm.toss }, set: { value in update { $0.toss = (value * 20).rounded() / 20 } }), in: 0 ... 1, format: "%.0f%%", scale: 100)
        }
    }

    /// An island's size and place across the road.
    private func islandPanel(_ index: Int) -> some View {
        func update(_ change: (inout TrackBlueprint.Island) -> Void) {
            guard blueprint.islands.indices.contains(index) else { return }
            change(&blueprint.islands[index])
        }
        let island = blueprint.islands[index]
        return panel("Island \(index + 1)", close: { selectedIsland = nil }, accent: Self.rock) {
            slider("Length", value: Binding(get: { island.length }, set: { value in update { $0.length = (value * 20).rounded() / 20 } }), in: 0.1 ... 3, format: "%.2f")
            slider("Width", value: Binding(get: { island.width }, set: { value in update { $0.width = (value * 100).rounded() / 100 } }), in: 0.04 ... 0.5, format: "%.2f")
            slider("Across", value: Binding(get: { island.across }, set: { value in update { $0.across = (value * 50).rounded() / 50 } }), in: -1 ... 1, format: "%+.2f")
            Button(role: .destructive) {
                blueprint.islands.remove(at: index)
                selectedIsland = nil
            } label: {
                Label("Remove island", systemImage: "trash")
                    .font(.system(size: 11, weight: .semibold))
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.bordered)
            .tint(.red)
        }
    }

    /// A slope's pull: which way it tips, on a dial, and how hard.
    private func slopePanel(_ index: Int, _ view: MapView?) -> some View {
        func update(_ change: (inout TrackBlueprint.BermStretch) -> Void) {
            guard blueprint.slopes.indices.contains(index) else { return }
            change(&blueprint.slopes[index])
        }
        let slope = blueprint.slopes[index]
        return panel("Slope \(index + 1) · pulls \(Self.describe(slope.pullAngle))", close: { selectedSlope = nil }, accent: Self.slopeGreen) {
            HStack(spacing: 10) {
                SlopeDial(
                    angle: Binding(get: { slope.pullAngle }, set: { angle in
                        update {
                            $0.angle = angle
                            $0.side = angle >= 0 ? .left : .right
                        }
                    }),
                    road: view.map { roadHeading(slope, $0) } ?? -.pi / 2
                )
                VStack(alignment: .leading, spacing: 4) {
                    Text("Drag the dial.\nGrey tick: the way the road runs.")
                        .font(.system(size: 9, weight: .medium))
                        .foregroundStyle(.white.opacity(0.6))
                        .fixedSize(horizontal: false, vertical: true)
                    Button {
                        blueprint.slopes.remove(at: index)
                        selectedSlope = nil
                    } label: {
                        Label("Remove", systemImage: "trash")
                            .font(.system(size: 11, weight: .semibold))
                            .frame(maxWidth: .infinity, minHeight: 24, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.red)
                    .accessibilityLabel("Remove slope")
                }
            }
            slider("Pull", value: Binding(get: { slope.depth }, set: { value in update { $0.depth = (value * 20).rounded() / 20 } }), in: 0.1 ... TrackBlueprint.slopeMaxDepth, format: "%.0f%%", scale: 100)
            Toggle("One direction (ignores the turn)", isOn: Binding(get: { slope.fixed == true }, set: { on in update { $0.fixed = on ? true : nil } }))
                .font(.system(size: 11, weight: .semibold))
                .toggleStyle(.switch)
                .tint(Self.slopeGreen)
        }
    }

    /// A slope pad's patch: where it sits, how big, which way it pulls.
    private func padPanel(_ index: Int, _ view: MapView?) -> some View {
        func update(_ change: (inout TrackBlueprint.SlopePad) -> Void) {
            guard blueprint.pads.indices.contains(index) else { return }
            change(&blueprint.pads[index])
        }
        let pad = blueprint.pads[index]
        return panel("Pad \(index + 1) · pulls \(Self.describe(pad.angle))", close: { selectedPad = nil }, accent: Self.slopeGreen) {
            HStack(spacing: 10) {
                SlopeDial(
                    angle: Binding(get: { pad.angle }, set: { angle in update { $0.angle = angle } }),
                    road: view.map { roadHeading(pad, $0) } ?? -.pi / 2
                )
                VStack(alignment: .leading, spacing: 4) {
                    Text("Drag the dial.\nGrey tick: the way the road runs.")
                        .font(.system(size: 9, weight: .medium))
                        .foregroundStyle(.white.opacity(0.6))
                        .fixedSize(horizontal: false, vertical: true)
                    Button {
                        blueprint.pads.remove(at: index)
                        selectedPad = nil
                    } label: {
                        Label("Remove", systemImage: "trash")
                            .font(.system(size: 11, weight: .semibold))
                            .frame(maxWidth: .infinity, minHeight: 24, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.red)
                    .accessibilityLabel("Remove pad")
                }
            }
            slider("Length", value: Binding(get: { pad.length }, set: { value in update { $0.length = (value * 20).rounded() / 20 } }), in: 0.2 ... 3, format: "%.2f")
            slider("Width", value: Binding(get: { pad.width }, set: { value in update { $0.width = (value * 20).rounded() / 20 } }), in: 0.2 ... 2, format: "%.2f")
            slider("Across", value: Binding(get: { pad.across }, set: { value in update { $0.across = (value * 50).rounded() / 50 } }), in: -1 ... 1, format: "%+.2f")
            slider("Pull", value: Binding(get: { pad.depth }, set: { value in update { $0.depth = (value * 20).rounded() / 20 } }), in: 0.1 ... TrackBlueprint.slopeMaxDepth, format: "%.0f%%", scale: 100)
            Toggle("One direction (ignores the turn)", isOn: Binding(get: { pad.fixed == true }, set: { on in update { $0.fixed = on ? true : nil } }))
                .font(.system(size: 11, weight: .semibold))
                .toggleStyle(.switch)
                .tint(Self.slopeGreen)
        }
    }

    private func roadHeading(_ pad: TrackBlueprint.SlopePad, _ view: MapView) -> Double {
        guard let arc = track.arcLength(of: pad.at) else { return -.pi / 2 }
        let sample = track.samples[track.sampleIndex(atArcLength: arc)]
        let a = view.screen(sample.point), b = view.screen(sample.point + sample.tangent)
        return atan2(Double(b.y - a.y), Double(b.x - a.x))
    }

    /// The pad under the point, if any.
    private func padUnder(_ point: CGPoint, _ view: MapView) -> Int? {
        let world = view.world(point)
        for index in track.pads.indices.reversed() {
            let outline = track.padOutline(index)
            guard outline.count > 2 else { continue }
            var inside = false
            var j = outline.count - 1
            for i in outline.indices {
                let a = outline[i], b = outline[j]
                if (a.y > world.y) != (b.y > world.y), world.x < (b.x - a.x) * (world.y - a.y) / (b.y - a.y) + a.x { inside.toggle() }
                j = i
            }
            if inside { return index }
        }
        return nil
    }

    /// A pull angle in words: the four square ways by name, the rest in degrees.
    static func describe(_ angle: Double) -> String {
        switch Int(angle.rounded()) {
        case 90: "to the left rail"
        case -90: "to the right rail"
        case 0: "onward"
        case 180, -180: "back"
        case let degrees: "\(degrees)°"
        }
    }

    /// Which way the road runs on screen halfway along a slope, as an angle,
    /// so the dial turns with the map and its arrow matches the ones drawn on it.
    private func roadHeading(_ stretch: TrackBlueprint.BermStretch, _ view: MapView) -> Double {
        guard let from = track.arcLength(of: stretch.from), var to = track.arcLength(of: stretch.to), track.totalLength > 0 else { return -.pi / 2 }
        if to <= from { to += track.totalLength }
        let sample = track.samples[track.sampleIndex(atArcLength: (from + (to - from) / 2).truncatingRemainder(dividingBy: track.totalLength))]
        let a = view.screen(sample.point), b = view.screen(sample.point + sample.tangent)
        return atan2(Double(b.y - a.y), Double(b.x - a.x))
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

    private func slider(_ label: String, value: Binding<Double>, in range: ClosedRange<Double>, format: String, scale: Double = 1) -> some View {
        HStack(spacing: 6) {
            Text(label)
                .font(.system(size: 10, weight: .semibold))
                .frame(width: 40, alignment: .leading)
            Slider(value: value, in: range)
                .tint(.cyan)
            Text(String(format: format, value.wrappedValue * scale))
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

        /// Points on screen per unit on the track.
        var perUnit: Double { fit.scale * Double(zoom) }

        /// A point on screen as a point on the track.
        func world(_ point: CGPoint) -> SIMD2<Double> {
            let middle = self.middle
            return fit.centre + SIMD2(
                Double(point.x - middle.x - pan.width) / perUnit,
                -Double(point.y - middle.y - pan.height) / perUnit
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

    /// Each toss as the race throws it: from where a ship riding the
    /// pocket's rail comes off its lip, a mint arrow the way the ship
    /// leaves (longer and thicker the harder the toss) and a dashed
    /// guideline straight on to where it meets the far rail -- a coasting
    /// ship flies straight, so that is where thrown ships land. Same math
    /// as `TrackEngine`.
    private func drawTosses(in context: inout GraphicsContext, view: MapView, bright: Bool) {
        let count = track.samples.count
        guard count > 0, track.toss.count == count else { return }
        let shipRadius = TrackConfiguration().shipRadius
        var pins: [Int: [TrackGeometry.RhythmPocket]] = [:]
        for pin in track.rhythmPockets { pins[pin.rhythm, default: []].append(pin) }
        for (_, pockets) in pins {
            for (from, to) in zip(pockets, pockets.dropFirst()) {
                // The last sample of this pocket's throw, walking on from its pin.
                var exit: Int?
                var index = from.sampleIndex
                for _ in 0 ..< count {
                    if let toss = track.toss[index], toss.landing == to.sampleIndex, toss.side == from.side {
                        exit = index
                    } else if exit != nil {
                        break
                    }
                    index = (index + 1) % count
                }
                guard let exit, let toss = track.toss[exit] else { continue }
                let sample = track.samples[exit]
                let start = sample.point + sample.normal * (from.side.sign * (track.halfWidth(from.side, index: exit) - 1.5 * shipRadius))
                guard let heading = TrackEngine.tossHeading(toss, travel: sample.tangent, tangent: sample.tangent, normal: sample.normal) else { continue }
                // Fly the guideline on until it reaches the far rail.
                let alpha = bright ? 1.0 : 0.5
                let from2 = view.screen(start)
                var guide = Path()
                guide.move(to: from2)
                var point = start
                var near = exit
                var landed: SIMD2<Double>?
                for _ in 0 ..< 400 {
                    point += heading * 0.02
                    let placement = track.placement(of: point, near: near)
                    near = placement.sampleIndex
                    let far: RailSide = placement.offset >= 0 ? .left : .right
                    if far != from.side, abs(placement.offset) >= track.halfWidth(far, at: placement) - shipRadius {
                        landed = point
                        break
                    }
                    guide.addLine(to: view.screen(point))
                }
                context.stroke(guide, with: .color(Self.mint.opacity(0.6 * alpha)), style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                if let landed {
                    let dot = view.screen(landed)
                    context.fill(Path(ellipseIn: CGRect(x: dot.x - 4, y: dot.y - 4, width: 8, height: 8)), with: .color(Self.mint.opacity(alpha)))
                }
                let tip = view.screen(start + heading * (0.25 + 0.35 * toss.strength))
                let dx = tip.x - from2.x, dy = tip.y - from2.y
                let angle = atan2(dy, dx)
                let head: CGFloat = 7 + 5 * CGFloat(toss.strength)
                var arrow = Path()
                arrow.move(to: from2)
                arrow.addLine(to: tip)
                arrow.move(to: CGPoint(x: tip.x - head * cos(angle - 0.45), y: tip.y - head * sin(angle - 0.45)))
                arrow.addLine(to: tip)
                arrow.addLine(to: CGPoint(x: tip.x - head * cos(angle + 0.45), y: tip.y - head * sin(angle + 0.45)))
                let width = 2 + 3 * CGFloat(toss.strength)
                context.stroke(arrow, with: .color(.black.opacity(0.7 * alpha)), style: StrokeStyle(lineWidth: width + 2, lineCap: .round, lineJoin: .round))
                context.stroke(arrow, with: .color(Self.mint.opacity(alpha)), style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
                if bright {
                    let label = CGPoint(x: tip.x + 14 * cos(angle), y: tip.y + 14 * sin(angle))
                    context.draw(
                        Text("\(Int((toss.strength * 100).rounded()))% · \(Int((toss.pitch * 180 / .pi).rounded()))°")
                            .font(.system(size: 10, weight: .heavy, design: .rounded))
                            .foregroundStyle(Self.mint),
                        at: label
                    )
                }
            }
        }
    }

    /// The pin a rhythm pocket shows on its rail, nearest the point.
    private func nearestPin(to point: CGPoint, _ view: MapView) -> TrackGeometry.RhythmPocket? {
        var best: (pin: TrackGeometry.RhythmPocket, distance: CGFloat)?
        for pin in track.rhythmPockets {
            let distance = point.distance(to: view.screen(track.railPoint(pin.side, index: pin.sampleIndex)))
            if distance < Self.reach, distance < (best?.distance ?? .infinity) {
                best = (pin, distance)
            }
        }
        return best?.pin
    }

    /// Where an island's middle sits on the map.
    private func islandCentre(_ block: TrackGeometry.Block) -> SIMD2<Double> {
        let sample = track.samples[block.sampleIndex]
        return sample.point + sample.normal * block.offset
    }

    /// How far off an island's edge a tap still picks it, in points. Small,
    /// so a tap just beside one sets a new island next to it.
    static let islandTapSlop = 6.0

    /// The island under the point, or nearest it within reach.
    private func nearestIsland(to point: CGPoint, _ view: MapView, within slop: Double = Double(Self.reach) / 2) -> Int? {
        let world = view.world(point)
        var best: (island: Int, distance: Double)?
        for block in track.blocks {
            let edge = (simd_distance(block.closest(to: world), world) - block.radius) * view.perUnit
            if edge < slop, edge < (best?.distance ?? .infinity) {
                best = (block.island, edge)
            }
        }
        return best?.island
    }

    /// The end of a painted berm nearest the point: which berm, and
    /// whether it is the end it runs from.
    private func nearestBermEnd(to point: CGPoint, _ view: MapView) -> (berm: Int, from: Bool, at: SIMD2<Double>)? {
        var best: (berm: Int, from: Bool, at: SIMD2<Double>, distance: CGFloat)?
        for (index, stretch) in blueprint.berms.enumerated() {
            for (from, spot) in [(true, stretch.from), (false, stretch.to)] {
                guard let arc = track.arcLength(of: spot) else { continue }
                let at = track.railPoint(stretch.side, index: track.sampleIndex(atArcLength: arc))
                let distance = point.distance(to: view.screen(at))
                if distance < Self.reach, distance < (best?.distance ?? .infinity) {
                    best = (index, from, at, distance)
                }
            }
        }
        return best.map { ($0.berm, $0.from, $0.at) }
    }

    /// The point on the road under a tap, or nil off it.
    private func roadPlacement(_ point: CGPoint, _ view: MapView) -> TrackGeometry.Placement? {
        let placement = track.placement(of: view.world(point))
        let index = placement.sampleIndex
        guard placement.offset <= track.halfWidth(.left, index: index),
              -placement.offset <= track.halfWidth(.right, index: index) else { return nil }
        return placement
    }

    /// The drawn line with a point nearest the tap.
    private func nearestLine(to point: CGPoint, _ view: MapView) -> Int? {
        var best: (line: Int, distance: CGFloat)?
        for (number, line) in blueprint.insideLines.enumerated() {
            for spot in line.points {
                guard let arc = track.arcLength(of: spot.at) else { continue }
                let index = track.sampleIndex(atArcLength: arc)
                let at = track.samples[index].point + track.samples[index].normal * track.offset(across: spot.across, at: index)
                let distance = point.distance(to: view.screen(at))
                if distance < Self.reach, distance < (best?.distance ?? .infinity) {
                    best = (number, distance)
                }
            }
        }
        return best?.line
    }

    /// The painted slope over the road under a tap -- the last painted,
    /// where two overlap -- or nil.
    private func slopeUnder(_ point: CGPoint, _ view: MapView) -> Int? {
        guard let placement = roadPlacement(point, view) else { return nil }
        let arc = placement.progress * track.totalLength
        return blueprint.slopes.indices.last { covers(blueprint.slopes[$0], arc) }
    }

    /// Two arc lengths apart the short way round the lap.
    private func lapGap(_ a: Double, _ b: Double) -> Double {
        let length = track.totalLength
        var gap = (a - b).truncatingRemainder(dividingBy: length)
        if gap < 0 { gap += length }
        return min(gap, length - gap)
    }

    // MARK: - Scenery

    /// The sky as it will race: the painted one, or the one the track
    /// picks for itself until the first edit copies it in to be painted.
    private var scenery: Scenery { blueprint.scenery ?? track.autoScenery }

    private func editScenery(_ change: (inout Scenery) -> Void) {
        var sky = scenery
        change(&sky)
        blueprint.scenery = sky
    }

    private func nearestLandmark(to point: CGPoint, _ view: MapView) -> Int? {
        var best: (index: Int, distance: CGFloat)?
        for (index, landmark) in scenery.landmarks.enumerated() {
            let distance = point.distance(to: view.screen(landmark.position))
            let reach = max(Self.reach, CGFloat(landmark.size * view.perUnit))
            if distance < reach, distance < (best?.distance ?? .infinity) {
                best = (index, distance)
            }
        }
        return best?.index
    }

    /// The sky and the landmark stamp, over the map's top corner.
    private var sceneryBar: some View {
        HStack(spacing: 6) {
            Menu {
                Picker("Sky", selection: Binding(get: { scenery.theme }, set: { theme in editScenery { $0.theme = theme } })) {
                    ForEach(Scenery.Theme.allCases) { Text($0.title).tag($0) }
                }
            } label: {
                chip("Sky: \(scenery.theme.title)", systemImage: "sparkles")
            }
            Button {
                selectedLandmark = nil
                tuningSky.toggle()
            } label: {
                chip("Tune Sky", systemImage: "slider.horizontal.3")
            }
            .buttonStyle(.plain)
            Menu {
                Picker("Stamp", selection: $stamp) {
                    ForEach(Scenery.Kind.allCases) { Text($0.title).tag($0) }
                }
            } label: {
                chip("Stamp: \(stamp.title)", systemImage: "circle.hexagongrid")
            }
            if blueprint.scenery != nil {
                Button {
                    blueprint.scenery = nil
                    selectedLandmark = nil
                } label: {
                    chip("Auto", systemImage: "wand.and.stars")
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Use the track's own scenery")
            }
        }
    }

    private func chip(_ title: String, systemImage: String) -> some View {
        Label(title, systemImage: systemImage)
            .font(.system(size: 11, weight: .semibold, design: .rounded))
            .foregroundStyle(.white)
            .padding(.horizontal, 10)
            .frame(height: 30)
            .background(Capsule().fill(Color.black.opacity(0.7)))
            .overlay(Capsule().stroke(Color.white.opacity(0.2), lineWidth: 1))
            .contentShape(Capsule())
    }

    /// The sky's knobs: how many stars, how strong its glow, and which way
    /// round the wheel the glow is turned.
    private var skyPanel: some View {
        let sky = scenery
        return panel("Sky", close: { tuningSky = false }, accent: Color(uiColor: SceneryArt.accent(sky.theme))) {
            slider("Stars", value: Binding(get: { sky.stars ?? 1 }, set: { value in editScenery { $0.stars = (value * 10).rounded() / 10 } }), in: Scenery.starsRange, format: "%.1f×")
            slider("Glow", value: Binding(get: { sky.glow ?? 1 }, set: { value in editScenery { $0.glow = (value * 10).rounded() / 10 } }), in: Scenery.glowRange, format: "%.1f×")
            slider("Tint", value: Binding(get: { sky.tint ?? 0 }, set: { value in editScenery { $0.tint = (value * 100).rounded() / 100 } }), in: Scenery.tintRange, format: "%.0f°", scale: 360)
        }
    }

    private func landmarkPanel(_ index: Int) -> some View {
        func update(_ change: @escaping (inout Scenery.Landmark) -> Void) {
            guard scenery.landmarks.indices.contains(index) else { return }
            editScenery { change(&$0.landmarks[index]) }
        }
        let landmark = scenery.landmarks[index]
        return panel(landmark.kind.title, close: { selectedLandmark = nil }, accent: Color(hue: landmark.hue, saturation: 0.7, brightness: 1)) {
            Picker("Kind", selection: Binding(get: { landmark.kind }, set: { kind in update { $0.kind = kind } })) {
                ForEach(Scenery.Kind.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.menu)
            .tint(.white)
            slider("Size", value: Binding(get: { landmark.size }, set: { value in update { $0.size = (value * 100).rounded() / 100 } }), in: Scenery.sizeRange, format: "%.2f")
            slider("Colour", value: Binding(get: { landmark.hue }, set: { value in update { $0.hue = (value * 100).rounded() / 100 } }), in: 0 ... 1, format: "%.0f", scale: 360)
            slider("Turn", value: Binding(get: { landmark.turn }, set: { value in update { $0.turn = value } }), in: 0 ... 2 * .pi, format: "%.0f°", scale: 180 / .pi)
            Button(role: .destructive) {
                editScenery { $0.landmarks.remove(at: index) }
                selectedLandmark = nil
            } label: {
                Label("Remove landmark", systemImage: "trash")
                    .font(.system(size: 11, weight: .semibold))
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.bordered)
            .tint(.red)
        }
    }

    /// The sky's colour and its landmarks, under everything else.
    private func drawScenery(in context: inout GraphicsContext, view: MapView) {
        let sky = scenery
        context.fill(Path(CGRect(origin: .zero, size: view.fit.size)), with: .color(Color(uiColor: SceneryArt.background(sky.theme))))
        if let glow = SceneryArt.sky(sky, size: view.fit.size) {
            context.draw(Image(uiImage: glow), in: CGRect(origin: .zero, size: view.fit.size))
        }
        for landmark in sky.landmarks {
            let centre = view.screen(landmark.position)
            let half = CGFloat(landmark.size * view.perUnit) * SceneryArt.scale(landmark.kind) * SceneryArt.extent(landmark.kind)
            guard half > 1 else { continue }
            let image = SceneryArt.image(landmark.kind, hue: landmark.hue, pixels: min(1024, half * 2 * 2))
            var layer = context
            layer.opacity = SceneryArt.alpha(landmark.kind)
            layer.translateBy(x: centre.x, y: centre.y)
            // SpriteKit turns counter-clockwise with y up; the map's y runs down.
            layer.rotate(by: .radians(-landmark.turn))
            layer.draw(Image(uiImage: image), in: CGRect(x: -half, y: -half, width: half * 2, height: half * 2))
        }
    }

    /// Rings over each landmark while the scenery tool is up, so a faint
    /// nebula can still be found and grabbed.
    private func drawLandmarkMarks(in context: inout GraphicsContext, view: MapView) {
        for (index, landmark) in scenery.landmarks.enumerated() {
            let centre = view.screen(landmark.position)
            let radius = max(10, CGFloat(landmark.size * view.perUnit))
            let ring = Path(ellipseIn: CGRect(x: centre.x - radius, y: centre.y - radius, width: radius * 2, height: radius * 2))
            let chosen = index == selectedLandmark
            context.stroke(ring, with: .color(.white.opacity(chosen ? 0.9 : 0.35)), style: StrokeStyle(lineWidth: chosen ? 2 : 1, dash: chosen ? [] : [4, 4]))
        }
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
                if selected == nil { notice = "Tap on a rail to put a handle there" }
                selected = nil
                return
            }
            blueprint.handles.append(.init(side: mark.side, at: track.spot(atArcLength: mark.arc), offset: 0))
            selected = blueprint.handles.count - 1
        case .berms:
            guard let mark = nearestRail(to: point, view) else {
                notice = bermStart == nil ? "Tap on a rail to start a berm" : "Berm cancelled"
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
                notice = insideStart == nil ? "Draw along the road, or tap its middle twice" : "Inside berm cancelled"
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
        case .jumps:
            if let pin = nearestPin(to: point, view) {
                selectedRhythm = selectedRhythm == pin.rhythm ? nil : pin.rhythm
                return
            }
            guard let mark = nearestRail(to: point, view) else {
                if selectedRhythm == nil { notice = "Tap on a rail to add a double there" }
                selectedRhythm = nil
                return
            }
            // A double centred on the tap, its first pocket on the tapped rail.
            blueprint.rhythms.append(.init(
                pockets: [track.spot(atArcLength: mark.arc - 0.6), track.spot(atArcLength: mark.arc + 0.6)],
                startSide: mark.side
            ))
            selectedRhythm = blueprint.rhythms.count - 1
        case .islands:
            if let island = nearestIsland(to: point, view, within: Self.islandTapSlop) {
                selectedIsland = selectedIsland == island ? nil : island
                return
            }
            guard let placement = roadPlacement(point, view) else {
                if selectedIsland == nil { notice = "Tap on the road to set an island there" }
                selectedIsland = nil
                return
            }
            let across = track.across(offset: placement.offset, at: placement.sampleIndex)
            blueprint.islands.append(.init(
                at: track.spot(atArcLength: placement.progress * track.totalLength),
                across: (across * 50).rounded() / 50
            ))
            selectedIsland = blueprint.islands.count - 1
        case .pads:
            if let pad = padUnder(point, view) {
                selectedPad = selectedPad == pad ? nil : pad
                return
            }
            guard let placement = roadPlacement(point, view) else {
                if selectedPad == nil { notice = "Tap on the road to set a pad there" }
                selectedPad = nil
                return
            }
            let across = track.across(offset: placement.offset, at: placement.sampleIndex)
            blueprint.pads.append(.init(
                at: track.spot(atArcLength: placement.progress * track.totalLength),
                across: (across * 50).rounded() / 50
            ))
            selectedPad = blueprint.pads.count - 1
        case .scenery:
            if let landmark = nearestLandmark(to: point, view) {
                selectedLandmark = selectedLandmark == landmark ? nil : landmark
                return
            }
            if selectedLandmark != nil {
                selectedLandmark = nil
                return
            }
            guard scenery.landmarks.count < Scenery.maximumLandmarks else {
                notice = "The sky is full: \(Scenery.maximumLandmarks) landmarks at most"
                return
            }
            let at = view.world(point)
            editScenery { $0.landmarks.append(.init(kind: stamp, x: at.x, y: at.y, hue: .random(in: 0 ... 1), turn: .random(in: 0 ... 2 * .pi))) }
            selectedLandmark = scenery.landmarks.count - 1
        case .slopes:
            // A tap on the road over a slope picks it, before the rail
            // gets a look: zoomed out, every spot on the road is within
            // reach of a rail. Start a slope inside another from off the road.
            if bermStart == nil, let slope = slopeUnder(point, view) {
                selectedSlope = selectedSlope == slope ? nil : slope
                return
            }
            guard let mark = nearestRail(to: point, view) else {
                notice = bermStart == nil ? "Tap on the rail gravity should pull toward" : "Slope cancelled"
                bermStart = nil
                selectedSlope = nil
                return
            }
            guard let start = bermStart, start.side == mark.side else {
                bermStart = mark
                selectedSlope = nil
                return
            }
            guard let run = stretch(from: start.arc, to: mark.arc) else {
                notice = "Tap further along the rail to end the slope"
                return
            }
            blueprint.slopes.append(.init(
                side: mark.side,
                from: track.spot(atArcLength: run.from),
                to: track.spot(atArcLength: run.to),
                depth: 0.6
            ))
            bermStart = nil
            selectedSlope = blueprint.slopes.count - 1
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
            guard let mark = nearestRail(to: point, view) else {
                notice = "No berm there to remove"
                return
            }
            let before = blueprint.berms.count
            blueprint.berms.removeAll { $0.side == mark.side && covers($0, mark.arc) }
            if blueprint.berms.count == before {
                notice = "No berm painted there"
            } else {
                bermStart = nil
                FeedbackCenter.shared.controlPressed()
            }
        case .inside:
            if let line = nearestLine(to: point, view) {
                blueprint.insideLines.remove(at: line)
                insideStart = nil
                FeedbackCenter.shared.controlPressed()
                return
            }
            guard let arc = nearestCentre(to: point, view) else {
                notice = "No inside berm there to remove"
                return
            }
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
        case .jumps:
            guard let pin = nearestPin(to: point, view), blueprint.rhythms.indices.contains(pin.rhythm) else {
                notice = "No pin there to remove"
                return
            }
            // A pin off a triple or quad; a double's pin takes the double with it.
            if blueprint.rhythms[pin.rhythm].count > 2 {
                blueprint.rhythms[pin.rhythm].pockets.remove(at: pin.pocket)
            } else {
                blueprint.rhythms.remove(at: pin.rhythm)
                selectedRhythm = nil
            }
            FeedbackCenter.shared.controlPressed()
        case .islands:
            guard let island = nearestIsland(to: point, view) else {
                notice = "No island there to remove"
                return
            }
            blueprint.islands.remove(at: island)
            selectedIsland = nil
            FeedbackCenter.shared.controlPressed()
        case .pads:
            guard let pad = padUnder(point, view) else {
                notice = "No pad there to remove"
                return
            }
            blueprint.pads.remove(at: pad)
            selectedPad = nil
            FeedbackCenter.shared.controlPressed()
        case .scenery:
            guard let landmark = nearestLandmark(to: point, view) else {
                notice = "No landmark there to remove"
                return
            }
            editScenery { $0.landmarks.remove(at: landmark) }
            selectedLandmark = nil
            FeedbackCenter.shared.controlPressed()
        case .slopes:
            let arc = nearestRail(to: point, view)?.arc
                ?? roadPlacement(point, view).map { $0.progress * track.totalLength }
            guard let arc else {
                notice = "No slope there to remove"
                return
            }
            let before = blueprint.slopes.count
            blueprint.slopes.removeAll { covers($0, arc) }
            if blueprint.slopes.count == before {
                notice = "No slope painted there"
            } else {
                bermStart = nil
                selectedSlope = nil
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

    /// Takes hold of whatever the drag started on, or pans the map.
    private func grab(_ start: CGPoint, _ view: MapView) -> Drag? {
        switch tool {
        case .rails:
            guard let index = nearestHandle(to: start, view), let spot = handlePoint(blueprint.handles[index]) else { return nil }
            selected = index
            dragFrom = blueprint.handles[index].offset
            return hold(.handle(index), at: spot.knob, near: spot.index)
        case .berms:
            guard let end = nearestBermEnd(to: start, view) else { return nil }
            bermStart = nil
            return hold(.bermEnd(end.berm, from: end.from), at: end.at, near: nil)
        case .jumps:
            guard let pin = nearestPin(to: start, view) else { return nil }
            return hold(.pin(rhythm: pin.rhythm, pocket: pin.pocket), at: track.railPoint(pin.side, index: pin.sampleIndex), near: pin.sampleIndex)
        case .islands:
            guard let island = nearestIsland(to: start, view), let block = track.blocks.first(where: { $0.island == island }) else { return nil }
            return hold(.island(island), at: islandCentre(block), near: block.sampleIndex)
        case .slopes:
            return nil
        case .pads:
            guard let pad = padUnder(start, view) else { return nil }
            selectedPad = pad
            let centre = track.pads[pad].centre
            return hold(.pad(pad), at: track.samples[centre].point + track.samples[centre].normal * track.offset(across: track.pads[pad].across, at: centre), near: centre)
        case .scenery:
            guard let landmark = nearestLandmark(to: start, view) else { return nil }
            selectedLandmark = landmark
            return hold(.landmark(landmark), at: scenery.landmarks[landmark].position, near: nil)
        case .inside:
            guard let placement = roadPlacement(start, view) else { return nil }
            insideStart = nil
            stroke = [StrokePoint(
                arc: placement.progress * track.totalLength,
                across: track.across(offset: placement.offset, at: placement.sampleIndex),
                sampleIndex: placement.sampleIndex
            )]
            return hold(.stroke, at: view.world(start), near: placement.sampleIndex)
        }
    }

    private func hold(_ drag: Drag, at point: SIMD2<Double>, near hint: Int?) -> Drag {
        let placement = track.placement(of: point, near: hint)
        dragGrab = point
        dragStart = placement
        dragHint = placement.sampleIndex
        return drag
    }

    private func panned(_ phase: UIGestureRecognizer.State, _ start: CGPoint, _ move: CGSize, _ view: MapView) {
        switch phase {
        case .began:
            notice = nil
            if let grabbed = grab(start, view) {
                drag = grabbed
                dragFit = view.fit
            } else {
                panStart = pan
            }
        case .changed:
            guard let drag, let dragStart else {
                pan = CGSize(width: panStart.width + move.width, height: panStart.height + move.height)
                return
            }
            // A landmark hangs in the sky, not on the road: it goes
            // wherever the finger does.
            if case .landmark(let index) = drag {
                guard scenery.landmarks.indices.contains(index) else { return }
                let at = dragGrab + view.world(move)
                editScenery {
                    $0.landmarks[index].x = (at.x * 100).rounded() / 100
                    $0.landmarks[index].y = (at.y * 100).rounded() / 100
                }
                return
            }
            // Where the grabbed thing is now: along the lap and across the
            // road, measured on the road under it, so it follows a corner.
            let placement = track.placement(of: dragGrab + view.world(move), near: dragHint)
            dragHint = placement.sampleIndex
            let arc = placement.progress * track.totalLength
            let spot = track.spot(atArcLength: arc)
            switch drag {
            case .handle(let index):
                guard blueprint.handles.indices.contains(index) else { return }
                let side = blueprint.handles[index].side
                // No limit on the push: whatever the rail can't take, the
                // geometry eases back and the knob shows as asked → got.
                let offset = dragFrom + side.sign * (placement.offset - dragStart.offset)
                blueprint.handles[index].at = spot
                blueprint.handles[index].offset = (offset * 200).rounded() / 200
            case .bermEnd(let index, let from):
                guard blueprint.berms.indices.contains(index),
                      let other = track.arcLength(of: from ? blueprint.berms[index].to : blueprint.berms[index].from) else { return }
                // Forward from its start to its end, never flipped round the lap.
                var run = (from ? other - arc : arc - other).truncatingRemainder(dividingBy: track.totalLength)
                if run < 0 { run += track.totalLength }
                guard run >= 0.1, run <= track.totalLength / 2 else { return }
                if from { blueprint.berms[index].from = spot } else { blueprint.berms[index].to = spot }
            case .pin(let rhythm, let pocket):
                guard blueprint.rhythms.indices.contains(rhythm), blueprint.rhythms[rhythm].pockets.indices.contains(pocket) else { return }
                blueprint.rhythms[rhythm].pockets[pocket] = spot
            case .island(let index):
                guard blueprint.islands.indices.contains(index) else { return }
                let across = track.across(offset: placement.offset, at: placement.sampleIndex)
                blueprint.islands[index].at = spot
                blueprint.islands[index].across = (across * 50).rounded() / 50
            case .pad(let index):
                guard blueprint.pads.indices.contains(index) else { return }
                let across = track.across(offset: placement.offset, at: placement.sampleIndex)
                blueprint.pads[index].at = spot
                blueprint.pads[index].across = (across * 50).rounded() / 50
            case .landmark:
                return
            case .stroke:
                guard let last = stroke.last, lapGap(arc, last.arc) >= Self.strokeStep else { return }
                stroke.append(StrokePoint(
                    arc: arc,
                    across: track.across(offset: placement.offset, at: placement.sampleIndex),
                    sampleIndex: placement.sampleIndex
                ))
            }
        default:
            if drag == .stroke { finishStroke() }
            drag = nil
            dragStart = nil
            dragFit = nil
        }
    }

    /// Arc length between the points of a drawn line.
    static let strokeStep = 0.08

    private func finishStroke() {
        defer { stroke = [] }
        guard stroke.count >= 2 else {
            notice = "Draw further along the road for an inside line"
            return
        }
        blueprint.insideLines.append(.init(points: stroke.map {
            .init(at: track.spot(atArcLength: $0.arc), across: ($0.across * 100).rounded() / 100)
        }))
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

    /// Gravity slopes on one level: green deepening toward the low rail,
    /// as far across as the pull is strong, and arrows pointing downhill.
    private func drawSlopes(in context: inout GraphicsContext, view: MapView, indices: [Int], raised: Bool) {
        let alpha = tool == .slopes ? 1.0 : 0.6
        for (slot, index) in indices.enumerated() where track.isRaised(index) == raised {
            let next = indices[(slot + 1) % indices.count]
            let slope = simd_length(track.slopeVector(at: index)), onward = simd_length(track.slopeVector(at: next))
            let low: RailSide = track.slope(at: index) >= 0 ? .left : .right
            guard slope > 0.02, onward > 0.02, (track.slope(at: next) >= 0 ? RailSide.left : .right) == low, track.isRaised(next) == raised else { continue }
            // The pull is the same across the whole road, so the shade covers
            // it edge to edge; strength shows as how deep the green is.
            let high: RailSide = low == .left ? .right : .left
            var quad = Path()
            quad.addLines([
                view.screen(track.railPoint(low, index: index)),
                view.screen(track.railPoint(low, index: next)),
                view.screen(track.railPoint(high, index: next)),
                view.screen(track.railPoint(high, index: index)),
            ])
            quad.closeSubpath()
            let strength = min(1, (slope + onward) / 2 / 2)
            context.fill(quad, with: .color(Self.slopeGreen.opacity((0.08 + 0.30 * strength) * alpha)))
        }

        // Arrows every so often down the middle of the road.
        var arrows = Path()
        var last = -Double.infinity
        for index in indices where track.isRaised(index) == raised {
            let pull = track.slopeVector(at: index)
            let slope = simd_length(pull)
            let arc = track.samples[index].arcLength
            guard slope > 0.05 else { continue }
            // Spaced on screen, so the arrows never pile into a zigzag zoomed out.
            guard arc - last > max(0.5, 30 / view.perUnit) || arc < last else { continue }
            last = arc
            let sample = track.samples[index]
            let centre = view.screen(sample.point)
            let downhill = view.screen(sample.point + pull / slope)
            var direction = CGVector(dx: downhill.x - centre.x, dy: downhill.y - centre.y)
            let length = max(0.001, hypot(direction.dx, direction.dy))
            direction = CGVector(dx: direction.dx / length, dy: direction.dy / length)
            let road = CGFloat((track.halfWidth(.left, index: index) + track.halfWidth(.right, index: index)) * view.perUnit)
            let size = min(4 + 5 * CGFloat(min(1, slope)), max(3, road * 0.3))
            let tip = CGPoint(x: centre.x + direction.dx * size, y: centre.y + direction.dy * size)
            let back = CGPoint(x: centre.x - direction.dx * size * 0.4, y: centre.y - direction.dy * size * 0.4)
            arrows.move(to: CGPoint(x: back.x - direction.dy * size * 0.8, y: back.y + direction.dx * size * 0.8))
            arrows.addLine(to: tip)
            arrows.addLine(to: CGPoint(x: back.x + direction.dy * size * 0.8, y: back.y - direction.dx * size * 0.8))
        }
        context.stroke(arrows, with: .color(Self.slopeGreen.opacity(0.95 * alpha)), style: StrokeStyle(lineWidth: 2.2, lineCap: .round, lineJoin: .round))
    }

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
            drawSlopes(in: &context, view: view, indices: indices, raised: raised)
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
            // A hairpin's outside berm in amber, so the U-turn stands out.
            var hairpin = Path()
            for (slot, index) in indices.enumerated() where track.inHairpin[index] && track.isRaised(index) == raised {
                let next = indices[(slot + 1) % indices.count]
                guard track.inHairpin[next] else { continue }
                for side in RailSide.allCases where track.isBermed(side, at: index) {
                    let rail = side == .left ? left : right
                    hairpin.move(to: rail[slot])
                    hairpin.addLine(to: rail[(slot + 1) % indices.count])
                }
            }
            context.stroke(hairpin, with: .color(Self.hairpinAmber), style: StrokeStyle(lineWidth: 4.5, lineCap: .round))
            // Inside berms where they hold: down the middle, or wherever
            // across the road a line was drawn.
            var inside = Path()
            for lane in track.insideLanes.indices {
                let strength = track.insideLanes[lane].strength
                for (slot, index) in indices.enumerated() where track.isRaised(index) == raised {
                    let next = indices[(slot + 1) % indices.count]
                    guard strength[index] > 0.05, strength[next] > 0.05 else { continue }
                    inside.move(to: view.screen(track.insideBermPoint(lane: lane, at: index)))
                    inside.addLine(to: view.screen(track.insideBermPoint(lane: lane, at: next)))
                }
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
            // Each drawn line's ends.
            for line in blueprint.insideLines {
                for spot in [line.points.first, line.points.last].compactMap({ $0 }) {
                    guard let arc = track.arcLength(of: spot.at) else { continue }
                    let index = track.sampleIndex(atArcLength: arc)
                    let point = view.screen(track.samples[index].point + track.samples[index].normal * track.offset(across: spot.across, at: index))
                    context.fill(Path(ellipseIn: CGRect(x: point.x - 4, y: point.y - 4, width: 8, height: 8)), with: .color(.white))
                    context.stroke(Path(ellipseIn: CGRect(x: point.x - 4, y: point.y - 4, width: 8, height: 8)), with: .color(Self.insideBlue), lineWidth: 2)
                }
            }
            // The line being drawn.
            if stroke.count >= 1 {
                var path = Path()
                for (number, point) in stroke.enumerated() {
                    let sample = track.samples[point.sampleIndex]
                    let at = view.screen(sample.point + sample.normal * track.offset(across: point.across, at: point.sampleIndex))
                    if number == 0 { path.move(to: at) } else { path.addLine(to: at) }
                }
                context.stroke(path, with: .color(.white), style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round, dash: [6, 4]))
            }
            if let start = insideStart {
                let point = view.screen(track.samples[track.sampleIndex(atArcLength: start)].point)
                let ring = Path(ellipseIn: CGRect(x: point.x - 9, y: point.y - 9, width: 18, height: 18))
                context.fill(ring, with: .color(Self.insideBlue))
                context.stroke(ring, with: .color(.white), lineWidth: 2)
            }
        }

        // Islands: solid, rounded at both ends, as wide as they stand.
        for block in track.blocks where block.spine.count >= 1 {
            var spine = Path()
            spine.addLines(block.spine.map { view.screen($0) })
            if block.spine.count == 1, let only = block.spine.first { spine.addLine(to: view.screen(only)) }
            let width = CGFloat(block.radius * 2 * view.perUnit)
            let chosen = tool == .islands && selectedIsland == block.island
            let grabbed = drag == .island(block.island)
            context.stroke(spine, with: .color(chosen || grabbed ? .white : .black.opacity(0.85)), style: StrokeStyle(lineWidth: width + (chosen || grabbed ? 5 : 3), lineCap: .round, lineJoin: .round))
            context.stroke(spine, with: .color(Self.rock.opacity(tool == .islands ? 1 : 0.8)), style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
        }

        // Slope pads: a soft green patch with a chevron pointing the pull.
        for index in track.pads.indices {
            let outline = track.padOutline(index)
            guard outline.count > 2 else { continue }
            var patch = Path()
            patch.addLines(outline.map { view.screen($0) })
            patch.closeSubpath()
            let chosen = tool == .pads && selectedPad == index
            let grabbed = drag == .pad(index)
            context.fill(patch, with: .color(Self.slopeGreen.opacity(tool == .pads ? 0.45 : 0.25)))
            context.stroke(patch, with: .color(chosen || grabbed ? .white : Self.slopeGreen.opacity(0.9)), style: StrokeStyle(lineWidth: chosen || grabbed ? 2.5 : 1.2, lineJoin: .round))
            let field = track.pads[index]
            let sample = track.samples[field.centre]
            let from = sample.point + sample.normal * track.offset(across: field.across, at: field.centre)
            let heading = sample.tangent * cos(field.radians) + sample.normal * sin(field.radians)
            let a = view.screen(from - heading * 0.12), b = view.screen(from + heading * 0.12)
            var arrow = Path()
            arrow.move(to: a)
            arrow.addLine(to: b)
            let angle = atan2(Double(b.y - a.y), Double(b.x - a.x))
            for side in [-0.5, 0.5] {
                arrow.move(to: b)
                arrow.addLine(to: CGPoint(x: b.x - CGFloat(cos(angle + side)) * 7, y: b.y - CGFloat(sin(angle + side)) * 7))
            }
            context.stroke(arrow, with: .color(.white.opacity(0.9)), style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
        }

        // Rhythm pins, each on its pocket's rail, numbered in the order flown.
        let jumping = tool == .jumps
        var pinOrder: [Int: Int] = [:]
        for pin in track.rhythmPockets {
            let order = pinOrder[pin.rhythm, default: 0]
            pinOrder[pin.rhythm] = order + 1
            let at = view.screen(track.railPoint(pin.side, index: pin.sampleIndex))
            let chosen = jumping && selectedRhythm == pin.rhythm
            let grabbed = drag == .pin(rhythm: pin.rhythm, pocket: pin.pocket)
            let radius: CGFloat = grabbed ? 11 : jumping ? 8 : 5
            let dot = Path(ellipseIn: CGRect(x: at.x - radius, y: at.y - radius, width: radius * 2, height: radius * 2))
            context.fill(dot, with: .color(Self.mint.opacity(jumping ? 1 : 0.6)))
            context.stroke(dot, with: .color(.black.opacity(0.8)), lineWidth: 1.5)
            if chosen {
                let ring = Path(ellipseIn: CGRect(x: at.x - radius - 4, y: at.y - radius - 4, width: (radius + 4) * 2, height: (radius + 4) * 2))
                context.stroke(ring, with: .color(.white), lineWidth: 2)
            }
            if jumping {
                context.draw(
                    Text("\(order + 1)")
                        .font(.system(size: 9, weight: .heavy, design: .rounded))
                        .foregroundStyle(.black),
                    at: at
                )
            }
        }

        drawTosses(in: &context, view: view, bright: jumping)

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
            if case .bermEnd(let berm, let from) = drag, blueprint.berms.indices.contains(berm),
               let arc = track.arcLength(of: from ? blueprint.berms[berm].from : blueprint.berms[berm].to) {
                let point = view.screen(track.railPoint(blueprint.berms[berm].side, index: track.sampleIndex(atArcLength: arc)))
                let ring = Path(ellipseIn: CGRect(x: point.x - 9, y: point.y - 9, width: 18, height: 18))
                context.stroke(ring, with: .color(.white), lineWidth: 2)
            }
            if let start = bermStart {
                let point = view.screen(track.railPoint(start.side, index: track.sampleIndex(atArcLength: start.arc)))
                let ring = Path(ellipseIn: CGRect(x: point.x - 9, y: point.y - 9, width: 18, height: 18))
                context.fill(ring, with: .color(Self.violet))
                context.stroke(ring, with: .color(.white), lineWidth: 2)
            }
        }

        if tool == .slopes {
            for (number, stretch) in blueprint.slopes.enumerated() {
                let chosen = selectedSlope == number
                for spot in [stretch.from, stretch.to] {
                    guard let arc = track.arcLength(of: spot) else { continue }
                    let point = view.screen(track.railPoint(stretch.side, index: track.sampleIndex(atArcLength: arc)))
                    let radius: CGFloat = chosen ? 6 : 4
                    let dot = Path(ellipseIn: CGRect(x: point.x - radius, y: point.y - radius, width: radius * 2, height: radius * 2))
                    context.fill(dot, with: .color(.white))
                    context.stroke(dot, with: .color(Self.slopeGreen), lineWidth: 2)
                }
            }
            if let start = bermStart {
                let point = view.screen(track.railPoint(start.side, index: track.sampleIndex(atArcLength: start.arc)))
                let ring = Path(ellipseIn: CGRect(x: point.x - 9, y: point.y - 9, width: 18, height: 18))
                context.fill(ring, with: .color(Self.slopeGreen))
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
            let radius: CGFloat = draggingHandle == index ? 11 : active ? 8 : 5
            let dot = Path(ellipseIn: CGRect(x: knob.x - radius, y: knob.y - radius, width: radius * 2, height: radius * 2))
            context.fill(dot, with: .color(colour.opacity(active ? 1 : 0.4)))
            context.stroke(dot, with: .color(.black.opacity(0.8)), lineWidth: 1.5)
            if active, selected == index {
                let ring = Path(ellipseIn: CGRect(x: knob.x - radius - 4, y: knob.y - radius - 4, width: (radius + 4) * 2, height: (radius + 4) * 2))
                context.stroke(ring, with: .color(.white), lineWidth: 2)
            }
            if active, draggingHandle == index || heldBack {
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

/// A dial for which way a gravity slope pulls. The grey tick is the way the
/// road runs on screen and the green arrow the pull, turned with the map;
/// drag anywhere on it to point the arrow. Snaps to 15°.
private struct SlopeDial: View {
    /// Degrees from straight down the road, 90 toward the left rail.
    @Binding var angle: Double
    /// The road's heading on screen, in radians.
    let road: Double

    private static let size: CGFloat = 64

    var body: some View {
        // The map flips y, so a turn toward the left rail runs clockwise here.
        let pull = road - angle * .pi / 180
        Canvas { context, size in
            let middle = CGPoint(x: size.width / 2, y: size.height / 2)
            let radius = min(size.width, size.height) / 2 - 2
            func point(_ heading: Double, _ reach: CGFloat) -> CGPoint {
                CGPoint(x: middle.x + CGFloat(cos(heading)) * reach, y: middle.y + CGFloat(sin(heading)) * reach)
            }
            context.stroke(Path(ellipseIn: CGRect(x: middle.x - radius, y: middle.y - radius, width: radius * 2, height: radius * 2)), with: .color(.white.opacity(0.35)), lineWidth: 1.5)
            var tick = Path()
            tick.move(to: point(road, radius * 0.55))
            tick.addLine(to: point(road, radius))
            context.stroke(tick, with: .color(.white.opacity(0.5)), style: StrokeStyle(lineWidth: 3, lineCap: .round))
            var arrow = Path()
            let tip = point(pull, radius * 0.85)
            arrow.move(to: point(pull + .pi, radius * 0.35))
            arrow.addLine(to: tip)
            arrow.move(to: point(pull + 0.5, radius * 0.55))
            arrow.addLine(to: tip)
            arrow.addLine(to: point(pull - 0.5, radius * 0.55))
            context.stroke(arrow, with: .color(RailShapeEditor.slopeGreen), style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
        }
        .frame(width: Self.size, height: Self.size)
        .contentShape(Circle())
        .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
            let dx = Double(drag.location.x - Self.size / 2), dy = Double(drag.location.y - Self.size / 2)
            guard dx * dx + dy * dy > 16 else { return }
            var degrees = (road - atan2(dy, dx)) * 180 / .pi
            degrees = (degrees / 15).rounded() * 15
            degrees = degrees.truncatingRemainder(dividingBy: 360)
            if degrees > 180 { degrees -= 360 }
            if degrees <= -180 { degrees += 360 }
            if degrees != angle { angle = degrees }
        })
        .accessibilityElement()
        .accessibilityLabel("Slope direction")
        .accessibilityValue(RailShapeEditor.describe(angle))
        .accessibilityAdjustableAction { direction in
            angle += direction == .increment ? 15 : -15
            if angle > 180 { angle -= 360 }
            if angle <= -180 { angle += 360 }
        }
    }
}
