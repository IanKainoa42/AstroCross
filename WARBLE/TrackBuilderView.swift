import SwiftUI
import UniformTypeIdentifiers
import simd
import WARBLECore

/// Interactive in-game track authoring tool for AstroCross.
/// Allows building circuits piece-by-piece, shaping the rails and painting
/// banked Gravity Berms on the map, adjusting widths and apexes, and
/// test-driving live.
public struct TrackBuilderView: View {
    @Bindable var tuning: TrackTuningStore
    var onTestDrive: () -> Void

    @Environment(\.dismiss) private var dismiss
    /// The whole track, both roads of a fork's Y.
    @State var course: TrackBlueprint
    /// Building road 2 of the Y: every tool then works on the lap that goes
    /// round by road 2 (Ian 2027-01-01: "I just build it normally").
    @State var onRoadTwo = false
    /// The lap being edited, and the map's tools edit it in place.
    var blueprint: TrackBlueprint {
        get {
            guard onRoadTwo else { return course }
            if let kept = roadTwo.kept, kept.course == course { return kept.lap }
            return course.secondRoad ?? course
        }
        nonmutating set {
            guard newValue.isSecondRoad else {
                course = newValue
                return
            }
            let next = course.settingSecondRoad(newValue)
            // Keep the lap as it was edited. Read back from `course` it comes
            // out parted at the Ys with its marks in another order, and a
            // berm being dragged across a Y then became a new berm at every
            // step (Ian 2027-01-01: "it created 20 berms").
            roadTwo.kept = (next.keptSecondRoad(newValue), next)
            course = next
        }
    }
    /// Road 2's lap as last edited, and the course that edit made.
    final class RoadTwo { var kept: (lap: TrackBlueprint, course: TrackBlueprint)? }
    @State var roadTwo = RoadTwo()
    var lapBinding: Binding<TrackBlueprint> { Binding(get: { blueprint }, set: { blueprint = $0 }) }
    @State var selectedPieceID: UUID?
    /// The row a dragged piece is hovering over, lit so the drop is visible.
    @State var dropTargetID: UUID?
    @State var tool: ShapeTool = .rails
    /// Which rhythm section is selected for editing on the map (Jumps tool).
    @State var focusedRhythm: Int?
    @State var mapExpanded = false
    /// Hides the piece list so the map can use the full width.
    @State var editorCollapsed = true
    @State var shapePanelOpen = false
    @State var exporting = false
    @State var exportFile: TrackFile?
    @State var exportError: String?
    @State var solver = Solver()
    /// Whether a drag on a jump moves its pin or aims its throw.
    @State var jumpMode: JumpHandleMode = .move
    /// Every edit, for Undo and Redo.
    @State var history = EditHistory<TrackBlueprint>()
    /// The blueprint Undo or Redo just put back, so that change is not
    /// recorded as an edit of its own.
    @State var restoring: TrackBlueprint?
    /// A short note over the list: saved, undone, remixed.
    @State var toast: String?
    @State var toastID = 0

    public init(tuning: TrackTuningStore, onTestDrive: @escaping () -> Void) {
        self.tuning = tuning
        self.onTestDrive = onTestDrive
        let seed = TrackCatalog.blueprint(id: tuning.trackID) ?? CustomTrackStore.shared.customTracks.first ?? TrackCatalog.blueprint(id: "iansmaze") ?? CustomTrackStore.sampleCustomCircuit
        // Editing a stock track forks it: saving onto a built-in's id would
        // leave the built-in winning every lookup and the edits unraceable.
        let initial = Self.prepared(TrackCatalog.isBuiltIn(id: seed.id) ? CustomTrackStore.forked(seed) : seed)
        _course = State(initialValue: initial)
        _selectedPieceID = State(initialValue: initial.pieces.first?.id)
        // Screenshot/automation launch args, alongside `-trackBuilder`:
        // `-builderTool Jumps -jumpMode aim -builderJump 0`.
        let defaults = UserDefaults.standard
        if let raw = defaults.string(forKey: "builderTool"), let picked = ShapeTool(rawValue: raw) {
            _tool = State(initialValue: picked)
        }
        if let raw = defaults.string(forKey: "jumpMode"), let mode = JumpHandleMode(rawValue: raw) {
            _jumpMode = State(initialValue: mode)
        }
        if defaults.object(forKey: "builderJump") != nil, initial.rhythms.indices.contains(defaults.integer(forKey: "builderJump")) {
            _focusedRhythm = State(initialValue: defaults.integer(forKey: "builderJump"))
        }
    }

