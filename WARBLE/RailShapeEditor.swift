import SwiftUI
import UIKit
import WARBLECore
import simd

/// What a tap on the builder's map does.
enum ShapeTool: String, CaseIterable, Identifiable {
    case rails = "Rails"
    case berms = "Berms"
    case inside = "Inside"
    case supercross = "Rhythm"
    case jumps = "Jumps"
    case islands = "Islands"
    case slopes = "Slopes"
    case pads = "Pads"
    case warps = "Warps"
    case scenery = "Scenery"
    case forks = "Forks"

    var id: Self { self }

    var symbol: String {
        switch self {
        case .rails: "slider.horizontal.below.rectangle"
        case .berms: "road.lanes.curved.right"
        case .inside: "scribble"
        case .supercross: "mountain.2.fill"
        case .jumps: "figure.jumprope"
        case .islands: "capsule.fill"
        case .slopes: "triangle.bottomhalf.filled"
        case .pads: "square.dashed.inset.filled"
        case .warps: "hourglass"
        case .scenery: "moon.stars.fill"
        case .forks: "arrow.triangle.branch"
        }
    }

    var hint: String {
        switch self {
        case .rails: "Tap a rail: handle · drag it along or in/out · tap it: push & reach · hold: remove"
        case .berms: "Tap twice to add · Tap to tune · Drag ends · Long press to remove"
        case .inside: "Draw on the road: inside line · two taps down the middle: straight one · hold: remove"
        case .supercross: "Tap road: drop rhythm · drag: slide · tap hump: tune single or all · hold: remove"
        case .jumps: "Move pins or aim throws: pick the mode top-left"
        case .islands: "Tap the road: island · drag it anywhere · tap it: size · hold: remove"
        case .slopes: "Tap two points on a rail to paint a slope · tap a slope: dial its pull · hold: remove"
        case .pads: "Tap the road: slope pad · drag it · tap it: size, dial & pull · hold: remove"
        case .warps: "Tap the road: time warp bunker · drag it · tap it: size & slow · hold: remove"
        case .scenery: "Tap empty sky: landmark · drag it · tap it: size & colour · hold: remove"
        case .forks: "Tap where the bypass starts, then where it rejoins the main track · hold: remove"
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
/// The flown tosses for one blueprint, so the map's canvas does not re-fly
/// them every frame.
struct MappedThrowFlight {
    var rhythm: Int
    var link: Int
    var launchSample: Int
    var flight: TrackEngine.TossFlight
}

struct JumpPreviewRequest: Equatable, Sendable {
    let blueprint: TrackBlueprint
    let configuration: TrackConfiguration
    let speed: Double
}

struct JumpPreview: Sendable {
    let request: JumpPreviewRequest
    var mapped: [MappedThrowFlight] = []
    var rides: [TrackEngine.TossFlight] = []
}

/// Thrown while the pilot drags an aim arrow: instant overlay before the
/// debounced blueprint commit lands.
struct ThrowAimDragLive {
    var rhythm: Int
    var link: Int
    var launchSample: Int
    var flight: TrackEngine.TossFlight
}

struct RailShapeEditor: View {
    @Binding var blueprint: TrackBlueprint
    @Binding var focusedRhythm: Int?
    let track: TrackGeometry
    let configuration: TrackConfiguration
    @Environment(\.displayScale) private var displayScale
    @State var bermLayers: [Int: BermLayer] = [:]
    let tool: ShapeTool
    /// Whether a drag on a jump moves its pin or aims its throw.
    @Binding var jumpMode: JumpHandleMode
    /// The piece selected in the builder's list, glowing on the map.
    var highlightPiece: Int?
    var tint: Color = .cyan

    @State var zoom: CGFloat = 1
    /// The 3D look at the track being drawn, over the flat map.
    @State var show3D = UserDefaults.standard.bool(forKey: "builder3D")
    @State var pan: CGSize = .zero
    @State var pinchStart: (zoom: CGFloat, pan: CGSize, anchor: CGPoint)?
    @State var panStart: CGSize = .zero
    @State var drag: Drag?
    /// Where the grabbed thing sat when the drag began: in the world, on
    /// the lap, and (for a handle) how far it pushed.
    @State var dragGrab: SIMD2<Double> = .zero
    @State var dragStart: TrackGeometry.Placement?
    @State var dragHint = 0
    @State var dragFrom = 0.0
    /// How far down the lap a grabbed pin's marker (its lip) sits past the pocket's own spot, so a drag moves the pocket by the lip.
    @State var pinLead = 0.0
    /// An inside line being drawn: each point on the lap and across the road.
    @State var stroke: [StrokePoint] = []
    /// The map's fit, held still while a handle is dragged so the map never
    /// rescales under the finger as the rail moves out.
    @State var dragFit: MapFit?
    @State var bermStart: BermMark?
    /// The berm under the pointer (Catalyst / iPad pointer), lit softly.
    @State var hoveredBerm: Int?
    @State var selectedBerm: Int?
    /// The first tap of an inside berm being painted, in arc length.
    @State var insideStart: Double?
    /// The painted inside berm whose thickness and flare sliders are up.
    @State var selectedInside: Int?
    /// The handle whose push and reach sliders are up.
    @State var selected: Int?
    @State var selectedSupercross: Int?
    @State var selectedSupercrossMound: Int?
    @State var supercrossPreset: TrackBlueprint.SupercrossRhythm.Preset = .triple
    @State var selectedPocket: Int?
    /// The ride-line anchor whose Bezier handles are showing.
    @State var rideFocus: Int?
    /// Which ride line is being edited, when there are several.
    @State var rideLineIndex = 0
    @State var landingIndex = 0
    /// The drawn inside line being edited with the Inside tool.
    @State var insideLineIndex = 0
    /// Scissors: a drag along the ride line cuts that stretch out of it.
    @State var rideScissors = false
    /// Which throw link (0 = first pin → second) is selected for map aiming.
    @State var selectedThrowLink: Int?
    @State var selectedIsland: Int?
    /// The gravity slope whose strength slider is up.
    @State var selectedSlope: Int?
    @State var selectedPad: Int?
    /// The landmark whose sliders are up, and what a tap on empty sky hangs.
    @State var selectedLandmark: Int?
    @State var stamp: Scenery.Kind = .planet
    /// The sky's stars, glow and tint panel is up.
    @State var tuningSky = false
    @State var notice: String?
    /// First tap on the road while the Fork tool is active.
    @State var forkSplitSpot: TrackBlueprint.Spot?
    /// Second tap ends the fork span.
    @State var forkJoinSpot: TrackBlueprint.Spot?
    /// A slider panel folded down to its title, to see the map under it.
    @State var panelFolded = false
    /// The map's size, so a panel never covers all of it.
    @State var mapSize: CGSize = .zero
    @State var jumpSpeed = 1
    @State var jumpPreview: JumpPreview?

    var jumpRequest: JumpPreviewRequest {
        JumpPreviewRequest(blueprint: track.blueprint, configuration: configuration,
                           speed: configuration.cruiseSpeed * Double(jumpSpeed))
    }
    /// Fast arrow while dragging; heavy clamp/snap runs once on release.
    @State var throwAimDragLive: ThrowAimDragLive?
    @State var throwAimDragDraft: TrackBlueprint.ThrowAim?
    @State var throwAimDragLastFrame: CFTimeInterval = 0
    /// Strength at throw-aim grab; rotation is primary, length is secondary.
    @State var throwAimDragStrength: Double?
    @State var throwAimDragStartSpan: CGFloat?

    /// What a one-finger drag has hold of.
    enum Drag: Equatable {
        case handle(Int)
        case bermEnd(Int, from: Bool)
        case pin(rhythm: Int, pocket: Int)
        case throwAim(rhythm: Int, link: Int)
        case island(Int)
        case pad(Int)
        case supercross(Int)
        case landmark(Int)
        case stroke
        case rideStroke
        case rideCut
        case rideAnchor(Int)
        case rideArm(Int, forward: Bool)
    }

    struct StrokePoint: Equatable {
        var arc: Double
        var across: Double
        var sampleIndex: Int
    }

    var draggingHandle: Int? {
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
    /// The race's hairpin-hill orange (`FeatureLook` stock), never a berm violet.
    static let hairpinAmber = Color(red: 1.0, green: 0.48, blue: 0.10)
    /// The race's bank-turn gold (`FeatureLook` stock).
    static let bankGold = Color(red: 1.0, green: 0.82, blue: 0.10)
    /// The race's slope green, so a slope reads the same in both places.
    static let slopeGreen = Color(red: 0.40, green: 1.0, blue: 0.50)
    static let maximumZoom: CGFloat = 12
    /// How close, in points, a tap has to land to a rail or a handle.
    static let reach: CGFloat = 26
    /// Grab slop for a throw arrow on the map (touch and mouse).
    static let throwReach: CGFloat = 44

    var body: some View {
        mapCanvas
            .overlay(alignment: .topLeading) { topLeadingBar }
            .clipped()
            .preference(key: ShapePanelOpen.self, value: panelOpen)
            .onChange(of: tool) { _, new in toolChanged(to: new) }
            .onChange(of: jumpMode) {
                cancelThrowAimDrag()
                if jumpMode == .ride { makeRideLineEditable() }
                if jumpMode != .aim { selectedThrowLink = nil }
                if jumpMode != .move { selectedPocket = nil }
                notice = nil
            }
            .onAppear {
                if editsAnchoredLine { makeRideLineEditable() }
            }
            .onChange(of: blueprint.pieces) { clearSelection() }
            .modifier(SelectionResetModifier(
                handles: blueprint.handles.count,
                berms: blueprint.berms.count,
                rhythms: blueprint.rhythms.count,
                supercross: blueprint.supercrossRhythms.count,
                islands: blueprint.islands.count,
                slopes: blueprint.slopes.count,
                pads: blueprint.pads.count,
                landmarks: scenery.landmarks.count,
                onHandlesDrop: { selected = nil },
                onBermsDrop: { selectedBerm = nil },
                onRhythmsDrop: { focusedRhythm = nil },
                onSupercrossDrop: { selectedSupercross = nil; selectedSupercrossMound = nil },
                onIslandsDrop: { selectedIsland = nil },
                onSlopesDrop: { selectedSlope = nil },
                onPadsDrop: { selectedPad = nil },
                onLandmarksDrop: { selectedLandmark = nil }
            ))
            .onChange(of: selectedLandmark) { _, picked in if picked != nil { tuningSky = false } }
            .onChange(of: focusedRhythm) { _, index in
                if let index, let pocket = selectedPocket, blueprint.rhythms.indices.contains(index),
                   !blueprint.rhythms[index].pockets.indices.contains(pocket) {
                    selectedPocket = nil
                } else if index == nil { selectedPocket = nil }
            }
    }

    private var mapCanvas: some View {
        GeometryReader { proxy in
            let view = mapView(size: proxy.size)
            let request = view.map { BermRequest(blueprint: blueprint, configuration: configuration,
                                                 view: $0, scale: displayScale) }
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
                    onScroll: { phase, move in scrolled(phase, move) },
                    onHover: { point in hoverChanged(point, view) }
                )
                if show3D {
                    Track3DPreview(blueprint: blueprint, configuration: configuration)
                        .transition(.opacity)
                }
                if !show3D {
                    zoomControls
                        .padding(.trailing, 10)
                        // Below the builder's tool chips, which sit over the map's top.
                        .padding(.top, 52)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                Button {
                    withAnimation(.easeOut(duration: 0.15)) { show3D.toggle() }
                } label: {
                    Label(show3D ? "Map" : "3D", systemImage: show3D ? "map" : "cube")
                        .font(.display(13))
                        .padding(.horizontal, 12).padding(.vertical, 8)
                        .background(Capsule().fill(show3D ? Color.cyan.opacity(0.85) : Color.black.opacity(0.7)))
                        .foregroundStyle(show3D ? .black : .white)
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .padding(12)
                .accessibilityIdentifier("builder-3d-toggle")
            }
            .overlay(alignment: panelAlignment(view)) {
                toolPanel(view)
                // Out of the way while a finger drags on the map, so the
                // thing being dragged is never under the panel.
                .opacity(drag == nil ? 1 : 0.15)
                .allowsHitTesting(drag == nil)
                .animation(.easeOut(duration: 0.12), value: drag == nil)
            }
            .task(id: jumpRequest) { await traceJumps(jumpRequest) }
            .task(id: request) {
                if let request { await renderBerms(request) }
            }
            .onAppear { mapSize = proxy.size }
            .onChange(of: proxy.size) { _, size in mapSize = size }
            .overlay(alignment: .bottomLeading) {
                VStack(alignment: .leading, spacing: 6) {
                if tool == .berms, !blueprint.berms.isEmpty {
                    bermCycler
                }
                // The hint gives way to an open panel; a notice always shows.
                if notice != nil || !panelOpen || proxy.size.width > 560 {
                    Text(notice ?? (tool == .jumps ? jumpHint : tool.hint))
                        .font(.display(11))
                        .foregroundStyle(notice == nil ? .white.opacity(0.7) : .orange)
                        .lineLimit(2)
                        .minimumScaleFactor(0.85)
                        .frame(maxWidth: panelOpen ? max(120, proxy.size.width - 290) : proxy.size.width - 20, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(RoundedRectangle(cornerRadius: 8).fill(Color.black.opacity(0.6)))
                        .padding(10)
                        .allowsHitTesting(false)
                }
                }
            }
        }
    }

    @ViewBuilder
    private var topLeadingBar: some View {
        // Below the builder's tool chips, which sit over the map's top.
        if tool == .scenery {
            sceneryBar.padding(.leading, 10).padding(.top, 52)
        } else if tool == .supercross {
            supercrossStampBar.padding(.leading, 10).padding(.top, 52)
        } else if editingInside, let active = activeRide {
            insideLineBar(active).padding(.leading, 10).padding(.top, 52)
        } else if tool == .jumps {
            VStack(alignment: .leading, spacing: 6) {
                jumpModeBar
                if !track.rhythmPockets.isEmpty || !track.rideCutouts.isEmpty {
                    jumpSpeedBar
                }
                if jumpMode == .ride {
                    rideLineBar
                    if !track.rideCutouts.isEmpty { rideLandingBar }
                }
            }
            .padding(.leading, 10).padding(.top, 52)
        }
    }

    /// The open tool's slider panel, if any.
    @ViewBuilder
    private func toolPanel(_ view: MapView?) -> some View {
        switch tool {
        case .rails:
            if let index = selected, blueprint.handles.indices.contains(index) { handlePanel(index).padding(10) }
        case .inside:
            if let index = selectedInside, (blueprint.insideBerms ?? []).indices.contains(index) { insidePanel(index).padding(10) }
        case .supercross:
            if let index = selectedSupercross, blueprint.supercrossRhythms.indices.contains(index) { supercrossPanel(index).padding(10) }
        case .jumps:
            if let index = focusedRhythm, blueprint.rhythms.indices.contains(index) { rhythmPanel(index).padding(10) }
        case .berms:
            if let index = selectedBerm, blueprint.berms.indices.contains(index) {
                bermPanel(index)
                    .padding(10)
                    .padding(.top, 52)
                    .padding(.bottom, 82)
            }
        case .islands:
            if let index = selectedIsland, blueprint.islands.indices.contains(index) { islandPanel(index).padding(10) }
        case .slopes:
            if let index = selectedSlope, blueprint.slopes.indices.contains(index) { slopePanel(index, view).padding(10) }
        case .pads:
            if let index = selectedPad, blueprint.pads.indices.contains(index) { padPanel(index, view).padding(10) }
        case .warps:
            if let index = selectedPad, blueprint.pads.indices.contains(index) { warpPanel(index).padding(10) }
        case .scenery:
            if let index = selectedLandmark, scenery.landmarks.indices.contains(index) {
                landmarkPanel(index).padding(10)
            } else if tuningSky {
                skyPanel.padding(10)
            }
        case .forks:
            forkPanel.padding(10)
        }
    }

    private var panelOpen: Bool {
        switch tool {
        case .rails: selected.map(blueprint.handles.indices.contains) ?? false
        case .supercross: selectedSupercross.map(blueprint.supercrossRhythms.indices.contains) ?? false
        case .jumps: focusedRhythm.map(blueprint.rhythms.indices.contains) ?? false
        case .islands: selectedIsland.map(blueprint.islands.indices.contains) ?? false
        case .slopes: selectedSlope.map(blueprint.slopes.indices.contains) ?? false
        case .pads, .warps: selectedPad.map(blueprint.pads.indices.contains) ?? false
        case .scenery: tuningSky || (selectedLandmark.map(scenery.landmarks.indices.contains) ?? false)
        case .berms: selectedBerm.map(blueprint.berms.indices.contains) ?? false
        case .inside: selectedInside.map((blueprint.insideBerms ?? []).indices.contains) ?? false
        case .forks: true
        }
    }

    private var forkPanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Bypass")
                .font(.text(13, .bold))
            Text("Same distance on the main loop and the bypass — tap both ends on the map. Orange dashed line is the detour.")
                .font(.text(11))
                .foregroundStyle(.secondary)
            if let lengths = forkLengthSummary() {
                Text("Main \(lengths.main, format: .number.precision(.fractionLength(2))) · Bypass \(lengths.bypass, format: .number.precision(.fractionLength(2)))")
                    .font(.figure(11))
                if abs(lengths.main - lengths.bypass) > 0.08 {
                    Text("Lengths differ — match if you want the same lap distance.")
                        .font(.text(10))
                        .foregroundStyle(.orange)
                }
            }
            if blueprint.forks.indices.contains(0) {
                let sep = Binding(
                    get: { blueprint.forks[0].separation },
                    set: { blueprint.forks[0].separation = min(1.2, max(0, $0)) }
                )
                LabeledContent("Separate") {
                    Slider(value: sep, in: 0 ... 0.85)
                }
                .font(.text(11))
            }
            Button("Match main length (straight)") { syncForkBypass(defaultStraight: true) }
                .buttonStyle(.borderedProminent)
            DisclosureGroup("Shape bypass") {
                HStack {
                    Button("Straight bit") { appendForkPiece(.straight(0.45, blueprint.pieces.first?.halfWidth ?? 0.5)) }
                    Button("Arc") {
                        appendForkPiece(.init(shape: .arc(radius: 2.5, degrees: 45), halfWidth: blueprint.pieces.first?.halfWidth ?? 0.5))
                    }
                }
                .buttonStyle(.bordered)
            }
            .font(.text(11))
            if !blueprint.forks.isEmpty {
                Button("Remove bypass", role: .destructive) {
                    blueprint.forks = []
                    forkSplitSpot = nil
                    forkJoinSpot = nil
                }
            }
        }
        .frame(maxWidth: 260, alignment: .leading)
    }

    func forkLengthSummary() -> (main: Double, bypass: Double)? {
        let split = forkSplitSpot ?? blueprint.forks.first?.split
        let join = forkJoinSpot ?? blueprint.forks.first?.join
        guard let split, let join,
              let main = TrackBlueprint.TrackFork.mainSpanLength(split: split, join: join, arcLength: { track.arcLength(of: $0) }, totalLength: track.totalLength)
        else { return nil }
        let pieces = blueprint.forks.first?.alternate ?? []
        let bypass = TrackBlueprint.TrackFork.alternateLaidLength(pieces)
        return (main, bypass)
    }

    /// Writes split/join spots and the bypass pieces (straight = main span by default).
    func syncForkBypass(defaultStraight: Bool) {
        guard let split = forkSplitSpot, let join = forkJoinSpot else {
            notice = "Tap both ends on the road first"
            return
        }
        guard let span = TrackBlueprint.TrackFork.mainSpanLength(split: split, join: join, arcLength: { track.arcLength(of: $0) }, totalLength: track.totalLength), span > 0.05 else {
            notice = "Split and join need more distance apart"
            return
        }
        let halfWidth = blueprint.pieces.first?.halfWidth ?? 0.5
        var fork = blueprint.forks.first ?? TrackBlueprint.TrackFork(split: split, join: join, alternate: [])
        fork.split = split
        fork.join = join
        if defaultStraight || fork.alternate.isEmpty {
            fork.alternate = TrackBlueprint.TrackFork.matchedStraightBypass(span: span, halfWidth: halfWidth)
        }
        blueprint.forks = [fork]
        notice = String(format: "Bypass %.2f along the main loop", span)
    }

    private func appendForkPiece(_ piece: TrackBlueprint.Piece) {
        guard forkSplitSpot != nil, forkJoinSpot != nil else {
            notice = "Tap both ends on the map first"
            return
        }
        syncForkBypass(defaultStraight: false)
        blueprint.forks[0].alternate.append(piece)
    }

    private func cancelThrowAimDrag() {
        throwAimDragLive = nil
        throwAimDragDraft = nil
        throwAimDragStrength = nil
        throwAimDragStartSpan = nil
    }

    /// The tool shows a line edited by anchors: the ride line, or the
    /// Inside tool's drawn lines.
    var editsAnchoredLine: Bool {
        (tool == .jumps && jumpMode == .ride) || tool == .inside
    }

    func toolChanged(to new: ShapeTool) {
        // The builder's jump list switches to Jumps and picks a jump in
        // one go: keep that pick rather than clear it.
        let keep = new == .jumps ? focusedRhythm : nil
        clearSelection()
        focusedRhythm = keep
        // Old freehand inside lines turn into anchors when the Inside tool opens.
        if editsAnchoredLine { makeRideLineEditable() }
        notice = nil
        if new == .forks, let fork = blueprint.forks.first {
            forkSplitSpot = fork.split
            forkJoinSpot = fork.join
        }
    }

    private func clearSelection() {
        cancelThrowAimDrag()
        bermStart = nil
        insideStart = nil
        selected = nil
        selectedSupercross = nil
        selectedSupercrossMound = nil
        focusedRhythm = nil
        selectedPocket = nil
        rideFocus = nil
        selectedThrowLink = nil
        selectedBerm = nil
        selectedIsland = nil
        selectedSlope = nil
        selectedPad = nil
        selectedInside = nil
        selectedLandmark = nil
        forkSplitSpot = nil
        forkJoinSpot = nil
        tuningSky = false
        stroke = []
    }

    // Keep the controls across the map from the selected bend.
    private func panelAlignment(_ view: MapView?) -> Alignment {
        guard tool == .berms, let view, let index = selectedBerm,
              blueprint.berms.indices.contains(index),
              let middle = bermMidpoint(blueprint.berms[index]) else { return .bottomTrailing }
        let point = view.screen(track.railPoint(blueprint.berms[index].side, index: middle))
        return point.x > view.fit.size.width / 2 ? .bottomLeading : .bottomTrailing
    }

    /// A panel of sliders over the map's corner.
    func panel<Content: View>(_ title: String, close: @escaping () -> Void, accent: Color, @ViewBuilder content: () -> Content) -> some View {
        let sliders = content()
        // Never taller than leaves the map usable: long panels scroll, and
        // the chevron folds any panel down to its title.
        let tallest = max(110, mapSize.height - 175)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 2) {
                Text(title)
                    .font(.display(11))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Spacer(minLength: 4)
                Button {
                    withAnimation(.easeInOut(duration: 0.15)) { panelFolded.toggle() }
                } label: {
                    Image(systemName: panelFolded ? "chevron.up.circle.fill" : "chevron.down.circle.fill")
                        .font(.system(size: 16))
                        .frame(width: 32, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(panelFolded ? "Show sliders" : "Fold sliders away")
                Button(action: close) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 16))
                        .frame(width: 32, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close sliders")
            }
            if !panelFolded {
                ViewThatFits(in: .vertical) {
                    VStack(alignment: .leading, spacing: 6) { sliders }
                    ScrollView {
                        VStack(alignment: .leading, spacing: 6) { sliders }
                    }
                    .scrollIndicators(.visible)
                }
                .frame(maxHeight: tool == .berms ? nil : tallest)
            }
        }
        .padding(10)
        .frame(width: 250)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.black.opacity(0.82)))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(accent.opacity(0.5), lineWidth: 1))
        .foregroundStyle(.white)
    }

    private var rideLandingBar: some View {
        let count = track.rideCutouts.count
        let cut = min(landingIndex, count - 1)
        return HStack {
            Picker("Landing", selection: $landingIndex) {
                ForEach(0 ..< count, id: \.self) { index in
                    Text("Cut \(index + 1)").tag(index)
                }
            }
            .labelsHidden()
            slider("Lean", value: Binding(
                get: { blueprint.rideLanding(at: cut) },
                set: { blueprint.setRideLanding($0, at: cut, count: count) }
            ), in: 0 ... 1, format: "%.0f%%", scale: 100)
        }
        .onChange(of: count) { landingIndex = min(landingIndex, max(0, count - 1)) }
        .frame(width: 290)
        .padding(6)
        .background(.black.opacity(0.8), in: RoundedRectangle(cornerRadius: 10))
    }

    /// A rhythm's sliders: how many pins, which rail first, how deep and
    /// wide each pocket, how hard the chicane closes and the toss throws.
    private func rhythmPanel(_ index: Int) -> some View {
        let rhythm = blueprint.rhythms[index]
        func update(_ change: (inout TrackBlueprint.Rhythm) -> Void) {
            guard blueprint.rhythms.indices.contains(index) else { return }
            change(&blueprint.rhythms[index])
        }
        let pins = track.lapOrder(of: rhythm).map(\.pocket)
        let pinLabel = selectedPocket.flatMap { pins.firstIndex(of: $0) }.map { "pin \($0 + 1)" } ?? "all pins"
        return panel("Jump \(index + 1) · \(rhythm.count) pins · \(pinLabel)", close: { focusedRhythm = nil; selectedPocket = nil }, accent: Self.mint) {
            HStack(spacing: 6) {
                Picker("Pins", selection: Binding(
                    get: { rhythm.count },
                    set: { count in
                        update {
                            $0 = track.resizing($0, to: count)
                            if $0.throwAims != nil { $0.ensureThrowAims() }
                        }
                    }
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
                    guard blueprint.rhythms.indices.contains(index) else { return }
                    blueprint.rhythms.remove(at: index)
                    focusedRhythm = nil
                    selectedPocket = nil
                    selectedThrowLink = nil
                    FeedbackCenter.shared.controlPressed()
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 12))
                        .frame(width: 28, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.red)
                .accessibilityLabel("Remove rhythm")
                Button {
                    let copy = track.duplicating(rhythm)
                    blueprint.rhythms.append(copy)
                    focusedRhythm = blueprint.rhythms.count - 1
                    selectedPocket = nil
                } label: {
                    Image(systemName: "plus.square.on.square")
                        .font(.system(size: 12))
                        .frame(width: 28, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Duplicate jump")
            }
            HStack(spacing: 8) {
                Toggle("One wall", isOn: Binding(get: { rhythm.oneWall }, set: { on in update { $0.oneWall = on } }))
                Toggle("Chicane", isOn: Binding(get: { rhythm.chicane > 0 }, set: { on in update { $0.chicane = on ? 0.8 : 0 } }))
            }
            .toggleStyle(.button)
            .buttonStyle(.bordered)
            .controlSize(.small)
            .font(.text(10, .semibold))
            .tint(Self.mint)
            jumpNudgeRow(index)
            Toggle("Aim throws", isOn: Binding(
                get: { rhythm.throwAims != nil },
                set: { on in
                    update {
                        if on { $0.ensureThrowAims() } else { $0.throwAims = nil }
                    }
                }
            ))
            .font(.text(11, .semibold))
            .toggleStyle(.switch)
            .tint(Self.mint)
            if let aims = rhythm.throwAims {
                ForEach(aims.indices, id: \.self) { link in
                    let aim = aims[link]
                    let picked = jumpMode == .aim && selectedThrowLink == link
                    // A row picks that throw and switches to Aim, so the
                    // step buttons above work on it.
                    Button {
                        FeedbackCenter.shared.tap()
                        jumpMode = .aim
                        selectedPocket = nil
                        selectedThrowLink = link
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: picked ? "scope" : "arrow.up.forward")
                                .font(.system(size: 9, weight: .bold))
                            Text("Throw \(link + 1) → \(link + 2): \(Int(aim.heading.rounded()))° · \(Int((aim.strength * 100).rounded()))%")
                                .font(.display(10, weight: picked ? 700 : 600))
                            Spacer(minLength: 0)
                        }
                        .foregroundStyle(picked ? Self.mint : .white.opacity(0.85))
                        .frame(minHeight: 22)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                if let link = selectedThrowLink, aims.indices.contains(link) {
                    let pocket = TrackBlueprint.Rhythm.metrics(for: aims[link])
                    Text(String(format: "Jump \(link + 1) pocket: depth %.2f · width %.2f", pocket.depth, pocket.width))
                        .font(.text(9, .medium))
                        .foregroundStyle(.white.opacity(0.45))
                }
            } else {
                slider("Depth", value: Binding(get: { rhythm.depth }, set: { value in update { $0.depth = (value * 100).rounded() / 100 } }), in: 0.05 ... 0.6, format: "%.2f")
                slider("Width", value: Binding(get: { rhythm.width }, set: { value in update { $0.width = (value * 20).rounded() / 20 } }), in: 0.3 ... 4, format: "%.2f")
                slider("Toss", value: Binding(get: { rhythm.toss }, set: { value in update { $0.toss = (value * 20).rounded() / 20 } }), in: 0 ... 1, format: "%.0f%%", scale: 100)
            }
            jumpWallControls(index)
            Text("Landing lean · straight to forward")
                .font(.text(11)).foregroundStyle(.secondary)
            ForEach(pins.indices, id: \.self) { position in
                let pin = pins[position]
                slider("Pin \(position + 1)", value: Binding(
                    get: { rhythm.landingBlend(for: pin) },
                    set: { value in update { $0.setLandingBlend(value, for: pin) } }
                ), in: 0 ... 1, format: "%.0f%%", scale: 100)
            }
            if rhythm.chicane > 0 {
                slider("Close", value: Binding(get: { rhythm.chicane }, set: { value in update { $0.chicane = (value * 20).rounded() / 20 } }), in: 0.05 ... 1, format: "%.0f%%", scale: 100)
            }
        }
    }

    private func bermPanel(_ index: Int) -> some View {
        // Bindings read the live berm, not a `let` copy snapped when the
        // panel first built: a stale get returns stock hold/squish and the
        // slider writes that back over whatever you set.
        func live() -> TrackBlueprint.BermStretch? {
            blueprint.berms.indices.contains(index) ? blueprint.berms[index] : nil
        }
        func update(_ change: (inout TrackBlueprint.BermStretch) -> Void) {
            guard blueprint.berms.indices.contains(index) else { return }
            change(&blueprint.berms[index])
        }
        let side = live()?.side ?? .left
        let order = bermsInLapOrder
        let number = (order.firstIndex(of: index) ?? index) + 1
        return panel("Berm \(number) · \(side == .left ? "left" : "right")", close: { selectedBerm = nil }, accent: Self.violet) {
            slider("Slope", value: Binding(get: { live()?.feltSlope ?? 1 }, set: { value in update { $0.slope = (value * 20).rounded() / 20 } }), in: 0 ... TrackBlueprint.BermStretch.slopeMost, format: "%.0f%%", scale: 100)
            slider("Thickness", value: Binding(get: { live()?.bowl ?? configuration.bermBowlWidth }, set: { value in update { $0.bowl = (value * 10).rounded() / 10 } }), in: 0.2 ... 2, format: "%.0f%%", scale: 50)
            slider("Flare", value: Binding(get: { live()?.flare ?? 0 }, set: { value in update { $0.flare = value < 0.01 ? nil : (value * 100).rounded() / 100 } }), in: 0 ... 0.5, format: "%.0f%%", scale: 100)
            Text("Flare: how gradually the berm forms from each end. 0% runs full thickness to its ends; 50% swells all the way to the middle.")
                .foregroundStyle(.white.opacity(0.55)).font(.text(11))
            slider("Hold", value: Binding(get: { live()?.feltDeck ?? 0 }, set: { value in update { $0.deck = (value * 20).rounded() / 20 } }), in: 0 ... TrackEngine.bermDeckMaxHold, format: "%.0f%%", scale: 100 / 1.5)
            Text("Hold is the flat top deck in from the rail. 150% is still the old half-ship-wide shelf; higher values reach across for two-level decks.")
                .foregroundStyle(.white.opacity(0.55)).font(.text(11))
            Toggle("Rail pull", isOn: Binding(get: { live()?.pullOn ?? true }, set: { on in update { $0.pull = on } }))
                .font(.text(11, .semibold))
                .toggleStyle(.switch)
                .tint(.mint)
            Text("The lip carries a mint rail. Reach it without the speed to jump and you ride it; it never drops you off the back.")
                .foregroundStyle(.orange).font(.text(11))
            Text(configuration.bermHold > 0
                 ? "Rail pull on: the lip holds a ship riding it. Steer away to drop back in."
                 : "Lip pull is off in this mode. Rail pull only acts on contact grip here.")
                .foregroundStyle(Color.mint).font(.text(11))
            Button(role: .destructive) {
                blueprint.berms.remove(at: index)
                selectedBerm = nil
            } label: {
                Label("Remove berm", systemImage: "trash")
                    .font(.text(11, .semibold))
            }
            .buttonStyle(.bordered)
            .tint(.red)
        }
    }

    /// An island's size and place across the road.
    private func islandPanel(_ index: Int) -> some View {
        func update(_ change: (inout TrackBlueprint.Island) -> Void) {
            guard blueprint.islands.indices.contains(index) else { return }
            change(&blueprint.islands[index])
        }
        let island = blueprint.islands[index]
        return panel(island.isSpine ? "Spine \(index + 1)" : "Island \(index + 1)", close: { selectedIsland = nil }, accent: Self.rock) {
            Toggle("Centre spine", isOn: Binding(get: { island.isSpine }, set: { on in update { $0.spine = on } }))
                .font(.text(11, .semibold))
                .toggleStyle(.switch)
                .tint(.mint)
            if island.isSpine {
                slider("Face slope", value: Binding(get: { island.faceSlope ?? 1 }, set: { value in update { $0.faceSlope = (value * 20).rounded() / 20 } }), in: 0 ... 2, format: "%.0f%%", scale: 100)
                slider("Rail width", value: Binding(get: { min(0.85, island.grindZone ?? 0.55) }, set: { value in update { $0.grindZone = (value * 100).rounded() / 100 } }), in: 0.15 ... 0.85, format: "%.0f%%", scale: 100)
            }
            slider("Length", value: Binding(get: { island.length }, set: { value in update { $0.length = (value * 20).rounded() / 20 } }), in: 0.1 ... 3, format: "%.2f")
            slider("Width", value: Binding(get: { island.width }, set: { value in update { $0.width = (value * 100).rounded() / 100 } }), in: 0.04 ... 0.5, format: "%.2f")
            slider("Across", value: Binding(get: { island.across }, set: { value in update { $0.across = (value * 50).rounded() / 50 } }), in: -1 ... 1, format: "%+.2f")
            Button(role: .destructive) {
                blueprint.islands.remove(at: index)
                selectedIsland = nil
            } label: {
                Label("Remove island", systemImage: "trash")
                    .font(.text(11, .semibold))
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
                        .font(.text(9, .medium))
                        .foregroundStyle(.white.opacity(0.6))
                        .fixedSize(horizontal: false, vertical: true)
                    Button {
                        blueprint.slopes.remove(at: index)
                        selectedSlope = nil
                    } label: {
                        Label("Remove", systemImage: "trash")
                            .font(.text(11, .semibold))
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
                .font(.text(11, .semibold))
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
                        .font(.text(9, .medium))
                        .foregroundStyle(.white.opacity(0.6))
                        .fixedSize(horizontal: false, vertical: true)
                    Button {
                        blueprint.pads.remove(at: index)
                        selectedPad = nil
                    } label: {
                        Label("Remove", systemImage: "trash")
                            .font(.text(11, .semibold))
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
                .font(.text(11, .semibold))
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
    func padUnder(_ point: CGPoint, _ view: MapView) -> Int? {
        let world = view.world(point)
        for index in track.pads.indices.reversed() {
            // Each tool picks only its own: slope pads or time warps.
            guard track.isWarp(index) == (tool == .warps) else { continue }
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
                    .font(.display(11))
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

    /// A jump's walls: how steep the takeoff (the side a ship leaves each
    /// pocket by) and the landing (the side it comes in over) are. Each
    /// reads as the wall's angle off the rail, from the pocket's own size.
    private func jumpWallControls(_ index: Int) -> some View {
        func live() -> TrackBlueprint.Rhythm? {
            blueprint.rhythms.indices.contains(index) ? blueprint.rhythms[index] : nil
        }
        func update(_ change: (inout TrackBlueprint.Rhythm) -> Void) {
            guard blueprint.rhythms.indices.contains(index) else { return }
            change(&blueprint.rhythms[index])
        }
        func degrees(_ steepness: Double) -> Int {
            guard let rhythm = live() else { return 0 }
            let shape = rhythm.pocketShape(atLapOrder: 0)
            let reach = max(0.05, shape.width / 2) / max(0.1, steepness)
            // A handle never leans its rail steeper than `handleLean`.
            let lean = min(TrackGeometry.handleLean, 1.5 * shape.depth / reach)
            return Int((atan(lean) * 180 / .pi).rounded())
        }
        func store(_ value: Double) -> Double? {
            let snapped = (value * 20).rounded() / 20
            return abs(snapped - 1) < 0.001 ? nil : snapped
        }
        let range = TrackBlueprint.Rhythm.steepnessRange
        return VStack(alignment: .leading, spacing: 4) {
            Text("Pocket walls · gentle ramp to steep lip")
                .font(.text(11)).foregroundStyle(.secondary)
            slider("Takeoff \(degrees(live()?.takeoffSteepness ?? 1))°", value: Binding(
                get: { live()?.takeoffSteepness ?? 1 },
                set: { value in update { $0.takeoff = store(value) } }
            ), in: range, format: "%.0f%%", scale: 100)
            slider("Landing \(degrees(live()?.landingSteepness ?? 1))°", value: Binding(
                get: { live()?.landingSteepness ?? 1 },
                set: { value in update { $0.landing = store(value) } }
            ), in: range, format: "%.0f%%", scale: 100)
        }
    }

    /// A painted inside berm: how thick its rut is and how gradually it
    /// swells up out of the road and settles back.
    private func insidePanel(_ index: Int) -> some View {
        func live() -> TrackBlueprint.BermStretch? {
            guard let berms = blueprint.insideBerms, berms.indices.contains(index) else { return nil }
            return berms[index]
        }
        func update(_ change: (inout TrackBlueprint.BermStretch) -> Void) {
            guard let berms = blueprint.insideBerms, berms.indices.contains(index) else { return }
            change(&blueprint.insideBerms![index])
        }
        return panel("Inside berm \(index + 1)", close: { selectedInside = nil }, accent: Self.insideBlue) {
            slider("Thickness", value: Binding(get: { live()?.bowl ?? 1 }, set: { value in
                let snapped = (value * 20).rounded() / 20
                update { $0.bowl = abs(snapped - 1) < 0.001 ? nil : snapped }
            }), in: 0.3 ... 2.5, format: "%.0f%%", scale: 100)
            slider("Flare", value: Binding(get: { live()?.flare ?? 0.47 }, set: { value in
                let snapped = (value * 100).rounded() / 100
                update { $0.flare = abs(snapped - 0.47) < 0.001 ? nil : snapped }
            }), in: 0.05 ... 0.5, format: "%.0f%%", scale: 100)
            Text("Thickness: how wide the rut grabs (100% is stock). Flare: how long it takes to swell up and settle at each end -- low is a quick, steep rise, 50% swells the whole way.")
                .foregroundStyle(.white.opacity(0.55)).font(.text(11))
            Button(role: .destructive) {
                blueprint.insideBerms?.remove(at: index)
                selectedInside = nil
            } label: {
                Label("Remove inside berm", systemImage: "trash")
                    .font(.text(11, .semibold))
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.bordered)
            .tint(.red)
        }
    }

    /// A time warp bunker: how big a pocket, where across the road, and
    /// how hard it drags a ship down toward a crawl.
    private func warpPanel(_ index: Int) -> some View {
        func live() -> TrackBlueprint.SlopePad? {
            blueprint.pads.indices.contains(index) ? blueprint.pads[index] : nil
        }
        func update(_ change: (inout TrackBlueprint.SlopePad) -> Void) {
            guard blueprint.pads.indices.contains(index) else { return }
            change(&blueprint.pads[index])
        }
        let strength = live()?.warp ?? TrackBlueprint.SlopePad.warpDefault
        let crawl = Int(((1 - (1 - TrackEngine.warpCrawl) * strength) * 100).rounded())
        return panel("Time warp \(index + 1)", close: { selectedPad = nil }, accent: Self.warpViolet) {
            slider("Slow", value: Binding(get: { live()?.warp ?? TrackBlueprint.SlopePad.warpDefault }, set: { value in update { $0.warp = (value * 20).rounded() / 20 } }), in: 0.1 ... 1, format: "%.0f%%", scale: 100)
            Text("Inside, ships bleed speed down to about \(crawl)% of top speed and their spin is soaked.")
                .foregroundStyle(.white.opacity(0.6)).font(.text(11))
            slider("Length", value: Binding(get: { live()?.length ?? 1 }, set: { value in update { $0.length = (value * 20).rounded() / 20 } }), in: 0.2 ... 4, format: "%.2f")
            slider("Width", value: Binding(get: { live()?.width ?? 1 }, set: { value in update { $0.width = (value * 20).rounded() / 20 } }), in: 0.2 ... 2, format: "%.2f")
            slider("Across", value: Binding(get: { live()?.across ?? 0 }, set: { value in update { $0.across = (value * 50).rounded() / 50 } }), in: -1 ... 1, format: "%+.2f")
            Button(role: .destructive) {
                blueprint.pads.remove(at: index)
                selectedPad = nil
            } label: {
                Label("Remove time warp", systemImage: "trash")
                    .font(.text(11, .semibold))
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.bordered)
            .tint(.red)
        }
    }

    func slider(_ label: String, value: Binding<Double>, in range: ClosedRange<Double>, format: String, scale: Double = 1) -> some View {
        HStack(spacing: 6) {
            Text(label)
                .font(.text(10, .semibold))
                .frame(width: 40, alignment: .leading)
            Slider(value: value, in: range)
                .tint(.cyan)
            Text(String(format: format, value.wrappedValue * scale))
                .font(.system(size: 10, design: .monospaced))
                .frame(width: 40, alignment: .trailing)
        }
    }

    /// ‹ Berm 2 of 5 ›: step through the painted berms in lap order, for
    /// when they are small, overlap, or are off screen.
    private var bermCycler: some View {
        let count = blueprint.berms.count
        let order = bermsInLapOrder
        let position = selectedBerm.flatMap { order.firstIndex(of: $0) }.map { $0 + 1 }
        let side = selectedBerm.flatMap { blueprint.berms.indices.contains($0) ? blueprint.berms[$0].side : nil }
        return HStack(spacing: 4) {
            cyclerButton("chevron.left", label: "Previous berm") { cycleBerm(-1) }
            Text(position.map { "Berm \($0) of \(count)" } ?? "\(count) berm\(count == 1 ? "" : "s")")
                .font(.text(12, .semibold))
                .foregroundStyle(.white)
                .frame(minWidth: 78)
            if let side {
                Text(side == .left ? "L" : "R")
                    .font(.text(10, .heavy))
                    .foregroundStyle(Self.violet)
            }
            cyclerButton("chevron.right", label: "Next berm") { cycleBerm(1) }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .background(Capsule().fill(Color.black.opacity(0.7)))
        .overlay(Capsule().stroke(Self.violet.opacity(0.45), lineWidth: 1))
    }

    private func cyclerButton(_ symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 30, height: 30)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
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
    func handlePoint(_ handle: TrackBlueprint.RailHandle) -> (rail: SIMD2<Double>, knob: SIMD2<Double>, held: Double, index: Int)? {
        guard let arc = track.arcLength(of: handle.at) else { return nil }
        let index = track.sampleIndex(atArcLength: arc)
        let rail = track.railPoint(handle.side, index: index)
        let held = handle.side == .left ? track.heldLeft[index] : track.heldRight[index]
        let outward = track.samples[index].normal * handle.side.sign
        return (rail, rail + outward * held, held, index)
    }

    func nearestHandle(to point: CGPoint, _ view: MapView) -> Int? {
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
    func nearestCentre(to point: CGPoint, _ view: MapView) -> Double? {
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
    func stretch(from start: Double, to end: Double) -> (from: Double, to: Double)? {
        let length = track.totalLength
        var ahead = (end - start).truncatingRemainder(dividingBy: length)
        if ahead < 0 { ahead += length }
        guard min(ahead, length - ahead) > 0.1 else { return nil }
        return ahead <= length / 2 ? (start, end) : (end, start)
    }

    /// How far past the berm's band, on screen, a tap or the pointer still
    /// counts as on it.
    static let bermHitPad: CGFloat = 14

    /// The painted berm under a point: anywhere on its band (from the rail
    /// in to the foot of its bowl) or within `bermHitPad` of it, on that
    /// berm's own side of the road. Where two overlap, the nearer band wins.
    func bermUnder(_ point: CGPoint, _ view: MapView) -> Int? {
        let world = view.world(point)
        let placement = track.placement(of: world)
        let index = placement.sampleIndex
        let arc = placement.progress * track.totalLength
        let pad = Double(Self.bermHitPad) / max(view.perUnit, 1e-6)
        var best: (berm: Int, distance: Double)?
        for (number, stretch) in blueprint.berms.enumerated() where covers(stretch, arc) {
            let side = stretch.side
            guard track.jumpZone(side, at: index) == .clear else { continue }
            let half = track.halfWidth(side, index: index)
            let foot = TrackEngine.bowlProfile(side: side, index: index, track: track,
                                               configuration: configuration)?.visibleFoot ?? half
            // Across the road, signed toward this berm's side.
            let across = placement.offset * side.sign
            let outer = half + pad
            let inner = foot - pad
            guard across <= outer, across >= inner else { continue }
            let distance = across > half ? across - half : max(0, foot - across)
            if distance < (best?.distance ?? .infinity) { best = (number, distance) }
        }
        return best?.berm
    }

    func hoverChanged(_ point: CGPoint?, _ view: MapView?) {
        guard tool == .berms, let view, let point else {
            if hoveredBerm != nil { hoveredBerm = nil }
            return
        }
        let hit = bermStart == nil ? bermUnder(point, view) : nil
        if hit != hoveredBerm { hoveredBerm = hit }
    }

    /// The painted berms' indices, in the order they come round the lap.
    var bermsInLapOrder: [Int] {
        blueprint.berms.indices.sorted {
            (track.arcLength(of: blueprint.berms[$0].from) ?? 0) < (track.arcLength(of: blueprint.berms[$1].from) ?? 0)
        }
    }

    /// Picks the next (+1) or previous (-1) berm round the lap.
    func cycleBerm(_ step: Int) {
        let count = blueprint.berms.count
        guard count > 0 else { return }
        let order = bermsInLapOrder
        let next: Int
        if let current = selectedBerm, let at = order.firstIndex(of: current) {
            next = order[(at + step + count) % count]
        } else {
            next = step >= 0 ? order[0] : order[count - 1]
        }
        selectedBerm = next
        bermStart = nil
        FeedbackCenter.shared.tap()
    }

    func nearestRail(to point: CGPoint, _ view: MapView) -> BermMark? {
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

    /// Do the coasting runs off the UI thread, once per solved geometry,
    /// race tuning and speed. Cancel obsolete runs as the user edits.
    func traceJumps(_ request: JumpPreviewRequest) async {
        guard !track.rhythmPockets.isEmpty || !track.rideCutouts.isEmpty else {
            jumpPreview = nil
            return
        }
        try? await Task.sleep(for: .milliseconds(70))
        guard !Task.isCancelled else { return }
        let job = Task.detached(priority: .userInitiated) { [track] in
            var result = JumpPreview(request: request)
            for rhythm in track.blueprint.rhythms.indices {
                let pins = track.rhythmPocketsInLapOrder(rhythm)
                let aims = track.blueprint.rhythms[rhythm].throwAims
                for (link, pair) in zip(pins, pins.dropFirst()).enumerated() {
                    if Task.isCancelled { return result }
                    let (from, to) = pair
                    let flight = TrackEngine.tossFlight(on: track, from: from, to: to,
                                                        configuration: request.configuration, speed: request.speed)
                    let aim = aims.flatMap { $0.indices.contains(link) ? $0[link] : nil }
                    guard let shown = flight ?? TrackEngine.aimHandle(on: track, from: from, to: to, aim: aim) else { continue }
                    let lip = track.placement(of: shown.launch, near: from.sampleIndex).sampleIndex
                    result.mapped.append(MappedThrowFlight(rhythm: rhythm, link: link, launchSample: lip, flight: shown))
                }
            }
            result.rides = TrackEngine.rideTossFlights(on: track, configuration: request.configuration, speed: request.speed)
            return result
        }
        let result = await withTaskCancellationHandler { await job.value } onCancel: { job.cancel() }
        if !Task.isCancelled { jumpPreview = result }
    }

    func mappedTossFlights() -> [MappedThrowFlight] {
        jumpPreview?.request == jumpRequest ? jumpPreview?.mapped ?? [] : []
    }

    func rideTossFlights() -> [TrackEngine.TossFlight] {
        jumpPreview?.request == jumpRequest ? jumpPreview?.rides ?? [] : []
    }

    func mappedTossFlightsForDraw() -> [MappedThrowFlight] {
        var mapped = mappedTossFlights()
        if let live = throwAimDragLive {
            mapped.removeAll { $0.rhythm == live.rhythm && $0.link == live.link }
            mapped.append(MappedThrowFlight(rhythm: live.rhythm, link: live.link, launchSample: live.launchSample, flight: live.flight))
        }
        return mapped
    }

    func rhythmThrowPins(_ rhythm: Int) -> [TrackGeometry.RhythmPocket] {
        track.rhythmPocketsInLapOrder(rhythm)
    }

    /// Finger pose → quantized aim (cheap each pan tick).
    func throwAimFromFinger(
        finger: CGPoint,
        view: MapView,
        launchWorld: SIMD2<Double>,
        sampleIndex: Int,
        baseStrength: Double,
        baseSpan: CGFloat?
    ) -> TrackBlueprint.ThrowAim {
        let launchScreen = view.screen(launchWorld)
        let sample = track.samples[sampleIndex]
        let ahead = view.screen(sample.point + sample.tangent * 0.08)
        let behind = view.screen(sample.point - sample.tangent * 0.08)
        let road = atan2(Double(ahead.y - behind.y), Double(ahead.x - behind.x))
        let heading = TrackBlueprint.ThrowAim.heading(
            roadAngle: road,
            fingerAngle: atan2(Double(finger.y - launchScreen.y), Double(finger.x - launchScreen.x))
        )
        let span = hypot(finger.x - launchScreen.x, finger.y - launchScreen.y)
        // Turning is the main move: power only changes once the knob is
        // pulled clearly in or out, and then the knob follows the finger.
        var strength = baseStrength
        if let baseSpan, abs(span - baseSpan) > max(14, baseSpan * 0.18) {
            strength = TrackBlueprint.ThrowAim.strength(arrowLength: Double(span) / max(1, view.perUnit))
        }
        return TrackBlueprint.Rhythm.quantized(TrackBlueprint.ThrowAim(heading: heading, strength: strength))
    }

    func beginThrowAimDrag(rhythm: Int, link: Int, view: MapView) {
        let strength = blueprint.rhythms[rhythm].throwAims?[link].strength ?? 0.35
        throwAimDragStrength = strength
        if let mapped = mappedTossFlightsForDraw().first(where: { $0.rhythm == rhythm && $0.link == link }) {
            let toss = mapped.flight.toss
            let tip = view.screen(mapped.flight.launch + mapped.flight.heading * Self.arrowLength(toss.strength))
            let from = view.screen(mapped.flight.launch)
            throwAimDragStartSpan = hypot(tip.x - from.x, tip.y - from.y)
        } else {
            throwAimDragStartSpan = CGFloat(Self.arrowLength(strength)) * view.perUnit
        }
    }

    /// Live aim while dragging: overlay only — no blueprint or geometry solve.
    func applyThrowAimDrag(rhythm: Int, link: Int, finger: CGPoint, view: MapView, launchWorld: SIMD2<Double>, sampleIndex: Int) {
        let now = CACurrentMediaTime()
        guard now - throwAimDragLastFrame >= 1.0 / 60.0 else { return }
        throwAimDragLastFrame = now
        guard blueprint.rhythms.indices.contains(rhythm) else { return }
        let slot = blueprint.rhythms[rhythm]
        guard let aims = slot.throwAims, aims.indices.contains(link) else { return }
        let pockets = rhythmThrowPins(rhythm)
        guard link + 1 < pockets.count else { return }
        let fromPin = pockets[link]
        let toPin = pockets[link + 1]
        let raw = throwAimFromFinger(
            finger: finger,
            view: view,
            launchWorld: launchWorld,
            sampleIndex: sampleIndex,
            baseStrength: throwAimDragStrength ?? aims[link].strength,
            baseSpan: throwAimDragStartSpan
        )
        // Show only the editable handle until the new shape has been solved.
        guard var flight = TrackEngine.aimHandle(on: track, from: fromPin, to: toPin, aim: raw) else { return }
        flight.launch = launchWorld
        flight.heading = TrackEngine.throwAimDirection(raw, tangent: track.samples[sampleIndex].tangent,
                                                       normal: track.samples[sampleIndex].normal)
        throwAimDragDraft = raw
        throwAimDragLive = ThrowAimDragLive(rhythm: rhythm, link: link, launchSample: sampleIndex, flight: flight)
    }

    /// Writes a dragged aim to the blueprint without clamp/snap (mid-drag).
    func commitThrowAimDraft(rhythm: Int, link: Int, aim: TrackBlueprint.ThrowAim) {
        guard blueprint.rhythms.indices.contains(rhythm) else { return }
        var slot = blueprint.rhythms[rhythm]
        guard var aims = slot.throwAims, aims.indices.contains(link) else { return }
        aims[link] = aim
        slot.throwAims = aims
        slot.syncPocketGeometryFromAims()
        blueprint.rhythms[rhythm] = slot
    }

    /// The finger's aim, kept as aimed. The landing solve used to run here
    /// and drag the arrow off the lip after the finger lifted.
    func finalizeThrowAimDrag(rhythm: Int, link: Int) {
        defer {
            throwAimDragLive = nil
            throwAimDragDraft = nil
            throwAimDragStrength = nil
            throwAimDragStartSpan = nil
        }
        guard blueprint.rhythms.indices.contains(rhythm) else { return }
        let slot = blueprint.rhythms[rhythm]
        guard let aims = slot.throwAims, aims.indices.contains(link) else { return }
        let pockets = rhythmThrowPins(rhythm)
        guard link + 1 < pockets.count else { return }
        let draft = throwAimDragDraft ?? aims[link]
        commitThrowAimDraft(rhythm: rhythm, link: link, aim: TrackBlueprint.Rhythm.quantized(draft))
    }

    /// The rhythm whose flown toss passes nearest the point.
    func nearestRhythm(to point: CGPoint, _ view: MapView) -> Int? {
        var best: (rhythm: Int, distance: CGFloat)?
        for mapped in mappedTossFlightsForDraw() {
            let distance = Self.distance(point, to: mapped.flight.path, view: view)
            if distance < Self.reach * 1.25, distance < (best?.distance ?? .infinity) {
                best = (mapped.rhythm, distance)
            }
        }
        return best?.rhythm
    }

    static func distance(_ point: CGPoint, to path: [SIMD2<Double>], view: MapView) -> CGFloat {
        guard path.count > 1 else { return .infinity }
        var best = CGFloat.infinity
        var previous = view.screen(path[0])
        for sample in path.dropFirst() {
            let here = view.screen(sample)
            best = min(best, point.distanceToSegment(previous, here))
            previous = here
        }
        return best
    }

    /// Where an island's middle sits on the map.
    func islandCentre(_ block: TrackGeometry.Block) -> SIMD2<Double> {
        let sample = track.samples[block.sampleIndex]
        return sample.point + sample.normal * block.offset
    }

    /// How far off an island's edge a tap still picks it, in points. Small,
    /// so a tap just beside one sets a new island next to it.
    static let islandTapSlop = 6.0

    /// The island under the point, or nearest it within reach.
    func nearestIsland(to point: CGPoint, _ view: MapView, within slop: Double = Double(Self.reach) / 2) -> Int? {
        let world = view.world(point)
        var best: (island: Int, distance: Double)?
        for block in track.blocks {
            let edge = (simd_distance(block.closest(to: world), world) - block.radius) * view.perUnit
            if edge < slop, edge < (best?.distance ?? .infinity) {
                best = (block.island, edge)
            }
        }
        for index in blueprint.islands.indices where blueprint.islands[index].isSpine {
            guard let poly = track.centreSpinePolyline(islandIndex: index), poly.points.count >= 2 else { continue }
            let edge = polylineEdgeDistance(world: world, points: poly.points, halfWidth: poly.grindHalf) * view.perUnit
            if edge < slop, edge < (best?.distance ?? .infinity) {
                best = (index, edge)
            }
        }
        return best?.island
    }

    private func polylineEdgeDistance(world: SIMD2<Double>, points: [SIMD2<Double>], halfWidth: Double) -> Double {
        guard points.count >= 2 else {
            return points.isEmpty ? .infinity : simd_distance(world, points[0]) - halfWidth
        }
        var best = Double.greatestFiniteMagnitude
        for index in 0 ..< points.count - 1 {
            let start = points[index]
            let edge = points[index + 1] - start
            let lengthSquared = simd_length_squared(edge)
            var t = 0.0
            if lengthSquared > 1e-12 {
                t = min(1, max(0, simd_dot(world - start, edge) / lengthSquared))
            }
            let closest = start + edge * t
            best = min(best, simd_distance(world, closest) - halfWidth)
        }
        return best
    }

    /// The end of a painted berm nearest the point: which berm, and
    /// whether it is the end it runs from.
    func nearestBermEnd(to point: CGPoint, _ view: MapView) -> (berm: Int, from: Bool, at: SIMD2<Double>)? {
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
    func roadPlacement(_ point: CGPoint, _ view: MapView) -> TrackGeometry.Placement? {
        let placement = track.placement(of: view.world(point))
        let index = placement.sampleIndex
        guard placement.offset <= track.halfWidth(.left, index: index),
              -placement.offset <= track.halfWidth(.right, index: index) else { return nil }
        return placement
    }

    func deleteInsideLine(_ index: Int) {
        guard blueprint.insideLines.indices.contains(index) else { return }
        blueprint.insideLines.remove(at: index)
        insideLineIndex = min(index, max(0, blueprint.insideLines.count - 1))
        rideFocus = nil
        insideStart = nil
        notice = "Inside line removed · Undo puts it back"
        FeedbackCenter.shared.controlPressed()
    }

    /// How wide a drawn inside line's rut grabs (Ian, 2026-12-20: "I
    /// would like to be able to control how wide"). 100% is stock.
    private func insideLineWidth(_ active: Int) -> some View {
        let range = TrackBlueprint.InsideLine.widthRange
        let current = blueprint.insideLines.indices.contains(active) ? blueprint.insideLines[active].width ?? 1 : 1
        return HStack(spacing: 4) {
            Text("Width").foregroundStyle(.white.opacity(0.8))
            Slider(value: Binding(get: {
                blueprint.insideLines.indices.contains(active) ? blueprint.insideLines[active].width ?? 1 : 1
            }, set: { value in
                guard blueprint.insideLines.indices.contains(active) else { return }
                let snapped = (value * 20).rounded() / 20
                blueprint.insideLines[active].width = abs(snapped - 1) < 0.001 ? nil : snapped
            }), in: range)
            .frame(width: 110)
            .tint(Self.insideBlue)
            Text(String(format: "%.0f%%", 100 * current))
                .monospacedDigit()
                .foregroundStyle(.white.opacity(0.8))
                .frame(width: 40, alignment: .trailing)
        }
    }

    private func insideLineBar(_ active: Int) -> some View {
        let count = blueprint.insideLines.count
        return HStack(spacing: 6) {
            if count > 1 {
                Button {
                    insideLineIndex = (active + 1) % count
                    rideFocus = nil
                    insideStart = nil
                } label: {
                    Label("Line \(active + 1)/\(count)", systemImage: "arrow.right.circle")
                }
            }
            Button(role: .destructive) { deleteInsideLine(active) } label: {
                Label("Delete line", systemImage: "trash")
            }
            .keyboardShortcut(.delete, modifiers: [])
            insideLineWidth(active)
            if let focus = rideFocus, let line = rideLine, line.points.count > 2, line.points.indices.contains(focus) {
                Button("Delete point") { deleteRideAnchor(focus) }
            }
        }
        .font(.text(12, .bold))
        .buttonStyle(.bordered)
        .padding(6)
        .background(.black.opacity(0.8), in: RoundedRectangle(cornerRadius: 10))
    }

    /// The drawn line with a point nearest the tap.
    func nearestLine(to point: CGPoint, _ view: MapView) -> Int? {
        var best: (line: Int, distance: CGFloat)?
        for (number, line) in blueprint.insideLines.enumerated() {
            for spot in line.points {
                guard let arc = track.arcLength(of: spot.at) else { continue }
                let index = track.sampleIndex(atArcLength: arc)
                let at = track.samples[index].point + track.samples[index].normal * track.insideLineOffset(across: spot.across, at: index)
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
    func slopeUnder(_ point: CGPoint, _ view: MapView) -> Int? {
        guard let placement = roadPlacement(point, view) else { return nil }
        let arc = placement.progress * track.totalLength
        return blueprint.slopes.indices.last { covers(blueprint.slopes[$0], arc) }
    }

    /// Two arc lengths apart the short way round the lap.
    func lapGap(_ a: Double, _ b: Double) -> Double {
        let length = track.totalLength
        var gap = (a - b).truncatingRemainder(dividingBy: length)
        if gap < 0 { gap += length }
        return min(gap, length - gap)
    }

    // MARK: - Scenery

    /// The sky as it will race: the painted one, or the one the track
    /// picks for itself until the first edit copies it in to be painted.
    var scenery: Scenery { blueprint.scenery ?? track.autoScenery }

    func editScenery(_ change: (inout Scenery) -> Void) {
        var sky = scenery
        change(&sky)
        blueprint.scenery = sky
    }

    func nearestLandmark(to point: CGPoint, _ view: MapView) -> Int? {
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
            .font(.display(11))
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
                    .font(.text(11, .semibold))
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.bordered)
            .tint(.red)
        }
    }
}

/// A dial for which way a gravity slope pulls. The grey tick is the way the
/// road runs on screen and the green arrow the pull, turned with the map;
/// drag anywhere on it to point the arrow. Snaps to 15°.
struct SlopeDial: View {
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

private struct SelectionResetModifier: ViewModifier {
    let handles, berms, rhythms, supercross, islands, slopes, pads, landmarks: Int
    let onHandlesDrop, onBermsDrop, onRhythmsDrop, onSupercrossDrop: () -> Void
    let onIslandsDrop, onSlopesDrop, onPadsDrop, onLandmarksDrop: () -> Void

    func body(content: Content) -> some View {
        content
            .onChange(of: handles) { old, new in if new < old { onHandlesDrop() } }
            .onChange(of: berms) { old, new in if new < old { onBermsDrop() } }
            .onChange(of: rhythms) { old, new in if new < old { onRhythmsDrop() } }
            .onChange(of: supercross) { old, new in if new < old { onSupercrossDrop() } }
            .onChange(of: islands) { old, new in if new < old { onIslandsDrop() } }
            .onChange(of: slopes) { old, new in if new < old { onSlopesDrop() } }
            .onChange(of: pads) { old, new in if new < old { onPadsDrop() } }
            .onChange(of: landmarks) { old, new in if new < old { onLandmarksDrop() } }
    }
}
