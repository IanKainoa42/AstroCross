import SceneKit
import SwiftUI
import WARBLECore
import simd

/// The Hull Workbench (Ian 2026-12-25: "put together the parts and pieces for
/// the hulls"): the raced 3D hull on a turntable, with every part unlocked
/// and free to size, move and turn. A design tool, not the players' shop.
/// Looks only. Edits save as they are made; the equipped build is on the
/// pilot's own ship in the 3D race view.
struct HullWorkbenchView: View {
    let close: () -> Void

    @State private var store = HullBuildStore.shared
    @State private var build: HullBuild
    @State private var mount = HullMount.wings
    @State private var past: [HullBuild] = []
    @State private var future: [HullBuild] = []
    @State private var paint: Int
    @State private var burning = false
    @State private var note: String?
    @State private var confirmDelete = false
    @AppStorage("warble.view3D") private var view3D = false

    init(close: @escaping () -> Void) {
        self.close = close
        let store = HullBuildStore.shared
        _build = State(initialValue: store.equipped ?? store.builds.last
            ?? HullBuild(name: "Build 1", hull: PilotProfileStore.shared.selectedHull))
        let saved = UserDefaults.standard.integer(forKey: "playerShipColor")
        _paint = State(initialValue: ShipPalette.rgb.indices.contains(saved) ? saved : 0)
    }

    private var part: HullPart { build.part(on: mount) }
    private var isEquipped: Bool { store.equippedID == build.id }

    var body: some View {
        HStack(spacing: 0) {
            ZStack(alignment: .topLeading) {
                HullTurntable(build: build, paint: paint, burning: burning, mount: $mount)
                    .ignoresSafeArea()
                    .accessibilityIdentifier("hull-turntable")
                HStack(spacing: 8) {
                    icon("xmark", "Close", id: "workbench-close") { close() }
                    icon("arrow.uturn.backward", "Undo", id: "workbench-undo", enabled: !past.isEmpty) { step(from: &past, to: &future) }
                        .keyboardShortcut("z", modifiers: .command)
                    icon("arrow.uturn.forward", "Redo", id: "workbench-redo", enabled: !future.isEmpty) { step(from: &future, to: &past) }
                        .keyboardShortcut("z", modifiers: [.command, .shift])
                    icon(burning ? "flame.fill" : "flame", "Engines", id: "workbench-flame") { burning.toggle() }
                }
                .padding(12)
                if let note {
                    Button { self.note = nil } label: {
                        Label(note, systemImage: "info.circle.fill")
                            .font(.caption).padding(10)
                            .background(.black.opacity(0.7), in: RoundedRectangle(cornerRadius: 10))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    .padding(12)
                    .accessibilityIdentifier("workbench-note")
                }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    buildSection
                    hullSection
                    partSection
                    if part.isBare {
                        Text("Nothing is bolted on here. Pick a part to size and move it.")
                            .font(.caption).foregroundStyle(.white.opacity(0.6))
                    } else {
                        fitSection
                    }
                }
                .padding(14)
            }
            .frame(width: 320)
            .background(.white.opacity(0.05))
        }
        .background(Color(red: 0.024, green: 0.027, blue: 0.047).ignoresSafeArea())
        .foregroundStyle(.white)
        .tint(.cyan)
        .preferredColorScheme(.dark)
        .onChange(of: build.hull) { if isEquipped { note = flyThis() } }
        .onChange(of: paint) { if isEquipped { flyThis() } }
        .confirmationDialog("Delete \"\(build.name)\"?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) { deleteBuild() }
        } message: {
            Text("This build is removed from this device. It can't be undone.")
        }
    }

    // MARK: Builds