    /// A track as the builder edits it: piece berms lifted into painted
    /// stretches, and inside berms painted on where they were drawn, so
    /// every mark on the map is one the pilot can take hold of.
    static func prepared(_ blueprint: TrackBlueprint) -> TrackBlueprint {
        let migrated = blueprint.migratingPieceBerms()
        guard TrackGeometry.canSolve(blueprint: migrated) else { return migrated }
        return migrated.paintingInsideBerms(from: TrackGeometry(blueprint: migrated))
    }

    var validationError: String? {
        solver.solve(course).error
    }

    var solvedTrack: TrackGeometry? {
        let whole = solvedCourse
        return blueprint.isSecondRoad ? whole?.forks.first?.road ?? whole : whole
    }

    var solvedCourse: TrackGeometry? {
        solver.solve(course).track
    }

    /// Solves each blueprint once, however many times a render asks: a
    /// handle drag re-renders every frame.
    @MainActor
    final class Solver {
        private var solved: TrackBlueprint?
        private var result: (track: TrackGeometry?, error: String?) = (nil, nil)

        /// Scenery is left out of the comparison: dragging a planet round
        /// the sky must not re-solve the road. The editor reads the sky
        /// from the live blueprint, never from the solved track.
        func solve(_ blueprint: TrackBlueprint) -> (track: TrackGeometry?, error: String?) {
            var key = blueprint
            key.scenery = nil
            if key != solved {
                let error = TrackGeometry.validate(blueprint: blueprint)
                result = (error == nil ? TrackGeometry(blueprint: blueprint) : nil, error)
                solved = key
            }
            return result
        }
    }

