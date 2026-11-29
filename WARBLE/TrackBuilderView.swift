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
    @State private var blueprint: TrackBlueprint
    @State private var selectedPieceID: UUID?
    /// The row a dragged piece is hovering over, lit so the drop is visible.
    @State private var dropTargetID: UUID?
    @State private var showTemplates = false
    @State private var saveConfirmation = false
    @State private var tool: ShapeTool = .rails
    /// Which rhythm section is selected for editing on the map (Jumps tool).
    @State private var focusedRhythm: Int?
    @State private var mapExpanded = false
    @State private var shapePanelOpen = false
    @State private var exporting = false
    @State private var exportFile: TrackFile?
    @State private var exportError: String?
    @State private var solver = Solver()

    public init(tuning: TrackTuningStore, onTestDrive: @escaping () -> Void) {
        self.tuning = tuning
        self.onTestDrive = onTestDrive
        let seed = TrackCatalog.blueprint(id: tuning.trackID) ?? CustomTrackStore.shared.customTracks.first ?? TrackCatalog.blueprint(id: "iansmaze") ?? CustomTrackStore.sampleCustomCircuit
        // Editing a stock track forks it: saving onto a built-in's id would
        // leave the built-in winning every lookup and the edits unraceable.
        let initial = Self.prepared(TrackCatalog.isBuiltIn(id: seed.id) ? CustomTrackStore.forked(seed) : seed)
        _blueprint = State(initialValue: initial)
        _selectedPieceID = State(initialValue: initial.pieces.first?.id)
    }

    /// A track as the builder edits it: piece berms lifted into painted
    /// stretches, and inside berms painted on where they were drawn, so
    /// every mark on the map is one the pilot can take hold of.
    private static func prepared(_ blueprint: TrackBlueprint) -> TrackBlueprint {
        let migrated = blueprint.migratingPieceBerms()
        guard TrackGeometry.canSolve(blueprint: migrated) else { return migrated }
        return migrated.paintingInsideBerms(from: TrackGeometry(blueprint: migrated))
    }

    private var validationError: String? {
        solver.solve(blueprint).error
    }

    private var solvedTrack: TrackGeometry? {
        solver.solve(blueprint).track
    }

    /// Solves each blueprint once, however many times a render asks: a
    /// handle drag re-renders every frame.
    @MainActor
    private final class Solver {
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
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.orange)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 6)
                    .background(Color.orange.opacity(0.15))
            }

            GeometryReader { proxy in
                if mapExpanded {
                    previewPane
                } else if proxy.size.width > 700 {
                    HStack(spacing: 0) {
                        previewPane
                            .frame(width: proxy.size.width * 0.46)
                        Divider().background(Color.white.opacity(0.15))
                        editorPane
                            .frame(maxWidth: .infinity)
                    }
                } else {
                    VStack(spacing: 0) {
                        previewPane
                            .frame(height: proxy.size.height * 0.40)
                        Divider().background(Color.white.opacity(0.15))
                        editorPane
                            .frame(maxWidth: .infinity)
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
        .alert("Track Saved", isPresented: $saveConfirmation) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("\"\(blueprint.name)\" is saved to your custom tracks and ready to race.")
        }
        .confirmationDialog("Preset Track Templates", isPresented: $showTemplates) {
            // The basic layouts, as laid out in code: a plain start to make
            // harder, whatever the built-in has since been reshaped into.
            ForEach(TrackCatalog.templates, id: \.id) { template in
                Button(template.name) { loadTemplate(template) }
            }
            Button("Berm Odyssey") { loadTemplate(CustomTrackStore.sampleCustomCircuit) }
            Button("Cancel", role: .cancel) {}
        }
    }

    // MARK: - Header Bar

    private var headerBar: some View {
        HStack(spacing: 12) {
            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(.white.opacity(0.7))
                    .padding(8)
                    .background(Circle().fill(Color.white.opacity(0.1)))
            }
            .accessibilityLabel("Close Track Builder")

            VStack(alignment: .leading, spacing: 2) {
                TextField("Track Name", text: $blueprint.name)
                    .font(.system(size: 16, weight: .bold, design: .rounded))
                    .textFieldStyle(.plain)
                    .foregroundStyle(.white)
                Text("\(blueprint.pieces.count) pieces · ID: \(blueprint.id)\(blueprint.origin.map { " · from \($0)" } ?? "")")
                    .lineLimit(1)
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.45))
            }
            .frame(maxWidth: 240)

            Spacer()

            // Status Pill
            if let error = validationError {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 11))
                    Text(error)
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .lineLimit(1)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Capsule().fill(Color.orange.opacity(0.2)))
                .overlay(Capsule().stroke(Color.orange.opacity(0.6), lineWidth: 1))
                .foregroundStyle(.orange)
            } else if let track = solvedTrack {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 11))
                    Text(String(format: "Closed · %.0fm", track.totalLength * 100))
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .lineLimit(1)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Capsule().fill(Color.green.opacity(0.2)))
                .overlay(Capsule().stroke(Color.green.opacity(0.6), lineWidth: 1))
                .foregroundStyle(.green)
            }

            Button {
                showTemplates = true
            } label: {
                Label("Templates", systemImage: "square.grid.2x2")
                    .font(.system(size: 12, weight: .semibold))
            }
            .buttonStyle(.bordered)
            .tint(.white.opacity(0.7))

            Button {
                saveCurrentBlueprint()
                saveConfirmation = true
            } label: {
                Label("Save", systemImage: "square.and.arrow.down")
                    .font(.system(size: 12, weight: .semibold))
            }
            .buttonStyle(.bordered)
            .tint(.purple)

            Button {
                exportTrack()
            } label: {
                Image(systemName: "square.and.arrow.up")
                    .font(.system(size: 12, weight: .semibold))
            }
            .buttonStyle(.bordered)
            .tint(.white.opacity(0.7))
            .disabled(solvedTrack == nil)
            .accessibilityLabel("Export track JSON")

            Button {
                testDrive()
            } label: {
                Label("Test Drive", systemImage: "play.fill")
                    .font(.system(size: 13, weight: .bold))
            }
            .buttonStyle(.borderedProminent)
            .tint(.cyan)
            .disabled(solvedTrack == nil)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Color(red: 0.07, green: 0.08, blue: 0.13))
    }

    // MARK: - Preview Pane

    private var previewPane: some View {
        ZStack {
            Color.black.opacity(0.4).ignoresSafeArea()

            if let track = solvedTrack {
                RailShapeEditor(blueprint: $blueprint, focusedRhythm: $focusedRhythm, track: track, tool: tool)
                    .onPreferenceChange(ShapePanelOpen.self) { shapePanelOpen = $0 }
            } else {
                OpenLoopSketch(blueprint: blueprint, selectedPieceID: $selectedPieceID)
                VStack {
                    Spacer().frame(height: 52)
                    if let err = validationError {
                        Label(err, systemImage: "exclamationmark.triangle.fill")
                            .font(.system(size: 12, weight: .semibold))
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
                            ForEach(ShapeTool.allCases) { choice in
                                Button { tool = choice } label: {
                                    Text(choice.rawValue)
                                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                                        .lineLimit(1)
                                        .fixedSize()
                                        .padding(.horizontal, 4)
                                        .frame(minHeight: 28)
                                        .background(Capsule().fill(tool == choice ? Color.white.opacity(0.25) : .clear))
                                        .contentShape(Capsule())
                                }
                                .buttonStyle(.plain)
                                .foregroundStyle(tool == choice ? .white : .white.opacity(0.7))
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
                    legendItem(RailShapeEditor.rock, "Islands", blueprint.islands.count)
                    legendItem(RailShapeEditor.slopeGreen, "Slopes", blueprint.slopes.count)
                    legendItem(.orange, "Bunkers", bunkerCount)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(RoundedRectangle(cornerRadius: 10).fill(Color.black.opacity(0.75)))
                .padding(.bottom, 36)
                .opacity(shapePanelOpen ? 0 : 1)
                .allowsHitTesting(false)
            }
        }
    }

    // MARK: - Editor Pane

    private var editorPane: some View {
        VStack(spacing: 0) {
            // Course-wide Actions Toolbar
            HStack(spacing: 8) {
                Button {
                    equipBermsEverywhere()
                } label: {
                    Label("Berms Everywhere", systemImage: "sparkles")
                        .font(.system(size: 12, weight: .bold))
                }
                .buttonStyle(.borderedProminent)
                .tint(.purple)

                Button {
                    equipInsideBunkers()
                } label: {
                    Label("Inside Bunkers", systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: 12, weight: .bold))
                }
                .buttonStyle(.borderedProminent)
                .tint(.orange)

                Button {
                    clearAllBerms()
                } label: {
                    Text("Clear Berms")
                        .font(.system(size: 12, weight: .medium))
                }
                .buttonStyle(.bordered)
                .tint(.white.opacity(0.6))

                Spacer()

                Menu {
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
                        .font(.system(size: 12, weight: .bold))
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

    // MARK: - Course jumps

    private var jumpsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Jumps on lap")
                .font(.system(size: 13, weight: .bold, design: .rounded))
                .foregroundStyle(RailShapeEditor.mint)
            Text("Pins may sit anywhere on the track. Select one to edit on the map.")
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
            ForEach(blueprint.rhythms.indices, id: \.self) { index in
                let rhythm = blueprint.rhythms[index]
                let selected = focusedRhythm == index && tool == .jumps
                Button {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        tool = .jumps
                        focusedRhythm = selected ? nil : index
                    }
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "figure.jumprope")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(RailShapeEditor.mint)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(jumpSummary(rhythm, index: index))
                                .font(.system(size: 12, weight: .semibold, design: .rounded))
                                .multilineTextAlignment(.leading)
                            if rhythm.toss > 0 {
                                Text("Auto-toss \(Int((rhythm.toss * 100).rounded()))%")
                                    .font(.system(size: 10, design: .monospaced))
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        if selected {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(RailShapeEditor.mint)
                        }
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 8)
                            .fill(selected ? RailShapeEditor.mint.opacity(0.15) : Color.white.opacity(0.04))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(selected ? RailShapeEditor.mint.opacity(0.55) : Color.white.opacity(0.08), lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.03)))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(RailShapeEditor.mint.opacity(0.25), lineWidth: 1))
    }

    private func jumpSummary(_ rhythm: TrackBlueprint.Rhythm, index: Int) -> String {
        let kind = rhythm.count == 2 ? "Double" : rhythm.count == 3 ? "Triple" : rhythm.count == 4 ? "Quad" : "Rhythm"
        return "Jump \(index + 1) · \(kind) · \(rhythm.count) pins"
    }

    // MARK: - Piece Row & Inspector

    private func pieceRow(index: Int, piece: TrackBlueprint.Piece) -> some View {
        let isSelected = piece.id == selectedPieceID

        return VStack(spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: "line.3.horizontal")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(.white.opacity(0.35))

                Text("#\(index + 1)")
                    .font(.system(size: 12, weight: .bold, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.4))
                    .frame(width: 28, alignment: .leading)

                Image(systemName: iconName(for: piece.shape))
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(pieceColor(for: piece))

                VStack(alignment: .leading, spacing: 2) {
                    Text(title(for: piece.shape))
                        .font(.system(size: 13, weight: .semibold, design: .rounded))
                    HStack(spacing: 6) {
                        Text(subtitle(for: piece))
                            .font(.system(size: 11))
                            .foregroundStyle(.white.opacity(0.5))

                        ForEach(bermSides(onPiece: index), id: \.self) { side in
                            Text("BERM \(side == .left ? "L" : "R")")
                                .font(.system(size: 9, weight: .heavy, design: .monospaced))
                                .padding(.horizontal, 4)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(Color.purple.opacity(0.35)))
                                .foregroundStyle(Color(red: 0.9, green: 0.5, blue: 1.0))
                        }

                        if let warble = piece.warble {
                            switch warble {
                            case .alternating:
                                Text("KICKERS")
                                    .font(.system(size: 9, weight: .heavy, design: .monospaced))
                                    .padding(.horizontal, 4)
                                    .padding(.vertical, 2)
                                    .background(Capsule().fill(Color.yellow.opacity(0.3)))
                                    .foregroundStyle(.yellow)
                            case let .teeth(side, _, _):
                                Text("BUNKER \(side == .left ? "L" : "R")")
                                    .font(.system(size: 9, weight: .heavy, design: .monospaced))
                                    .padding(.horizontal, 4)
                                    .padding(.vertical, 2)
                                    .background(Capsule().fill(Color.orange.opacity(0.35)))
                                    .foregroundStyle(.orange)
                            default:
                                EmptyView()
                            }
                        }

                        if let rhythm = blueprint.rhythm(onPiece: index) {
                            Text(rhythm.count == 2 ? "DOUBLE" : rhythm.count == 3 ? "TRIPLE" : "RHYTHM ×\(rhythm.count)")
                                .font(.system(size: 9, weight: .heavy, design: .monospaced))
                                .padding(.horizontal, 4)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(RailShapeEditor.mint.opacity(0.25)))
                                .foregroundStyle(RailShapeEditor.mint)
                        }

                        if piece.raised {
                            Text("BRIDGE")
                                .font(.system(size: 9, weight: .heavy, design: .monospaced))
                                .padding(.horizontal, 4)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(Color.blue.opacity(0.3)))
                                .foregroundStyle(.cyan)
                        }
                    }
                }

                Spacer()

                // Move / Delete controls
                Button {
                    movePiece(from: index, to: max(0, index - 1))
                } label: {
                    Image(systemName: "chevron.up")
                        .font(.system(size: 10, weight: .bold))
                }
                .disabled(index == 0)

                Button {
                    movePiece(from: index, to: min(blueprint.pieces.count - 1, index + 1))
                } label: {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 10, weight: .bold))
                }
                .disabled(index == blueprint.pieces.count - 1)

                Button {
                    deletePiece(at: index)
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 11))
                        .foregroundStyle(.red.opacity(0.8))
                }
            }
            // Hold the header and drag it onto another piece to put it there.
            .contentShape(Rectangle())
            .draggable(piece.id.uuidString) {
                Label(title(for: piece.shape), systemImage: iconName(for: piece.shape))
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color.cyan.opacity(0.3)))
            }

            if isSelected {
                pieceInspector(piece: piece)
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(isSelected ? Color.white.opacity(0.08) : Color.white.opacity(0.03))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(isSelected ? Color.cyan.opacity(0.5) : Color.white.opacity(0.08), lineWidth: 1)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(Color.cyan, lineWidth: 3)
                .opacity(dropTargetID == piece.id ? 1 : 0)
        )
        .dropDestination(for: String.self) { ids, _ in
            dropPiece(ids.first, onto: index)
        } isTargeted: { over in
            if over {
                dropTargetID = piece.id
            } else if dropTargetID == piece.id {
                dropTargetID = nil
            }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            withAnimation(.easeInOut(duration: 0.15)) {
                selectedPieceID = isSelected ? nil : piece.id
            }
        }
    }

    // MARK: - Detailed Piece Inspector

    private func pieceInspector(piece: TrackBlueprint.Piece) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Divider().background(Color.white.opacity(0.1))

            // Piece Shape Configuration
            switch piece.shape {
            case let .straight(len):
                HStack {
                    Text("Length:")
                        .font(.system(size: 12))
                        .frame(width: 70, alignment: .leading)
                    Slider(value: Binding(
                        get: { len },
                        set: { length in update(piece.id) { $0.shape = .straight(round(length * 20) / 20) } }
                    ), in: 0.2 ... 5.0)
                    Text(String(format: "%.2f", len))
                        .font(.system(size: 11, design: .monospaced))
                        .frame(width: 40)
                }
            case .flex:
                HStack {
                    Text("Type:")
                        .font(.system(size: 12))
                        .frame(width: 70, alignment: .leading)
                    Text("Flex Straight (auto-solved loop closure)")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.cyan)
                }
            case let .arc(radius, degrees):
                VStack(spacing: 8) {
                    HStack {
                        Text("Degrees:")
                            .font(.system(size: 12))
                            .frame(width: 70, alignment: .leading)
                        Slider(value: Binding(
                            get: { abs(degrees) },
                            set: { turn in
                                let sign = degrees >= 0 ? 1.0 : -1.0
                                update(piece.id) { $0.shape = .arc(radius: radius, degrees: sign * round(turn / 5) * 5) }
                            }
                        ), in: 15 ... 180, step: 5)
                        Text("\(Int(abs(degrees)))°")
                            .font(.system(size: 11, design: .monospaced))
                            .frame(width: 40)
                    }
                    HStack {
                        Text("Radius:")
                            .font(.system(size: 12))
                            .frame(width: 70, alignment: .leading)
                        Slider(value: Binding(
                            get: { radius },
                            set: { size in
                                update(piece.id) { $0.shape = .arc(radius: round(size * 20) / 20, degrees: degrees) }
                            }
                        ), in: 0.4 ... 3.0)
                        Text(String(format: "%.2f", radius))
                            .font(.system(size: 11, design: .monospaced))
                            .frame(width: 40)
                    }
                }
            case let .hairpin(left):
                HStack {
                    Text("Turn:")
                        .font(.system(size: 12))
                        .frame(width: 70, alignment: .leading)
                    Picker("Turn", selection: Binding(
                        get: { left },
                        set: { turn in update(piece.id) { $0.shape = .hairpin(left: turn) } }
                    )) {
                        Text("Left").tag(true)
                        Text("Right").tag(false)
                    }
                    .pickerStyle(.segmented)
                }
                Text("180° round one thin wall, the outside is one wide berm that sweeps you round. Width sets both lanes.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            case let .bankTurn(left):
                HStack {
                    Text("Turn:")
                        .font(.system(size: 12))
                        .frame(width: 70, alignment: .leading)
                    Picker("Turn", selection: Binding(
                        get: { left },
                        set: { turn in update(piece.id) { $0.shape = .bankTurn(left: turn) } }
                    )) {
                        Text("Left").tag(true)
                        Text("Right").tag(false)
                    }
                    .pickerStyle(.segmented)
                }
                Text("A hairpin whose way in is banked: the bank swings your nose up it and shoves the hull toward the exit. Width sets both lanes.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }

            // Width Slider
            HStack {
                Text("Width:")
                    .font(.system(size: 12))
                    .frame(width: 70, alignment: .leading)
                Slider(value: Binding(
                    get: { piece.halfWidth },
                    set: { width in update(piece.id) { $0.halfWidth = round(width * 50) / 50 } }
                ), in: 0.25 ... 4.0)
                Text(String(format: "%.2f", piece.halfWidth))
                    .font(.system(size: 11, design: .monospaced))
                    .frame(width: 40)
            }

            // Warble Selector (berms are painted on the map)
            HStack(spacing: 8) {
                Text("Rail:")
                    .font(.system(size: 12))
                    .frame(width: 70, alignment: .leading)

                Button("None") {
                    update(piece.id) { $0.warble = nil }
                }
                .buttonStyle(.bordered)
                .tint(piece.warble == nil ? .cyan : .white.opacity(0.3))

                Button("Left Bunker") {
                    update(piece.id) { $0.warble = .teeth(side: .left, spacing: 0.35, depth: 0.06) }
                }
                .buttonStyle(.bordered)
                .tint(isTeethSide(piece.warble, .left) ? .orange : .white.opacity(0.3))

                Button("Right Bunker") {
                    update(piece.id) { $0.warble = .teeth(side: .right, spacing: 0.35, depth: 0.06) }
                }
                .buttonStyle(.bordered)
                .tint(isTeethSide(piece.warble, .right) ? .orange : .white.opacity(0.3))

                Button("Kickers") {
                    update(piece.id) { $0.warble = .alternating(wavelength: 0.9, depth: 0.04) }
                }
                .buttonStyle(.bordered)
                .tint(isKickers(piece.warble) ? .yellow : .white.opacity(0.3))
            }
            .font(.system(size: 11))

            rhythmControls(piece: piece)

            // Bridge Toggle
            Toggle("Elevated Bridge Section", isOn: Binding(
                get: { piece.raised },
                set: { raised in update(piece.id) { $0.raised = raised } }
            ))
            .font(.system(size: 12))
        }
        .padding(.top, 4)
    }

    private func legendItem(_ colour: Color, _ label: String, _ count: Int) -> some View {
        HStack(spacing: 4) {
            Circle().fill(colour).frame(width: 8, height: 8)
            Text("\(label) (\(count))")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.white.opacity(0.8))
                .lineLimit(1)
        }
    }

    // MARK: - Rhythm (doubles and triples)

    /// Pockets bulged out of alternating rails along this piece, each a
    /// berm: carry one, hop to the next. Live to its sliders.
    @ViewBuilder
    private func rhythmControls(piece: TrackBlueprint.Piece) -> some View {
        if let index = blueprint.pieces.firstIndex(where: { $0.id == piece.id }) {
            if let slot = blueprint.rhythms.firstIndex(where: { $0.touches(piece: index) }) {
                let rhythm = blueprint.rhythms[slot]
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Text("Rhythm:")
                            .font(.system(size: 12))
                            .frame(width: 70, alignment: .leading)
                        Picker("Pockets", selection: Binding(
                            get: { rhythm.count },
                            set: { count in
                                guard let track = solvedTrack else { return }
                                updateRhythm(slot) { $0 = track.resizing($0, to: count) }
                            }
                        )) {
                            Text("Double").tag(2)
                            Text("Triple").tag(3)
                            Text("Quad").tag(4)
                        }
                        .pickerStyle(.segmented)
                        .frame(maxWidth: 220)
                        .disabled(solvedTrack == nil)
                        Button {
                            blueprint.rhythms.remove(at: slot)
                        } label: {
                            Image(systemName: "trash").font(.system(size: 11))
                        }
                        .buttonStyle(.bordered)
                        .tint(.red.opacity(0.8))
                        .accessibilityLabel("Remove rhythm")
                    }
                    Text("Drag its pins with the map's Jumps tool to space them anywhere on the lap.")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                    HStack(spacing: 8) {
                        Text("First:")
                            .font(.system(size: 12))
                            .frame(width: 70, alignment: .leading)
                        Picker("First pocket", selection: Binding(
                            get: { rhythm.startSide },
                            set: { side in updateRhythm(slot) { $0.startSide = side } }
                        )) {
                            Text("Left").tag(RailSide.left)
                            Text("Right").tag(RailSide.right)
                        }
                        .pickerStyle(.segmented)
                        .frame(maxWidth: 140)
                        Toggle("One wall", isOn: Binding(
                            get: { rhythm.oneWall },
                            set: { on in updateRhythm(slot) { $0.oneWall = on } }
                        ))
                        .font(.system(size: 12))
                        .frame(maxWidth: 130)
                        Toggle("Berms", isOn: Binding(
                            get: { rhythm.bermed },
                            set: { on in updateRhythm(slot) { $0.bermed = on } }
                        ))
                        .font(.system(size: 12))
                        .frame(maxWidth: 110)
                        Toggle("Chicane", isOn: Binding(
                            get: { rhythm.chicane > 0 },
                            set: { on in updateRhythm(slot) { $0.chicane = on ? 0.8 : 0 } }
                        ))
                        .font(.system(size: 12))
                        .frame(maxWidth: 130)
                    }
                    rhythmSlider("Depth", value: Binding(
                        get: { rhythm.depth },
                        set: { depth in updateRhythm(slot) { $0.depth = (depth * 100).rounded() / 100 } }
                    ), in: 0.05 ... 0.6)
                    rhythmSlider("Width", value: Binding(
                        get: { rhythm.width },
                        set: { width in updateRhythm(slot) { $0.width = (width * 20).rounded() / 20 } }
                    ), in: 0.3 ... 4)
                    if rhythm.chicane > 0 {
                        rhythmSlider("Chicane", value: Binding(
                            get: { rhythm.chicane },
                            set: { share in updateRhythm(slot) { $0.chicane = (share * 20).rounded() / 20 } }
                        ), in: 0.05 ... 1, percent: true)
                    }
                    rhythmSlider("Toss", value: Binding(
                        get: { rhythm.toss },
                        set: { toss in updateRhythm(slot) { $0.toss = (toss * 20).rounded() / 20 } }
                    ), in: 0 ... 1, percent: true)
                }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 8).fill(RailShapeEditor.mint.opacity(0.08)))
            } else {
                HStack(spacing: 8) {
                    Text("Rhythm:")
                        .font(.system(size: 12))
                        .frame(width: 70, alignment: .leading)
                    ForEach([(2, "Add Double"), (3, "Add Triple"), (4, "Add Quad")], id: \.0) { count, title in
                        Button(title) {
                            var rhythm = TrackBlueprint.Rhythm(piece: index, count: count)
                            rhythm.ensureThrowAims()
                            blueprint.rhythms.append(rhythm)
                        }
                        .buttonStyle(.bordered)
                        .tint(RailShapeEditor.mint)
                    }
                }
                .font(.system(size: 11))
            }
        }
    }

    private func rhythmSlider(_ label: String, value: Binding<Double>, in range: ClosedRange<Double>, percent: Bool = false) -> some View {
        HStack {
            Text("\(label):")
                .font(.system(size: 12))
                .frame(width: 70, alignment: .leading)
            Slider(value: value, in: range)
                .tint(RailShapeEditor.mint)
            Text(percent ? "\(Int((value.wrappedValue * 100).rounded()))%" : String(format: "%.2f", value.wrappedValue))
                .font(.system(size: 11, design: .monospaced))
                .frame(width: 40)
        }
    }

    private func updateRhythm(_ slot: Int, _ change: (inout TrackBlueprint.Rhythm) -> Void) {
        guard blueprint.rhythms.indices.contains(slot) else { return }
        change(&blueprint.rhythms[slot])
    }

    // MARK: - Actions & Helpers

    /// Edits a piece found by id when the edit runs, not by the row it was
    /// drawn in: SwiftUI can still read or fire a deleted row's controls
    /// after the list has shrunk, and a stale index there is out of range.
    private func update(_ id: UUID, _ change: (inout TrackBlueprint.Piece) -> Void) {
        guard let index = blueprint.pieces.firstIndex(where: { $0.id == id }) else { return }
        change(&blueprint.pieces[index])
    }

    private var bermCount: Int {
        blueprint.berms.count
    }

    /// The rails a painted berm runs along anywhere on this piece.
    private func bermSides(onPiece index: Int) -> [RailSide] {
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

    private var bunkerCount: Int {
        blueprint.pieces.filter {
            if case .teeth = $0.warble { return true }
            return false
        }.count
    }

    /// A berm painted round the outside of every corner.
    private func equipBermsEverywhere() {
        for i in blueprint.pieces.indices {
            guard case let .arc(_, deg) = blueprint.pieces[i].shape, deg != 0 else { continue }
            // Left turn: outside wall is right.
            let stretch = TrackBlueprint.BermStretch(
                side: deg > 0 ? .right : .left,
                from: .init(piece: i, along: 0),
                to: .init(piece: i, along: 1)
            )
            if !blueprint.berms.contains(stretch) {
                blueprint.berms.append(stretch)
            }
        }
    }

    private func equipInsideBunkers() {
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

    private func clearAllBerms() {
        blueprint.berms = []
    }

    private func isTeethSide(_ warble: TrackBlueprint.Warble?, _ side: RailSide) -> Bool {
        if case let .teeth(s, _, _) = warble, s == side { return true }
        return false
    }

    private func isKickers(_ warble: TrackBlueprint.Warble?) -> Bool {
        if case .alternating = warble { return true }
        return false
    }

    private var selectedIndex: Int? {
        blueprint.pieces.firstIndex { $0.id == selectedPieceID }
    }

    /// In after the selected piece, or on the end with nothing selected.
    private func addPiece(_ piece: TrackBlueprint.Piece) {
        blueprint.insertPiece(piece, at: selectedIndex.map { $0 + 1 } ?? blueprint.pieces.count)
        selectedPieceID = piece.id
    }

    /// A dragged piece takes the place of the one it was dropped on.
    private func dropPiece(_ id: String?, onto index: Int) -> Bool {
        dropTargetID = nil
        guard let id, let from = blueprint.pieces.firstIndex(where: { $0.id.uuidString == id }) else { return false }
        if from != index {
            withAnimation(.easeInOut(duration: 0.2)) { movePiece(from: from, to: index) }
        }
        return true
    }

    private func deletePiece(at index: Int) {
        guard blueprint.pieces.count > 1 else { return }
        let removed = blueprint.pieces[index].id
        // Takes the piece's handles with it and cuts its berms back.
        blueprint.removePiece(at: index)
        if selectedPieceID == removed {
            selectedPieceID = blueprint.pieces.first?.id
        }
    }

    private func movePiece(from: Int, to: Int) {
        blueprint.movePiece(from: from, to: to)
    }

    private func saveCurrentBlueprint() {
        // The store hands back what it actually stored, id included, so the
        // editor and the race both point at the saved track.
        blueprint = CustomTrackStore.shared.save(blueprint: blueprint)
        tuning.trackID = blueprint.id
    }

    /// The track as a file for `WARBLECore/Tracks`: a fork of a built-in
    /// goes back under the built-in's own id and name.
    private func exportTrack() {
        do {
            exportFile = TrackFile(data: try TrackCatalog.exportData(blueprint))
            exporting = true
        } catch {
            exportError = error.localizedDescription
        }
    }

    private func testDrive() {
        saveCurrentBlueprint()
        dismiss()
        onTestDrive()
    }

    private func loadTemplate(_ template: TrackBlueprint) {
        // Handles, berms and the way home come along with the pieces.
        blueprint = Self.prepared(CustomTrackStore.forked(template))
        selectedPieceID = blueprint.pieces.first?.id
    }

    private func iconName(for shape: TrackBlueprint.Shape) -> String {
        switch shape {
        case .straight: return "arrow.up"
        case .flex: return "arrow.up.and.line.horizontal.and.arrow.down"
        case let .arc(_, deg) where deg >= 0: return "arrow.turn.up.left"
        case .arc: return "arrow.turn.up.right"
        case let .hairpin(left): return left ? "arrow.uturn.left" : "arrow.uturn.right"
        case let .bankTurn(left): return left ? "arrow.uturn.left.circle" : "arrow.uturn.right.circle"
        }
    }

    private func pieceColor(for piece: TrackBlueprint.Piece) -> Color {
        if case .flex = piece.shape { return Color.cyan }
        return Color.white.opacity(0.8)
    }

    private func title(for shape: TrackBlueprint.Shape) -> String {
        switch shape {
        case let .straight(len): return "Straight \(String(format: "%.2f", len))"
        case .flex: return "Flex Straight"
        case let .arc(r, deg): return "\(deg >= 0 ? "Left" : "Right") \(Int(abs(deg)))° (r=\(String(format: "%.2f", r)))"
        case let .hairpin(left): return "\(left ? "Left" : "Right") Hairpin"
        case let .bankTurn(left): return "\(left ? "Left" : "Right") Bank Turn"
        }
    }

    private func subtitle(for piece: TrackBlueprint.Piece) -> String {
        "w: \(String(format: "%.2f", piece.halfWidth))"
    }
}

/// A track as a JSON file, for the exporter.
struct TrackFile: FileDocument {
    static let readableContentTypes: [UTType] = [.json]

    let data: Data

    init(data: Data) {
        self.data = data
    }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else {
            throw CocoaError(.fileReadCorruptFile)
        }
        self.data = data
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

/// A track that will not close, drawn as far as it goes: the pieces laid
/// end to end, flex straights dashed, and a red gap from where the road
/// stops back to the start line -- so the pilot can see what to fix
/// rather than work it out. Tap a piece to select it.
private struct OpenLoopSketch: View {
    let blueprint: TrackBlueprint
    @Binding var selectedPieceID: UUID?

    var body: some View {
        let sketch = TrackGeometry.sketch(blueprint: blueprint)
        GeometryReader { proxy in
            let fit = Fit(sketch: sketch, size: proxy.size)
            Canvas { context, _ in
                for (index, piece) in sketch.pieces.enumerated() {
                    var path = Path()
                    path.addLines(piece.points.map(fit.screen))
                    let selected = blueprint.pieces.indices.contains(index) && blueprint.pieces[index].id == selectedPieceID
                    let width = max(3, CGFloat(piece.halfWidth * 2 * fit.scale))
                    context.stroke(path, with: .color(selected ? .cyan.opacity(0.55) : .white.opacity(0.16)),
                                   style: StrokeStyle(lineWidth: width, lineCap: .butt, lineJoin: .round))
                    context.stroke(path, with: .color(piece.isFlex ? .yellow.opacity(0.9) : .white.opacity(0.7)),
                                   style: StrokeStyle(lineWidth: 1.5, lineCap: .round, dash: piece.isFlex ? [5, 4] : []))
                }
                var gap = Path()
                gap.move(to: fit.screen(sketch.end))
                gap.addLine(to: fit.screen(.zero))
                context.stroke(gap, with: .color(.red), style: StrokeStyle(lineWidth: 2.5, lineCap: .round, dash: [6, 5]))
                let start = fit.screen(.zero)
                context.fill(Path(ellipseIn: CGRect(x: start.x - 6, y: start.y - 6, width: 12, height: 12)), with: .color(.green))
                let end = fit.screen(sketch.end)
                context.fill(Path(ellipseIn: CGRect(x: end.x - 6, y: end.y - 6, width: 12, height: 12)), with: .color(.red))
            }
            .contentShape(Rectangle())
            .onTapGesture { location in
                var best: (index: Int, distance: CGFloat)?
                for (index, piece) in sketch.pieces.enumerated() {
                    for point in piece.points {
                        let screen = fit.screen(point)
                        let distance = hypot(screen.x - location.x, screen.y - location.y)
                        if distance < (best?.distance ?? 44) { best = (index, distance) }
                    }
                }
                if let best, blueprint.pieces.indices.contains(best.index) {
                    selectedPieceID = blueprint.pieces[best.index].id
                }
            }
        }
    }

    /// The whole sketch, gap included, fitted to the pane with y up.
    private struct Fit {
        let scale: Double
        let centre: SIMD2<Double>
        let middle: CGPoint

        init(sketch: (pieces: [TrackGeometry.SketchPiece], end: SIMD2<Double>), size: CGSize) {
            var low = SIMD2<Double>(0, 0)
            var high = SIMD2<Double>(0, 0)
            for piece in sketch.pieces {
                for point in piece.points {
                    low = simd_min(low, point - piece.halfWidth)
                    high = simd_max(high, point + piece.halfWidth)
                }
            }
            low = simd_min(low, sketch.end)
            high = simd_max(high, sketch.end)
            let span = simd_max(high - low, SIMD2(0.5, 0.5))
            // Room for the tool bar on top and the legend underneath.
            let room = CGSize(width: max(40, size.width - 40), height: max(40, size.height - 170))
            scale = min(Double(room.width) / span.x, Double(room.height) / span.y)
            centre = (low + high) / 2
            middle = CGPoint(x: size.width / 2, y: size.height / 2 - 10)
        }

        func screen(_ point: SIMD2<Double>) -> CGPoint {
            CGPoint(x: middle.x + CGFloat((point.x - centre.x) * scale),
                    y: middle.y - CGFloat((point.y - centre.y) * scale))
        }
    }
}
