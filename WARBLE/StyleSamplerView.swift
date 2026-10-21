import SpriteKit
import SwiftUI
import WARBLECore

/// The Style Sampler: a loop with one of every feature, raced by bots in
/// the real `TrackScene`, beside a panel that picks how each feature is
/// painted. Picks are the pilot's own look (`FeatureLookStore`) and show in
/// every race after; the sky row only previews skies here -- a track's sky
/// is set in the builder's Scenery tool.
struct StyleSamplerView: View {
    let close: () -> Void

    @State private var store = FeatureLookStore.shared
    @State private var engine: TrackEngine
    @State private var scene: TrackScene
    @State private var sky: Scenery.Theme?
    @State private var lastDrag: CGSize = .zero
    @State private var lastPinch: CGFloat = 1
    @State private var watched = 0
    @State private var overview = false
    private let configuration: TrackConfiguration
    private let shipScale: Double

    init(tuning: TrackTuningStore, close: @escaping () -> Void) {
        self.close = close
        let snapshot = tuning.snapshot
        configuration = snapshot.configuration
        shipScale = snapshot.shipScale
        let engine = Self.engine(track: TrackCatalog.samplerTrack, configuration: snapshot.configuration)
        _engine = State(initialValue: engine)
        let scene = TrackScene(
            track: TrackCatalog.samplerTrack,
            configuration: snapshot.configuration,
            fieldSize: engine.state.cars.count,
            shipScale: snapshot.shipScale
        )
        scene.snapshot = engine.state
        scene.spectating = true
        _scene = State(initialValue: scene)
    }

    private static func engine(track: TrackGeometry, configuration: TrackConfiguration) -> TrackEngine {
        TrackEngine(track: track, configuration: configuration, laps: 999, pilots: 0)
    }

    var body: some View {
        HStack(spacing: 0) {
            ZStack(alignment: .topLeading) {
                SpriteView(scene: scene, options: [.ignoresSiblingOrder])
                    .ignoresSafeArea()
                    .accessibilityHidden(true)
                surface
                HStack(spacing: 8) {
                    pill("Close", systemImage: "xmark", action: close)
                    pill(overview ? "Follow" : "Whole Lap", systemImage: overview ? "scope" : "map") {
                        scene.toggleOverview()
                        overview = scene.isOverview
                        if !overview { scene.watch(car: watched) }
                    }
                    pill("Next Ship", systemImage: "arrow.right.circle") {
                        watched = (watched + 1) % max(1, engine.state.cars.count)
                        scene.watch(car: watched)
                        overview = scene.isOverview
                    }
                }
                .padding(12)
            }
            panel
                .frame(width: 300)
        }
        .background(Color.black)
        .task { await run() }
        .onChange(of: store.look) { scene.restyle() }
        .onChange(of: sky) { reskin() }
    }