    public var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider().background(Color.white.opacity(0.15))
            if let problem = CustomTrackStore.shared.loadError {
                Text(problem)
                    .font(.text(11, .semibold))
                    .foregroundStyle(.orange)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 6)
                    .background(Color.orange.opacity(0.15))
            }
            if let notice = solvedCourse?.crossingNotice {
                Text(notice.text)
                    .font(.text(11, .semibold))
                    .foregroundStyle(notice.unsafe ? Color.red : Color.cyan)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 6)
                    .background((notice.unsafe ? Color.red : Color.cyan).opacity(0.15))
                    .accessibilityIdentifier("crossingNotice")
            }

            if let problem = solvedCourse?.forks.first?.problem {
                Text(problem)
                    .font(.text(11, .semibold))
                    .foregroundStyle(.red)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 6)
                    .background(Color.red.opacity(0.15))
                    .accessibilityIdentifier("forkNotice")
            }

            GeometryReader { proxy in
                if mapExpanded || editorCollapsed {
                    previewPane
                } else if proxy.size.width > 700 {
                    HStack(spacing: 0) {
                        previewPane
                            .frame(minWidth: proxy.size.width * 0.58)
                        Divider().background(Color.white.opacity(0.15))
                        editorPane
                            .frame(width: min(360, proxy.size.width * 0.42))
                    }
                } else {
                    VStack(spacing: 0) {
                        previewPane
                            .frame(height: editorCollapsed ? proxy.size.height : proxy.size.height * 0.45)
                        if !editorCollapsed {
                            Divider().background(Color.white.opacity(0.15))
                            editorPane
                                .frame(maxWidth: .infinity)
                        }
                    }
                }
            }
        }
        .background(Color(red: 0.04, green: 0.05, blue: 0.09).ignoresSafeArea())
        .foregroundStyle(.white)
        .fileExporter(
            isPresented: $exporting,
            document: exportFile,
            contentType: .json,
            defaultFilename: TrackCatalog.exported(course).id
        ) { result in
            if case let .failure(error) = result {
                exportError = error.localizedDescription
            }
        }
        .alert("Export Failed", isPresented: Binding(get: { exportError != nil }, set: { if !$0 { exportError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(exportError ?? "")
        }
        .onChange(of: course) { old, new in recordEdit(from: old, to: new) }
        .overlay(alignment: .bottom) { toastView }
    }

    // MARK: - Header Bar

    var headerBar: some View {
        HStack(spacing: 10) {
            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(.white.opacity(0.7))
                    .frame(width: 36, height: 36)
                    .background(Circle().fill(Color.white.opacity(0.1)))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Close Track Builder")

            VStack(alignment: .leading, spacing: 2) {
                TextField("Track Name", text: $course.name)
                    .font(.display(16))
                    .textFieldStyle(.plain)
                    .foregroundStyle(.white)
                    .submitLabel(.done)
                Text("\(blueprint.pieces.count) pieces · \(blueprint.supercrossRhythms.count) rhythms · \(blueprint.rhythms.count) jumps\(blueprint.origin.map { " · from \($0)" } ?? "")")
                    .lineLimit(1)
                    .font(.figure(11, weight: 500))
                    .foregroundStyle(.white.opacity(0.45))
            }
            .frame(maxWidth: 200, alignment: .leading)

            Spacer(minLength: 4)

            statusPill

            HStack(spacing: 4) {
                headerIcon("arrow.uturn.backward", label: "Undo", enabled: history.canUndo) { undo() }
                headerIcon("arrow.uturn.forward", label: "Redo", enabled: history.canRedo) { redo() }
            }

            Menu {
                Menu {
                    // The basic layouts, as laid out in code: a plain start to make
                    // harder, whatever the built-in has since been reshaped into.
                    ForEach(TrackCatalog.templates, id: \.id) { template in
                        Button(template.name) { loadTemplate(template) }
                    }
                    Button("Berm Odyssey") { loadTemplate(CustomTrackStore.sampleCustomCircuit) }
                } label: {
                    Label("Start From Template", systemImage: "square.grid.2x2")
                }
                Button {
                    exportTrack()
                } label: {
                    Label("Export Track JSON", systemImage: "square.and.arrow.up")
                }
                .disabled(solvedTrack == nil)
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 15, weight: .bold))
                    .frame(width: 36, height: 36)
                    .background(Circle().fill(Color.white.opacity(0.1)))
                    .contentShape(Circle())
            }
            .accessibilityLabel("More: templates and export")

            Button {
                saveCurrentBlueprint()
                FeedbackCenter.shared.tap()
                showToast("Saved \"\(blueprint.name)\" to your tracks")
            } label: {
                Label("Save", systemImage: "square.and.arrow.down")
                    .font(.text(12, .semibold))
                    .frame(minHeight: 24)
            }
            .buttonStyle(.bordered)
            .tint(.purple)

            Button {
                testDrive()
            } label: {
                Label("Test Drive", systemImage: "play.fill")
                    .font(.text(13, .bold))
                    .frame(minHeight: 24)
            }
            .buttonStyle(.borderedProminent)
            .tint(.cyan)
            .disabled(solvedTrack == nil)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Color(red: 0.07, green: 0.08, blue: 0.13))
    }

    @ViewBuilder
    var statusPill: some View {
        if let error = validationError {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 11))
                Text(error)
                    .font(.display(11))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .frame(maxWidth: 220)
            .background(Capsule().fill(Color.orange.opacity(0.2)))
            .overlay(Capsule().stroke(Color.orange.opacity(0.6), lineWidth: 1))
            .foregroundStyle(.orange)
        } else if let track = solvedTrack {
            HStack(spacing: 6) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 11))
                Text(String(format: "Closed · %.0fm", track.totalLength * 100))
                    .font(.display(11))
                    .lineLimit(1)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Capsule().fill(Color.green.opacity(0.2)))
            .overlay(Capsule().stroke(Color.green.opacity(0.6), lineWidth: 1))
            .foregroundStyle(.green)
        }
    }

    func headerIcon(_ symbol: String, label: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .bold))
                .frame(width: 36, height: 36)
                .background(Circle().fill(Color.white.opacity(enabled ? 0.12 : 0.04)))
                .foregroundStyle(.white.opacity(enabled ? 0.9 : 0.3))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityLabel(label)
    }

    // MARK: - Preview Pane

    var previewPane: some View {
        ZStack {
            Color.black.opacity(0.4).ignoresSafeArea()

            if let track = solvedTrack {
                RailShapeEditor(
                    blueprint: lapBinding,
                    focusedRhythm: $focusedRhythm,
                    track: track,
                    course: solvedCourse,
                    configuration: tuning.snapshot.configuration,
                    tool: tool,
                    jumpMode: $jumpMode,
                    highlightPiece: tool == .jumps ? nil : selectedIndex
                )
                    .onPreferenceChange(ShapePanelOpen.self) { shapePanelOpen = $0 }
            } else {
                OpenLoopSketch(blueprint: course, selectedPieceID: $selectedPieceID)
                VStack {
                    Spacer().frame(height: 52)
                    if let err = validationError {
                        Label(err, systemImage: "exclamationmark.triangle.fill")
                            .font(.text(12, .semibold))
                            .foregroundStyle(.orange)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(RoundedRectangle(cornerRadius: 8).fill(Color.black.opacity(0.75)))
                            .allowsHitTesting(false)
                    }
                    Spacer()
                }
            }

            // Map tools
            VStack {
                HStack(spacing: 8) {
                    if course.forkRange != nil { roadSwitch }
                    // Compact chips rather than a segmented picker: six tools
                    // truncated to "Ber…" in the half-width map.
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 2) {
                            ForEach(ShapeTool.allCases) { choice in
                                Button {
                                    guard tool != choice else { return }
                                    FeedbackCenter.shared.tap()
                                    tool = choice
                                } label: {
                                    HStack(spacing: 3) {
                                        Image(systemName: choice.symbol)
                                            .font(.system(size: 10, weight: .bold))
                                        Text(choice.rawValue)
                                            .font(.display(11))
                                            .lineLimit(1)
                                            .fixedSize()
                                    }
                                    .padding(.horizontal, 8)
                                    .frame(minHeight: 32)
                                    .background(Capsule().fill(tool == choice ? Color.cyan : .clear))
                                    .contentShape(Capsule())
                                }
                                .buttonStyle(.plain)
                                .foregroundStyle(tool == choice ? .black : .white.opacity(0.75))
                                .accessibilityAddTraits(tool == choice ? .isSelected : [])
                            }
                        }
                        .padding(2)
                    }
                    .background(Capsule().fill(Color.black.opacity(0.6)))
                    .clipShape(Capsule())
                    .fixedSize(horizontal: false, vertical: true)
                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) { mapExpanded.toggle() }
                    } label: {
                        Image(systemName: mapExpanded ? "arrow.down.right.and.arrow.up.left.square" : "arrow.up.left.and.arrow.down.right.square")
                            .font(.system(size: 16, weight: .semibold))
                            .frame(width: 32, height: 30)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(mapExpanded ? "Shrink map" : "Expand map")
                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            editorCollapsed.toggle()
                            if !editorCollapsed { mapExpanded = false }
                        }
                    } label: {
                        Image(systemName: editorCollapsed ? "sidebar.right" : "sidebar.left")
                            .font(.system(size: 15, weight: .semibold))
                            .frame(width: 32, height: 30)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(editorCollapsed ? "Show piece list" : "Hide piece list")
                    Spacer()
                }
                .padding(10)
                .disabled(solvedTrack == nil)
                Spacer()
            }

            // Berm & Bunker Legend Overlay
            VStack {
                Spacer()
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(96), spacing: 6, alignment: .leading), count: 3), alignment: .leading, spacing: 3) {
                    legendItem(Color(red: 0.82, green: 0.35, blue: 1.0), "Berms", bermCount)
                    legendItem(.cyan, "Handles", blueprint.handles.count)
                    legendItem(RailShapeEditor.insideBlue, "Inside", (blueprint.insideBerms?.count ?? 0) + blueprint.insideLines.count)
                    legendItem(RailShapeEditor.mint, "Rhythm", blueprint.rhythms.count)
                    legendItem(RailShapeEditor.rock, "Islands", blueprint.islands.filter { !$0.isSpine }.count)
                    if blueprint.islands.contains(where: \.isSpine) {
                        legendItem(RailShapeEditor.mint, "Spine", blueprint.islands.filter(\.isSpine).count)
                    }
                    legendItem(RailShapeEditor.slopeGreen, "Slopes", blueprint.slopes.count)
                    legendItem(.orange, "Bunkers", bunkerCount)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(RoundedRectangle(cornerRadius: 10).fill(Color.black.opacity(0.75)))
                // Clear of the two-line hint under it.
                .padding(.bottom, 56)
                .opacity(shapePanelOpen ? 0 : 1)
                .allowsHitTesting(false)
            }
        }
    }

    // MARK: - Editor Pane

    var editorPane: some View {
        VStack(spacing: 0) {
            // Course-wide tools on the left, new pieces on the right.
            HStack(spacing: 8) {
                spiceMenu

                Spacer()

                Menu {
                    if !onRoadTwo {
                        Button("Flex Straight (Closes Loop)") { addPiece(.flex(0.45)) }
                    }
                    Button("Straight 1.0") { addPiece(.straight(1.0, 0.45)) }
                    Button("Straight 2.5") { addPiece(.straight(2.5, 0.45)) }
                    if course.forkRange == nil {
                        Divider()
                        Button("Fork Y (Road 2 Goes Left)") { addFork(left: true) }
                        Button("Fork Y (Road 2 Goes Right)") { addFork(left: false) }
                    }
                    Divider()
                    Button("Left Turn 90°") { addPiece(.left(1.2, 90, 0.45)) }
                    Button("Right Turn 90°") { addPiece(.right(1.2, 90, 0.45)) }
                    Button("Left Turn 90° (Inside Left Bunker)") { addPiece(.left(1.2, 90, 0.45, .teeth(side: .left, spacing: 0.35, depth: 0.06))) }
                    Button("Right Turn 90° (Inside Right Bunker)") { addPiece(.right(1.2, 90, 0.45, .teeth(side: .right, spacing: 0.35, depth: 0.06))) }
                    Button("Left Turn 45°") { addPiece(.left(1.2, 45, 0.45)) }
                    Button("Right Turn 45°") { addPiece(.right(1.2, 45, 0.45)) }
                    Divider()
                    Button("Left Hairpin (Berm U-Turn)") { addPiece(.hairpin(left: true, 0.45)) }
                    Button("Right Hairpin (Berm U-Turn)") { addPiece(.hairpin(left: false, 0.45)) }
                    Button("Left Bank Turn (Banked U-Turn)") { addPiece(.bankTurn(left: true, 0.45)) }
                    Button("Right Bank Turn (Banked U-Turn)") { addPiece(.bankTurn(left: false, 0.45)) }
                } label: {
                    // New pieces go in after the selected one, so it says where.
                    Label(selectedIndex.map { "Add after #\($0 + 1)" } ?? "Add Piece", systemImage: "plus.circle.fill")
                        .font(.text(12, .bold))
                }
                .buttonStyle(.borderedProminent)
                .tint(.cyan)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(Color.white.opacity(0.04))

            Divider().background(Color.white.opacity(0.1))

            // Pieces list and active piece inspector
            ScrollViewReader { list in
                ScrollView {
                    VStack(spacing: 12) {
                        if !course.forks.isEmpty { oldForkRow }
                        if !blueprint.rhythms.isEmpty {
                            jumpsSection
                        }
                        ForEach(listedPieces, id: \.element.id) { index, piece in
                            pieceRow(index: index, piece: piece)
                        }
                    }
                    .padding(16)
                }
                .onChange(of: selectedPieceID) { _, id in
                    guard let id else { return }
                    withAnimation { list.scrollTo(id, anchor: .top) }
                }
            }
        }
    }

    // MARK: - Actions & Helpers

    /// Edits a piece found by id when the edit runs, not by the row it was
    /// drawn in: SwiftUI can still read or fire a deleted row's controls
    /// after the list has shrunk, and a stale index there is out of range.
    func update(_ id: UUID, _ change: (inout TrackBlueprint.Piece) -> Void) {
        guard let index = blueprint.pieces.firstIndex(where: { $0.id == id }) else { return }
        change(&blueprint.pieces[index])
    }

    var bermCount: Int {
        blueprint.berms.count
    }

    /// The rails a painted berm runs along anywhere on this piece.
    func bermSides(onPiece index: Int) -> [RailSide] {
        let count = blueprint.pieces.count
        return RailSide.allCases.filter { side in
            blueprint.berms.contains { stretch in
                guard stretch.side == side else { return false }
                let span = (stretch.to.piece - stretch.from.piece + count) % count
                let into = (index - stretch.from.piece + count) % count
                return into <= span
            }
        }
    }

    var bunkerCount: Int {
        blueprint.pieces.filter {
            if case .teeth = $0.warble { return true }
            return false
        }.count
    }

    /// A berm painted round the outside of every corner.
    func equipBermsEverywhere() {
        for i in blueprint.pieces.indices {
            guard case let .arc(_, deg) = blueprint.pieces[i].shape, deg != 0 else { continue }
            // Left turn: outside wall is right.
            let stretch = TrackBlueprint.BermStretch(
                side: deg > 0 ? .right : .left,
                from: .init(piece: i, along: 0),
                to: .init(piece: i, along: 1),
                hold: 0.25,
                squish: 0.35
            )
            if !blueprint.berms.contains(where: { $0.side == stretch.side && $0.from == stretch.from && $0.to == stretch.to }) {
                blueprint.berms.append(stretch)
            }
        }
    }

    func equipInsideBunkers() {
        for i in blueprint.pieces.indices {
            switch blueprint.pieces[i].shape {
            case let .arc(_, deg) where deg > 0:
                // Left turn: inside wall is left
                blueprint.pieces[i].warble = .teeth(side: .left, spacing: 0.35, depth: 0.06)
            case let .arc(_, deg) where deg < 0:
                // Right turn: inside wall is right
                blueprint.pieces[i].warble = .teeth(side: .right, spacing: 0.35, depth: 0.06)
            default:
                break
            }
        }
    }

    func clearAllBerms() {
        blueprint.berms = []
        for i in blueprint.pieces.indices {
            if case .berm = blueprint.pieces[i].warble {
                blueprint.pieces[i].warble = nil
            }
        }
    }

    func isTeethSide(_ warble: TrackBlueprint.Warble?, _ side: RailSide) -> Bool {
        if case let .teeth(s, _, _) = warble, s == side { return true }
        return false
    }

    /// The guard rail down the whole of a piece's edge, if one is laid.
    func guardRail(_ piece: TrackBlueprint.Piece, _ side: RailSide) -> Int? {
        guard let index = blueprint.pieces.firstIndex(where: { $0.id == piece.id }) else { return nil }
        return blueprint.guardRails.firstIndex {
            $0.side == side && $0.from == .init(piece: index, along: 0) && $0.to == .init(piece: index, along: 1)
        }
    }

    func toggleGuard(_ piece: TrackBlueprint.Piece, _ side: RailSide) {
        FeedbackCenter.shared.controlPressed()
        if let laid = guardRail(piece, side) {
            blueprint.guardRails.remove(at: laid)
        } else if let index = blueprint.pieces.firstIndex(where: { $0.id == piece.id }), blueprint.guardRails.count < TrackBlueprint.guardRailLimit {
            blueprint.guardRails.append(.init(side: side, from: .init(piece: index, along: 0), to: .init(piece: index, along: 1)))
        }
    }

    var selectedIndex: Int? {
        blueprint.pieces.firstIndex { $0.id == selectedPieceID }
    }

    /// In after the selected piece, or on the end with nothing selected.
    func addPiece(_ piece: TrackBlueprint.Piece) {
        var at = selectedIndex.map { $0 + 1 } ?? blueprint.pieces.count
        // On road 2 a new piece always goes between its two Ys.
        if onRoadTwo, let range = blueprint.forkRange { at = min(range.upperBound, max(range.lowerBound + 1, at)) }
        blueprint.insertPiece(piece, at: at)
        selectedPieceID = piece.id
        FeedbackCenter.shared.tap()
    }

    /// A dragged piece takes the place of the one it was dropped on.
    func dropPiece(_ id: String?, onto index: Int) -> Bool {
        dropTargetID = nil
        guard let id, let from = blueprint.pieces.firstIndex(where: { $0.id.uuidString == id }) else { return false }
        if from != index {
            withAnimation(.easeInOut(duration: 0.2)) { movePiece(from: from, to: index) }
        }
        return true
    }

    /// Found by id when the button fires, not by the row it was drawn in:
    /// a quick second tap can land before the list redraws.
    func deletePiece(id: UUID) {
        guard blueprint.pieces.count > 1, let index = blueprint.pieces.firstIndex(where: { $0.id == id }) else { return }
        if blueprint.pieces[index].shape.isY {
            // One Y is no fork: both go, and road 2 with them.
            onRoadTwo = false
            course.removeFork()
            focusedRhythm = nil
            selectedPieceID = course.pieces[min(index, course.pieces.count - 1)].id
            FeedbackCenter.shared.controlPressed()
            showToast("Fork removed · Undo brings it back")
            return
        }
        // Takes the piece's handles with it and cuts its berms back.
        blueprint.removePiece(at: index)
        // A rhythm can go with it, and the rest shift down.
        focusedRhythm = nil
        if selectedPieceID == id {
            selectedPieceID = blueprint.pieces[min(index, blueprint.pieces.count - 1)].id
        }
        FeedbackCenter.shared.controlPressed()
        showToast("Piece deleted · Undo brings it back")
    }

    func movePiece(_ id: UUID, by step: Int) {
        guard let from = blueprint.pieces.firstIndex(where: { $0.id == id }) else { return }
        let to = min(blueprint.pieces.count - 1, max(0, from + step))
        guard to != from else { return }
        movePiece(from: from, to: to)
        FeedbackCenter.shared.tap()
    }

    func movePiece(from: Int, to: Int) {
        var next = blueprint
        next.movePiece(from: from, to: to)
        if let range = blueprint.forkRange {
            let inside = range.lowerBound + 1 ..< range.upperBound
            guard next.forkRange != nil, !onRoadTwo || inside.contains(from) && inside.contains(to) else {
                showToast(onRoadTwo ? "Move the Ys on Road 1" : "The Y that joins stays after the Y that splits")
                return
            }
        }
        blueprint = next
    }

    func duplicatePiece(id: UUID) {
        guard let index = blueprint.pieces.firstIndex(where: { $0.id == id }),
              let copy = blueprint.duplicatePiece(at: index) else { return }
        selectedPieceID = blueprint.pieces[copy].id
        FeedbackCenter.shared.tap()
        showToast(validationError == nil ? "Piece duplicated" : "Piece duplicated · the loop needs re-closing")
    }

    func saveCurrentBlueprint() {
        // The store hands back what it actually stored, id included, so the
        // editor and the race both point at the saved track.
        course = CustomTrackStore.shared.save(blueprint: course)
        tuning.trackID = course.id
    }

    /// The track as a file for `WARBLECore/Tracks`: a fork of a built-in
    /// goes back under the built-in's own id and name.
    func exportTrack() {
        do {
            exportFile = TrackFile(data: try TrackCatalog.exportData(course))
            exporting = true
        } catch {
            exportError = error.localizedDescription
        }
    }

    func testDrive() {
        saveCurrentBlueprint()
        dismiss()
        onTestDrive()
    }

    func loadTemplate(_ template: TrackBlueprint) {
        // Handles, berms and the way home come along with the pieces.
        onRoadTwo = false
        course = Self.prepared(CustomTrackStore.forked(template))
        selectedPieceID = blueprint.pieces.first?.id
        focusedRhythm = nil
        showToast("Loaded \(template.name) · Undo goes back")
    }

    func iconName(for shape: TrackBlueprint.Shape) -> String {
        switch shape {
        case .straight: return "arrow.up"
        case .flex: return "arrow.up.and.line.horizontal.and.arrow.down"
        case let .arc(_, deg) where deg >= 0: return "arrow.turn.up.left"
        case .arc: return "arrow.turn.up.right"
        case let .hairpin(left): return left ? "arrow.uturn.left" : "arrow.uturn.right"
        case let .bankTurn(left): return left ? "arrow.uturn.left.circle" : "arrow.uturn.right.circle"
        case .split: return "arrow.triangle.branch"
        case .merge: return "arrow.triangle.merge"
        }
    }

    func pieceColor(for piece: TrackBlueprint.Piece) -> Color {
        if case .flex = piece.shape { return Color.cyan }
        if piece.shape.isY { return RailShapeEditor.forkOrange }
        return Color.white.opacity(0.8)
    }

    func title(for shape: TrackBlueprint.Shape) -> String {
        switch shape {
        case let .straight(len): return "Straight \(String(format: "%.2f", len))"
        case .flex: return "Flex Straight"
        case let .arc(r, deg): return "\(deg >= 0 ? "Left" : "Right") \(Int(abs(deg)))° (r=\(String(format: "%.2f", r)))"
        case let .hairpin(left): return "\(left ? "Left" : "Right") Hairpin"
        case let .bankTurn(left): return "\(left ? "Left" : "Right") Bank Turn"
        case .split: return "Fork Y · splits"
        case .merge: return "Fork Y · joins"
        }
    }

    func subtitle(for piece: TrackBlueprint.Piece) -> String {
        "w: \(String(format: "%.2f", piece.halfWidth))"
    }
}