    private var buildSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                TextField("Build name", text: Binding(get: { build.name }, set: { build.name = $0; store.save(build) }))
                    .textFieldStyle(.roundedBorder)
                    .accessibilityIdentifier("workbench-name")
                Menu {
                    ForEach(store.builds) { saved in
                        Button { open(saved) } label: {
                            Label(saved.name.isEmpty ? "Untitled" : saved.name, systemImage: saved.id == store.equippedID ? "checkmark" : "airplane")
                        }
                    }
                    Divider()
                    Button("New Build", systemImage: "plus") { startNew(HullBuild(name: nextName, hull: build.hull)) }
                    Button("Duplicate", systemImage: "plus.square.on.square") {
                        var copy = build
                        copy.id = UUID()
                        copy.name = build.name + " copy"
                        startNew(copy)
                    }
                    Button("Delete", systemImage: "trash", role: .destructive) { confirmDelete = true }
                } label: {
                    Image(systemName: "folder.fill").frame(width: 44, height: 40).contentShape(Rectangle())
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .accessibilityLabel("Builds")
                .accessibilityIdentifier("workbench-builds")
            }
            Button { toggleEquip() } label: {
                Label(isEquipped ? "ON YOUR SHIP" : "PUT ON MY SHIP", systemImage: isEquipped ? "checkmark.circle.fill" : "arrow.up.circle.fill")
                    .font(.caption.weight(.black))
                    .frame(maxWidth: .infinity, minHeight: 36)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderedProminent)
            .tint(isEquipped ? .green : .cyan)
            .foregroundStyle(.black)
            .accessibilityIdentifier("workbench-equip")
        }
    }

    private var nextName: String {
        let names = Set(store.builds.map(\.name) + [build.name])
        return (1...).lazy.map { "Build \($0)" }.first { !names.contains($0) } ?? "Build"
    }

    private func open(_ saved: HullBuild) {
        build = saved
        past = []
        future = []
    }

    private func startNew(_ new: HullBuild) {
        store.save(build)
        store.save(new)
        open(new)
    }

    private func deleteBuild() {
        store.delete(build.id)
        open(store.builds.last ?? HullBuild(name: "Build 1", hull: build.hull))
    }

    private func toggleEquip() {
        if isEquipped {
            store.equip(nil)
            note = "Your ship is back to stock parts."
            return
        }
        store.save(build)
        store.equip(build.id)
        var words = "On your ship. Only you see it, in the 3D race view."
        if !view3D {
            view3D = true
            words += " 3D View is now on (Player Settings)."
        }
        if let locked = flyThis() { words += " " + locked }
        note = words
    }

    /// The equipped build's hull and paint are what the pilot races. Says so
    /// when the hull is one they do not own.
    @discardableResult
    private func flyThis() -> String? {
        UserDefaults.standard.set(paint, forKey: "playerShipColor")
        guard HullEntitlements.shared.isUnlocked(build.hull) else {
            return "\(build.hull.spec.name) is locked, so the parts go on the hull you fly now."
        }
        PilotProfileStore.shared.selectedHull = build.hull
        return nil
    }

    // MARK: Hull and parts

    /// One row, so the parts and their sliders stay on a phone's screen.
    private var hullSection: some View {
        HStack(spacing: 2) {
            Menu {
                ForEach(Hull.allCases) { hull in
                    Button { edit { $0.hull = hull } } label: {
                        Label(hull.spec.name, systemImage: hull == build.hull ? "checkmark" : "airplane")
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Text(build.hull.spec.name).lineLimit(1).minimumScaleFactor(0.7)
                    Image(systemName: "chevron.up.chevron.down").font(.system(size: 9, weight: .bold))
                }
                .font(.caption.weight(.bold))
                .frame(width: 96, height: 36)
                .background(.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
                .contentShape(Rectangle())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .accessibilityLabel("Hull, \(build.hull.spec.name)")
            .accessibilityIdentifier("workbench-hull")
            ForEach(ShipPalette.rgb.indices, id: \.self) { index in
                let c = ShipPalette.rgb[index]
                Button { paint = index } label: {
                    Circle().fill(Color(red: c.red, green: c.green, blue: c.blue))
                        .frame(width: 20, height: 20)
                        .overlay(Circle().stroke(.white, lineWidth: paint == index ? 3 : 0))
                        .frame(maxWidth: .infinity, minHeight: 36)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(ShipPalette.names[index])
            }
        }
    }

    private var partSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            title("MOUNT")
            chips(HullMount.allCases, name: { $0.rawValue.capitalized }, isOn: { $0 == mount }, id: { "workbench-mount-\($0.rawValue)" }) { mount = $0 }
            title("PART")
            chips(HullPartCatalog.parts(for: mount), name: \.name, isOn: { $0 == part }, id: { "workbench-\($0.id)" }) { chosen in
                edit { $0[mount].part = chosen.id }
            }
        }
    }

    private var fitSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                title("FIT")
                Spacer()
                Button("Reset") { edit { $0[mount] = PartFit(part: part.id) } }
                    .font(.caption.weight(.bold))
                    .disabled(build[mount] == PartFit(part: part.id))
                    .opacity(build[mount] == PartFit(part: part.id) ? 0.35 : 1)
                    .accessibilityIdentifier("workbench-reset")
            }
            if mount.isPaired {
                Picker("Sides", selection: Binding(get: { build[mount].sides }, set: { sides in edit { $0[mount].sides = sides } })) {
                    Text("Mirrored").tag(PartFit.Sides.both)
                    Text("Left").tag(PartFit.Sides.left)
                    Text("Right").tag(PartFit.Sides.right)
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("workbench-sides")
            }
            slider("Size", \.size, PartFit.sizes) { "\(Int(($0 * 100).rounded()))%" }
            slider(mount.isPaired ? "In / out" : "Left / right", \.out, PartFit.outs, reading: distance)
            slider("Back / forward", \.along, PartFit.alongs, reading: distance)
            slider("Down / up", \.up, PartFit.ups, reading: distance)
            slider("Swing", \.turn, PartFit.angles) { "\(Int($0.rounded()))°" }
            slider("Tilt", \.tilt, PartFit.angles) { "\(Int($0.rounded()))°" }
        }
    }

    private func distance(_ value: Double) -> String { String(format: "%+.1f", value) }

    private func slider(_ name: String, _ key: WritableKeyPath<PartFit, Double>, _ range: ClosedRange<Double>, reading: @escaping (Double) -> String) -> some View {
        VStack(spacing: 0) {
            HStack {
                Text(name)
                Spacer()
                Text(reading(build[mount][keyPath: key])).monospacedDigit().foregroundStyle(.white.opacity(0.7))
            }
            .font(.caption)
            Slider(value: Binding(get: { build[mount][keyPath: key] }, set: { build[mount][keyPath: key] = $0 }), in: range) { editing in
                // One drag is one undo step, saved as the finger lifts.
                if editing { remember() } else { store.save(build) }
            }
            .accessibilityLabel(name)
        }
    }

    // MARK: Undo

    private func remember() {
        past.append(build)
        if past.count > 100 { past.removeFirst() }
        future = []
    }

    private func edit(_ change: (inout HullBuild) -> Void) {
        var next = build
        change(&next)
        guard next != build else { return }
        remember()
        build = next
        store.save(build)
    }

    private func step(from: inout [HullBuild], to: inout [HullBuild]) {
        guard var other = from.popLast() else { return }
        to.append(build)
        // Renaming is not an undo step, so the name stays as typed.
        other.name = build.name
        build = other
        store.save(build)
    }

    // MARK: Pieces of the panel

    private func title(_ text: String) -> some View {
        Text(text).font(.caption2.monospaced().weight(.black)).tracking(2).foregroundStyle(.white.opacity(0.55))
    }

    private func icon(_ symbol: String, _ label: String, id: String, enabled: Bool = true, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 15, weight: .bold))
                .frame(width: 44, height: 44)
                .background(.white.opacity(0.12), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .opacity(enabled ? 1 : 0.35)
        .disabled(!enabled)
        .accessibilityLabel(label)
        .accessibilityIdentifier(id)
    }

    private func chips<Item: Identifiable>(
        _ items: [Item], name: @escaping (Item) -> String, isOn: @escaping (Item) -> Bool,
        id: @escaping (Item) -> String, pick: @escaping (Item) -> Void
    ) -> some View {
        // Four to a row and never lazy: a lazy grid swapped while it was
        // scrolled off came back blank.
        VStack(spacing: 6) {
            ForEach(Array(stride(from: 0, to: items.count, by: 4)), id: \.self) { row in
                HStack(spacing: 6) {
                    ForEach(items[row ..< min(row + 4, items.count)]) { item in
                        Button { pick(item) } label: {
                            Text(name(item))
                                .font(.caption.weight(.bold)).lineLimit(1).minimumScaleFactor(0.6)
                                .padding(.horizontal, 4)
                                .frame(maxWidth: .infinity, minHeight: 36)
                                .background(isOn(item) ? Color.cyan : .white.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
                                .foregroundStyle(isOn(item) ? .black : .white)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(isOn(item) ? .isSelected : [])
                        .accessibilityIdentifier(id(item))
                    }
                    ForEach(0 ..< max(0, row + 4 - items.count), id: \.self) { _ in
                        Color.clear.frame(maxWidth: .infinity, maxHeight: 1)
                    }
                }
            }
        }
    }
}

// MARK: - The turntable

/// The hull, turned by dragging and brought closer by pinching or scrolling.
/// A dot marks each mount; tapping one, or the part itself, picks it.
private struct HullTurntable: UIViewRepresentable {
    let build: HullBuild
    let paint: Int
    let burning: Bool
    @Binding var mount: HullMount

    func makeCoordinator() -> Stand { Stand() }

    func makeUIView(context: Context) -> SCNView {
        let view = SCNView(), stand = context.coordinator
        view.scene = stand.scene
        view.pointOfView = stand.camera
        view.antialiasingMode = .multisampling4X
        view.backgroundColor = .clear
        let drag = UIPanGestureRecognizer(target: stand, action: #selector(Stand.drag))
        let scroll = UIPanGestureRecognizer(target: stand, action: #selector(Stand.scroll))
        scroll.allowedScrollTypesMask = .all
        scroll.allowedTouchTypes = []
        view.addGestureRecognizer(drag)
        view.addGestureRecognizer(scroll)
        view.addGestureRecognizer(UIPinchGestureRecognizer(target: stand, action: #selector(Stand.pinch)))
        view.addGestureRecognizer(UITapGestureRecognizer(target: stand, action: #selector(Stand.tap)))
        return view
    }

    func updateUIView(_ view: SCNView, context: Context) {
        context.coordinator.pick = { mount = $0 }
        context.coordinator.show(build, paint: paint, burning: burning, mount: mount)
    }

    @MainActor
    final class Stand: NSObject {
        let scene = SCNScene()
        let camera = SCNNode()
        var pick: (HullMount) -> Void = { _ in }

        private let ship = SCNNode()
        private var frame = SCNNode(), flame = SCNNode(), light = SCNNode()
        private var mounts: [HullMount: SCNNode] = [:]
        private var dots: [HullMount: [SCNNode]] = [:]
        private var shown: (build: HullBuild, paint: Int)?
        private var yaw: Float = 0.6, pitch: Float = 0.75, reach: Float = 120

        override init() {
            super.init()
            scene.rootNode.addChildNode(ship)
            let lens = SCNCamera()
            lens.fieldOfView = 38
            lens.zNear = 1
            lens.zFar = 1000
            camera.camera = lens
            scene.rootNode.addChildNode(camera)

            // The race's own lamps, so paint looks here as it does there.
            let ambient = SCNNode()
            ambient.light = SCNLight()
            ambient.light?.type = .ambient
            ambient.light?.intensity = 420
            scene.rootNode.addChildNode(ambient)
            let sun = SCNNode()
            sun.light = SCNLight()
            sun.light?.type = .directional
            sun.light?.intensity = 900
            sun.look(at: SCNVector3(0.55, -0.45, -1), up: SCNVector3(0, 1, 0), localFront: SCNVector3(0, 0, -1))
            scene.rootNode.addChildNode(sun)

            let floor = SCNNode(geometry: SCNCylinder(radius: 42, height: 0.5))
            floor.eulerAngles.x = .pi / 2
            floor.position.z = -0.6
            floor.geometry?.firstMaterial?.lightingModel = .constant
            floor.geometry?.firstMaterial?.diffuse.contents = UIColor(red: 0.07, green: 0.08, blue: 0.12, alpha: 1)
            scene.rootNode.addChildNode(floor)
            aim()
        }

        func show(_ build: HullBuild, paint: Int, burning: Bool, mount: HullMount) {
            let c = ShipPalette.rgb[paint]
            let tint = UIColor(red: c.red, green: c.green, blue: c.blue, alpha: 1)
            let model = Race3DHull(build.hull, build: build)
            let fresh = shown?.build.hull != build.hull || shown?.paint != paint
            if fresh { swap(&frame, for: model.frameNode(tint: tint)) }
            for each in HullMount.allCases where fresh || shown?.build[each] != build[each] {
                var node = mounts[each] ?? SCNNode()
                swap(&node, for: model.mountNode(each, tint: tint))
                mounts[each] = node
                dots[each]?.forEach { $0.removeFromParentNode() }
                dots[each] = model.places(each).map { place in
                    let dot = SCNNode(geometry: SCNSphere(radius: 1.1))
                    dot.geometry?.firstMaterial?.lightingModel = .constant
                    dot.geometry?.firstMaterial?.readsFromDepthBuffer = false
                    dot.renderingOrder = 100
                    dot.name = each.rawValue
                    dot.simdPosition = place.at
                    ship.addChildNode(dot)
                    return dot
                }
                if each == .jets { swap(&flame, for: model.flame()) }
                if each == .magnets { swap(&light, for: model.magnetLight(tint: tint)) }
            }
            flame.isHidden = !burning
            for (each, nodes) in dots {
                for dot in nodes {
                    dot.geometry?.firstMaterial?.diffuse.contents = each == mount ? UIColor.white : UIColor(white: 1, alpha: 0.35)
                    dot.simdScale = SIMD3(repeating: each == mount ? 1 : 0.7)
                }
            }
            shown = (build, paint)
        }

        private func swap(_ old: inout SCNNode, for new: SCNNode) {
            old.removeFromParentNode()
            ship.addChildNode(new)
            old = new
        }

        private func aim() {
            pitch = min(1.5, max(-0.5, pitch))
            reach = min(220, max(45, reach))
            let target = SIMD3<Float>(0, 3, 8)
            let back = SIMD3(sin(yaw) * cos(pitch), -cos(yaw) * cos(pitch), sin(pitch))
            camera.simdPosition = target + back * reach
            camera.look(at: SCNVector3(target.x, target.y, target.z), up: SCNVector3(0, 0, 1), localFront: SCNVector3(0, 0, -1))
        }

        @objc func drag(_ gesture: UIPanGestureRecognizer) {
            let move = gesture.translation(in: gesture.view)
            gesture.setTranslation(.zero, in: gesture.view)
            yaw -= Float(move.x) * 0.01
            pitch += Float(move.y) * 0.01
            aim()
        }

        @objc func scroll(_ gesture: UIPanGestureRecognizer) {
            let move = gesture.translation(in: gesture.view)
            gesture.setTranslation(.zero, in: gesture.view)
            reach *= exp(-Float(move.y) * 0.004)
            aim()
        }

        @objc func pinch(_ gesture: UIPinchGestureRecognizer) {
            reach /= max(0.2, Float(gesture.scale))
            gesture.scale = 1
            aim()
        }

        @objc func tap(_ gesture: UITapGestureRecognizer) {
            guard let view = gesture.view as? SCNView else { return }
            let point = gesture.location(in: view)
            // The part under the finger; on bare hull, the nearest dot. Dots
            // show through the hull, so they must not win over what is in front.
            for hit in view.hitTest(point, options: [.searchMode: SCNHitTestSearchMode.closest.rawValue]) {
                var node: SCNNode? = hit.node
                while let here = node {
                    if let mount = here.name.flatMap(HullMount.init(rawValue:)) { return pick(mount) }
                    node = here.parent
                }
            }
            let near = dots.flatMap { each, nodes in
                nodes.map { node -> (HullMount, CGFloat) in
                    let at = view.projectPoint(node.worldPosition)
                    return (each, hypot(CGFloat(at.x) - point.x, CGFloat(at.y) - point.y))
                }
            }.min { $0.1 < $1.1 }
            if let near, near.1 < 26 { pick(near.0) }
        }
    }
}