    /// Steps the bots at the engine's own rate, a frame's worth at a time.
    private func run() async {
        let step = configuration.stepDuration
        var owed = 0.0
        var last = Date()
        while !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(16))
            let now = Date()
            owed = min(owed + now.timeIntervalSince(last), 0.1)
            last = now
            var events: [TrackEvent] = []
            while owed >= step {
                engine.step(inputs: [:])
                events += engine.lastEvents
                owed -= step
            }
            scene.snapshot = engine.state
            if !events.isEmpty { scene.present(events) }
        }
    }

    /// A previewed sky: the same loop under it, raced from the grid again.
    private func reskin() {
        var blueprint = TrackCatalog.samplerBlueprint
        if let sky { blueprint.scenery = Scenery(theme: sky) }
        let track = TrackGeometry(blueprint: blueprint)
        engine = Self.engine(track: track, configuration: configuration)
        scene.reset(track: track, configuration: configuration, state: engine.state, shipScale: shipScale)
        scene.spectating = true
        overview = false
    }

    /// Drag to look round the lap, pinch to zoom.
    private var surface: some View {
        Color.clear
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 6)
                    .onChanged { drag in
                        let move = CGSize(width: drag.translation.width - lastDrag.width, height: drag.translation.height - lastDrag.height)
                        lastDrag = drag.translation
                        scene.look(by: move)
                    }
                    .onEnded { _ in lastDrag = .zero }
                    .simultaneously(with: MagnifyGesture()
                        .onChanged { pinch in
                            scene.zoomView(by: pinch.magnification / lastPinch)
                            lastPinch = pinch.magnification
                        }
                        .onEnded { _ in lastPinch = 1 })
            )
            .accessibilityHidden(true)
    }

    private var panel: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("STYLE SAMPLER")
                    .font(.system(size: 13, weight: .heavy, design: .rounded))
                    .foregroundStyle(.white)
                section("Presets") {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(FeatureLook.Preset.allCases) { preset in
                                Button { store.look = preset.look } label: {
                                    tag(preset.title, on: store.look == preset.look)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
                section("Slope Marks") {
                    Picker("Slope Marks", selection: $store.look.slopeMarks) {
                        ForEach(FeatureLook.SlopeMarks.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                }
                Toggle("Ground Grid", isOn: $store.look.grid)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white)
                    .tint(.cyan)
                ForEach(FeatureLook.Feature.allCases) { feature in
                    section(feature.title) { swatches(for: feature) }
                }
                section("Sky (preview)") {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            Button { sky = nil } label: { tag("Track's", on: sky == nil) }
                                .buttonStyle(.plain)
                            ForEach(Scenery.Theme.allCases) { theme in
                                Button { sky = theme } label: { tag(theme.title, on: sky == theme) }
                                    .buttonStyle(.plain)
                            }
                        }
                    }
                }
                Text("Your look shows in every race. Skies are set per track in the builder's Scenery tool.")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.white.opacity(0.5))
            }
            .padding(14)
        }
        .background(Color(red: 0.03, green: 0.035, blue: 0.07))
    }

    /// Stock first, then every swatch; the pick is ringed.
    private func swatches(for feature: FeatureLook.Feature) -> some View {
        let pick = store.look.colours[feature]
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                Button { store.look.colours[feature] = nil } label: {
                    dot(Color(uiColor: feature.stock), on: pick == nil, label: "S")
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(feature.title) stock colour")
                ForEach(FeatureLook.Swatch.allCases) { swatch in
                    Button { store.look.colours[feature] = swatch } label: {
                        dot(Color(uiColor: feature.tone(swatch)), on: pick == swatch, label: nil)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(feature.title) \(swatch.rawValue)")
                }
            }
            .padding(.vertical, 2)
        }
    }

    private func dot(_ color: Color, on: Bool, label: String?) -> some View {
        Circle()
            .fill(color)
            .frame(width: 30, height: 30)
            .overlay {
                if let label {
                    Text(label).font(.system(size: 11, weight: .heavy)).foregroundStyle(.white.opacity(0.8))
                }
            }
            .overlay(Circle().stroke(Color.white, lineWidth: on ? 2.5 : 0).padding(-3))
            .padding(3)
            .contentShape(Circle())
    }

    private func tag(_ title: String, on: Bool) -> some View {
        Text(title)
            .font(.system(size: 11, weight: .semibold, design: .rounded))
            .foregroundStyle(on ? .black : .white)
            .padding(.horizontal, 10)
            .frame(height: 30)
            .background(Capsule().fill(on ? Color.white : Color.white.opacity(0.1)))
            .contentShape(Capsule())
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title.uppercased())
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(.white.opacity(0.6))
            content()
        }
    }

    private func pill(_ title: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .frame(height: 34)
                .background(Capsule().fill(Color.black.opacity(0.7)))
                .overlay(Capsule().stroke(Color.white.opacity(0.2), lineWidth: 1))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}
