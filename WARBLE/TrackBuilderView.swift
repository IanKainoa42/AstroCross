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
    @State var blueprint: TrackBlueprint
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
        _blueprint = State(initialValue: initial)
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
        solver.solve(blueprint).error
    }

    var solvedTrack: TrackGeometry? {
        solver.solve(blueprint).track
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
            if let notice = solvedTrack?.crossingNotice {
                Text(notice.text)
                    .font(.text(11, .semibold))
                    .foregroundStyle(notice.unsafe ? Color.red : Color.cyan)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 6)
                    .background((notice.unsafe ? Color.red : Color.cyan).opacity(0.15))
                    .accessibilityIdentifier("crossingNotice")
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
            defaultFilename: TrackCatalog.exported(blueprint).id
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
        .onChange(of: blueprint) { old, new in recordEdit(from: old, to: new) }
        .onChange(of: blueprint.pieces) { _, _ in syncFork() }
        .onAppear { syncFork() }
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
                TextField("Track Name", text: $blueprint.name)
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
                    blueprint: $blueprint,
                    focusedRhythm: $focusedRhythm,
                    track: track,
                    configuration: tuning.snapshot.configuration,
                    tool: tool,
                    jumpMode: $jumpMode,
                    highlightPiece: tool == .jumps ? nil : selectedIndex
                )
                    .onPreferenceChange(ShapePanelOpen.self) { shapePanelOpen = $0 }
            } else {
                OpenLoopSketch(blueprint: blueprint, selectedPieceID: $selectedPieceID)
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
                    // Compact chips rather than a segmented picker: six tools
                    // truncated to "Ber…" in the half-width map.
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 2) {
                            ForEach(ShapeTool.allCases.filter { $0 != .forks }) { choice in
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
                    Button("Fork: Open (One Road Into Two)") { addFork(.open) }
                    Button("Fork: Close (Two Roads Into One)") { addFork(.close) }
                    Button("Flex Straight (Closes Loop)") { addPiece(.flex(0.45)) }
                    Button("Straight 1.0") { addPiece(.straight(1.0, 0.45)) }
                    Button("Straight 2.5") { addPiece(.straight(2.5, 0.45)) }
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
                        if !blueprint.rhythms.isEmpty {
                            jumpsSection
                        }
                        ForEach(Array(blueprint.pieces.enumerated()), id: \.element.id) { index, piece in
                            // A fork piece is two pieces; its second half is listed with the first.
                            if !blueprint.isForkTail(index) { pieceRow(index: index, piece: piece) }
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

    var selectedIndex: Int? {
        blueprint.pieces.firstIndex { $0.id == selectedPieceID }
    }

    /// In after the selected piece, or on the end with nothing selected.
    func addPiece(_ piece: TrackBlueprint.Piece) {
        blueprint.insertPiece(piece, at: selectedIndex.map { $0 + 1 } ?? blueprint.pieces.count)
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
    /// A fork piece goes in as its two halves, after the selected piece.
    func addFork(_ end: TrackBlueprint.Piece.ForkEnd) {
        var at = selectedIndex.map { $0 + 1 } ?? blueprint.pieces.count
        if blueprint.isForkTail(at) { at += 1 }
        let width = at >= 1 ? (blueprint.pieces[at - 1].endHalfWidth ?? blueprint.pieces[at - 1].halfWidth) : 0.45
        let pair = TrackBlueprint.forkPieces(end, halfWidth: width)
        blueprint.insertPiece(pair[0], at: at)
        blueprint.insertPiece(pair[1], at: at + 1)
        selectedPieceID = pair[1].id
        FeedbackCenter.shared.tap()
    }

    /// The second arm follows the pieces: it is there once the track has a
    /// fork that opens and one that closes.
    func syncFork() {
        guard blueprint.pieces.contains(where: { $0.fork != nil }) || blueprint.yFork.split != nil else { return }
        var next = blueprint
        guard TrackGeometry.validate(blueprint: { var bare = next; bare.forks = []; return bare }()) == nil else { return }
        var bare = next
        bare.forks = []
        let road = TrackGeometry(blueprint: bare)
        next.syncFork { piece in
            guard let from = road.arcLength(of: .init(piece: piece, along: 0)), let to = road.arcLength(of: .init(piece: piece, along: 1)) else { return 0 }
            return to >= from ? to - from : to - from + road.totalLength
        }
        if !next.forks.isEmpty, TrackGeometry(blueprint: next).forks.isEmpty { next.forks = [] }
        if next != blueprint { blueprint = next }
    }

    func deletePiece(id: UUID) {
        guard blueprint.pieces.count > 1, let index = blueprint.pieces.firstIndex(where: { $0.id == id }) else { return }
        // A fork piece goes as a whole: its second half first.
        if blueprint.pieces[index].fork != nil, index + 1 < blueprint.pieces.count, blueprint.pieces.count > 2 {
            blueprint.removePiece(at: index + 1)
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
        blueprint.movePiece(from: from, to: to)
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
        blueprint = CustomTrackStore.shared.save(blueprint: blueprint)
        tuning.trackID = blueprint.id
    }

    /// The track as a file for `WARBLECore/Tracks`: a fork of a built-in
    /// goes back under the built-in's own id and name.
    func exportTrack() {
        do {
            exportFile = TrackFile(data: try TrackCatalog.exportData(blueprint))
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
        blueprint = Self.prepared(CustomTrackStore.forked(template))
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
        }
    }

    func pieceColor(for piece: TrackBlueprint.Piece) -> Color {
        if case .flex = piece.shape { return Color.cyan }
        return Color.white.opacity(0.8)
    }

    func title(for shape: TrackBlueprint.Shape) -> String {
        switch shape {
        case let .straight(len): return "Straight \(String(format: "%.2f", len))"
        case .flex: return "Flex Straight"
        case let .arc(r, deg): return "\(deg >= 0 ? "Left" : "Right") \(Int(abs(deg)))° (r=\(String(format: "%.2f", r)))"
        case let .hairpin(left): return "\(left ? "Left" : "Right") Hairpin"
        case let .bankTurn(left): return "\(left ? "Left" : "Right") Bank Turn"
        }
    }

    func subtitle(for piece: TrackBlueprint.Piece) -> String {
        "w: \(String(format: "%.2f", piece.halfWidth))"
    }
}
