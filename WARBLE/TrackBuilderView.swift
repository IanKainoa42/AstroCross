import SwiftUI
import WARBLECore

/// Interactive in-game track authoring tool for AstroCross.
/// Allows building circuits piece-by-piece, equipping banked Gravity Berms,
/// adjusting widths and apexes, and test-driving live.
public struct TrackBuilderView: View {
    @Bindable var tuning: TrackTuningStore
    var onTestDrive: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var blueprint: TrackBlueprint
    @State private var selectedPieceID: UUID?
    @State private var showTemplates = false
    @State private var saveConfirmation = false

    public init(tuning: TrackTuningStore, onTestDrive: @escaping () -> Void) {
        self.tuning = tuning
        self.onTestDrive = onTestDrive
        let seed = TrackCatalog.blueprint(id: tuning.trackID) ?? CustomTrackStore.shared.customTracks.first ?? TrackCatalog.blueprint(id: "iansmaze") ?? CustomTrackStore.sampleCustomCircuit
        // Editing a stock track forks it: saving onto a built-in's id would
        // leave the built-in winning every lookup and the edits unraceable.
        let initial = TrackCatalog.isBuiltIn(id: seed.id) ? CustomTrackStore.forked(seed) : seed
        _blueprint = State(initialValue: initial)
        _selectedPieceID = State(initialValue: initial.pieces.first?.id)
    }

    private var validationError: String? {
        TrackGeometry.validate(blueprint: blueprint)
    }

    private var solvedTrack: TrackGeometry? {
        guard validationError == nil else { return nil }
        return TrackGeometry(blueprint: blueprint)
    }

    public var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider().background(Color.white.opacity(0.15))

            GeometryReader { proxy in
                if proxy.size.width > 700 {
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
        .alert("Track Saved", isPresented: $saveConfirmation) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("\"\(blueprint.name)\" is saved to your custom tracks and ready to race.")
        }
        .confirmationDialog("Preset Track Templates", isPresented: $showTemplates) {
            Button("Ian's Maze (Full Berms Everywhere)") {
                loadTemplate(id: "iansmaze")
            }
            Button("Berm Odyssey (Continuous Banking)") {
                blueprint = CustomTrackStore.sampleCustomCircuit
                selectedPieceID = blueprint.pieces.first?.id
            }
            Button("Omega Circuit") {
                loadTemplate(id: "omega")
            }
            Button("Kidney Circuit") {
                loadTemplate(id: "kidney")
            }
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
                Text("\(blueprint.pieces.count) pieces · ID: \(blueprint.id)")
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
                    Text(String(format: "Closed · %.0fm · %d Berms", track.totalLength * 100, bermCount))
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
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
                TrackOutlineView(track: track, tint: .cyan)
                    .padding(24)
            } else {
                VStack(spacing: 12) {
                    Image(systemName: "point.topleft.down.to.point.bottomright.curvepath")
                        .font(.system(size: 40))
                        .foregroundStyle(.orange.opacity(0.8))
                    Text("Loop Not Closed")
                        .font(.system(size: 16, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                    if let err = validationError {
                        Text(err)
                            .font(.system(size: 12))
                            .foregroundStyle(.white.opacity(0.6))
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 32)
                    }
                    Text("Tip: AstroCross tracks require exactly two non-parallel flex straights and 360° of total turns.")
                        .font(.system(size: 11))
                        .foregroundStyle(.cyan.opacity(0.8))
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 24)
                }
            }

            // Berm & Bunker Legend Overlay
            VStack {
                Spacer()
                HStack(spacing: 14) {
                    HStack(spacing: 4) {
                        Circle().fill(Color(red: 0.82, green: 0.35, blue: 1.0)).frame(width: 8, height: 8)
                        Text("Outside Berms (\(bermCount))")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.white.opacity(0.8))
                    }
                    HStack(spacing: 4) {
                        Circle().fill(Color.orange).frame(width: 8, height: 8)
                        Text("Inside Bunkers (\(bunkerCount))")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.white.opacity(0.8))
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .background(Capsule().fill(Color.black.opacity(0.75)))
                .padding(.bottom, 12)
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
                    Button("Left Turn 90° (Outside Right Berm)") { addPiece(.left(1.2, 90, 0.45, .berm(side: .right, depth: 0.08))) }
                    Button("Right Turn 90° (Outside Left Berm)") { addPiece(.right(1.2, 90, 0.45, .berm(side: .left, depth: 0.08))) }
                    Button("Left Turn 90° (Inside Left Bunker)") { addPiece(.left(1.2, 90, 0.45, .teeth(side: .left, spacing: 0.35, depth: 0.06))) }
                    Button("Right Turn 90° (Inside Right Bunker)") { addPiece(.right(1.2, 90, 0.45, .teeth(side: .right, spacing: 0.35, depth: 0.06))) }
                    Button("Left Turn 45°") { addPiece(.left(1.2, 45, 0.45)) }
                    Button("Right Turn 45°") { addPiece(.right(1.2, 45, 0.45)) }
                } label: {
                    Label("Add Piece", systemImage: "plus.circle.fill")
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
            ScrollView {
                VStack(spacing: 12) {
                    ForEach(Array(blueprint.pieces.enumerated()), id: \.element.id) { index, piece in
                        pieceRow(index: index, piece: piece)
                    }
                }
                .padding(16)
            }
        }
    }

    // MARK: - Piece Row & Inspector

    private func pieceRow(index: Int, piece: TrackBlueprint.Piece) -> some View {
        let isSelected = piece.id == selectedPieceID

        return VStack(spacing: 10) {
            HStack(spacing: 10) {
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

                        if let warble = piece.warble {
                            switch warble {
                            case let .berm(side, depth):
                                Text("BERM \(side == .left ? "L" : "R") (\(String(format: "%.2f", depth)))")
                                    .font(.system(size: 9, weight: .heavy, design: .monospaced))
                                    .padding(.horizontal, 4)
                                    .padding(.vertical, 2)
                                    .background(Capsule().fill(Color.purple.opacity(0.35)))
                                    .foregroundStyle(Color(red: 0.9, green: 0.5, blue: 1.0))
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

                // Quick Berm cycle button
                Button {
                    cycleBerm(at: index)
                } label: {
                    Image(systemName: bermIcon(for: piece.warble))
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(piece.warble != nil ? Color.purple : Color.white.opacity(0.3))
                        .padding(6)
                        .background(Circle().fill(Color.white.opacity(0.08)))
                }
                .buttonStyle(.plain)
                .help("Toggle Gravity Berm on this corner")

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

            if isSelected {
                pieceInspector(index: index, piece: piece)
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
        .contentShape(Rectangle())
        .onTapGesture {
            withAnimation(.easeInOut(duration: 0.15)) {
                selectedPieceID = isSelected ? nil : piece.id
            }
        }
    }

    // MARK: - Detailed Piece Inspector

    private func pieceInspector(index: Int, piece: TrackBlueprint.Piece) -> some View {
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
                        set: { blueprint.pieces[index].shape = .straight(round($0 * 20) / 20) }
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
                            set: {
                                let sign = degrees >= 0 ? 1.0 : -1.0
                                blueprint.pieces[index].shape = .arc(radius: radius, degrees: sign * round($0 / 5) * 5)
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
                            set: {
                                blueprint.pieces[index].shape = .arc(radius: round($0 * 20) / 20, degrees: degrees)
                            }
                        ), in: 0.4 ... 3.0)
                        Text(String(format: "%.2f", radius))
                            .font(.system(size: 11, design: .monospaced))
                            .frame(width: 40)
                    }
                }
            }

            // Width Slider
            HStack {
                Text("Width:")
                    .font(.system(size: 12))
                    .frame(width: 70, alignment: .leading)
                Slider(value: Binding(
                    get: { blueprint.pieces[index].halfWidth },
                    set: { blueprint.pieces[index].halfWidth = round($0 * 50) / 50 }
                ), in: 0.25 ... 1.0)
                Text(String(format: "%.2f", blueprint.pieces[index].halfWidth))
                    .font(.system(size: 11, design: .monospaced))
                    .frame(width: 40)
            }

            // Warble / Berm Selector
            HStack(spacing: 8) {
                Text("Berm:")
                    .font(.system(size: 12))
                    .frame(width: 70, alignment: .leading)

                Button("None") {
                    blueprint.pieces[index].warble = nil
                }
                .buttonStyle(.bordered)
                .tint(piece.warble == nil ? .cyan : .white.opacity(0.3))

                Button("Left Berm") {
                    blueprint.pieces[index].warble = .berm(side: .left, depth: 0.08)
                }
                .buttonStyle(.bordered)
                .tint(isBermSide(piece.warble, .left) ? .purple : .white.opacity(0.3))

                Button("Right Berm") {
                    blueprint.pieces[index].warble = .berm(side: .right, depth: 0.08)
                }
                .buttonStyle(.bordered)
                .tint(isBermSide(piece.warble, .right) ? .purple : .white.opacity(0.3))

                Button("Left Bunker") {
                    blueprint.pieces[index].warble = .teeth(side: .left, spacing: 0.35, depth: 0.06)
                }
                .buttonStyle(.bordered)
                .tint(isTeethSide(piece.warble, .left) ? .orange : .white.opacity(0.3))

                Button("Right Bunker") {
                    blueprint.pieces[index].warble = .teeth(side: .right, spacing: 0.35, depth: 0.06)
                }
                .buttonStyle(.bordered)
                .tint(isTeethSide(piece.warble, .right) ? .orange : .white.opacity(0.3))

                Button("Kickers") {
                    blueprint.pieces[index].warble = .alternating(wavelength: 0.9, depth: 0.04)
                }
                .buttonStyle(.bordered)
                .tint(isKickers(piece.warble) ? .yellow : .white.opacity(0.3))
            }
            .font(.system(size: 11))

            // Bridge Toggle
            Toggle("Elevated Bridge Section", isOn: Binding(
                get: { blueprint.pieces[index].raised },
                set: { blueprint.pieces[index].raised = $0 }
            ))
            .font(.system(size: 12))
        }
        .padding(.top, 4)
    }

    // MARK: - Actions & Helpers

    private var bermCount: Int {
        blueprint.pieces.filter {
            if case .berm = $0.warble { return true }
            return false
        }.count
    }

    private var bunkerCount: Int {
        blueprint.pieces.filter {
            if case .teeth = $0.warble { return true }
            return false
        }.count
    }

    private func equipBermsEverywhere() {
        for i in blueprint.pieces.indices {
            switch blueprint.pieces[i].shape {
            case let .arc(_, deg) where deg > 0:
                // Left turn: outside wall is right
                blueprint.pieces[i].warble = .berm(side: .right, depth: 0.08)
            case let .arc(_, deg) where deg < 0:
                // Right turn: outside wall is left
                blueprint.pieces[i].warble = .berm(side: .left, depth: 0.08)
            default:
                break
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
        for i in blueprint.pieces.indices {
            if case .berm = blueprint.pieces[i].warble {
                blueprint.pieces[i].warble = nil
            }
        }
    }

    private func cycleBerm(at index: Int) {
        let current = blueprint.pieces[index].warble
        switch current {
        case .berm(side: .left, _):
            blueprint.pieces[index].warble = .berm(side: .right, depth: 0.08)
        case .berm(side: .right, _):
            blueprint.pieces[index].warble = nil
        default:
            // Match turn direction if arc: outside wall
            if case let .arc(_, deg) = blueprint.pieces[index].shape, deg < 0 {
                blueprint.pieces[index].warble = .berm(side: .left, depth: 0.08)
            } else {
                blueprint.pieces[index].warble = .berm(side: .right, depth: 0.08)
            }
        }
    }

    private func isBermSide(_ warble: TrackBlueprint.Warble?, _ side: RailSide) -> Bool {
        if case let .berm(s, _) = warble, s == side { return true }
        return false
    }

    private func isTeethSide(_ warble: TrackBlueprint.Warble?, _ side: RailSide) -> Bool {
        if case let .teeth(s, _, _) = warble, s == side { return true }
        return false
    }

    private func isKickers(_ warble: TrackBlueprint.Warble?) -> Bool {
        if case .alternating = warble { return true }
        return false
    }

    private func addPiece(_ piece: TrackBlueprint.Piece) {
        blueprint.pieces.append(piece)
        selectedPieceID = piece.id
    }

    private func deletePiece(at index: Int) {
        guard blueprint.pieces.count > 1 else { return }
        let removed = blueprint.pieces.remove(at: index)
        if selectedPieceID == removed.id {
            selectedPieceID = blueprint.pieces.first?.id
        }
    }

    private func movePiece(from: Int, to: Int) {
        let piece = blueprint.pieces.remove(at: from)
        blueprint.pieces.insert(piece, at: to)
    }

    private func saveCurrentBlueprint() {
        // The store hands back what it actually stored, id included, so the
        // editor and the race both point at the saved track.
        blueprint = CustomTrackStore.shared.save(blueprint: blueprint)
        tuning.trackID = blueprint.id
    }

    private func testDrive() {
        saveCurrentBlueprint()
        dismiss()
        onTestDrive()
    }

    private func loadTemplate(id: String) {
        if let bp = TrackCatalog.blueprint(id: id) {
            blueprint = TrackBlueprint(
                id: "custom_\(id)_\(Int(Date().timeIntervalSince1970))",
                name: "\(bp.name) (Custom)",
                blurb: bp.blurb,
                pieces: bp.pieces
            )
            selectedPieceID = blueprint.pieces.first?.id
        }
    }

    private func iconName(for shape: TrackBlueprint.Shape) -> String {
        switch shape {
        case .straight: return "arrow.up"
        case .flex: return "arrow.up.and.line.horizontal.and.arrow.down"
        case let .arc(_, deg) where deg >= 0: return "arrow.turn.up.left"
        case .arc: return "arrow.turn.up.right"
        }
    }

    private func pieceColor(for piece: TrackBlueprint.Piece) -> Color {
        if case .berm = piece.warble { return Color.purple }
        if case .flex = piece.shape { return Color.cyan }
        return Color.white.opacity(0.8)
    }

    private func bermIcon(for warble: TrackBlueprint.Warble?) -> String {
        if case .berm = warble { return "shield.lefthalf.filled" }
        return "shield"
    }

    private func title(for shape: TrackBlueprint.Shape) -> String {
        switch shape {
        case let .straight(len): return "Straight \(String(format: "%.2f", len))"
        case .flex: return "Flex Straight"
        case let .arc(r, deg): return "\(deg >= 0 ? "Left" : "Right") \(Int(abs(deg)))° (r=\(String(format: "%.2f", r)))"
        }
    }

    private func subtitle(for piece: TrackBlueprint.Piece) -> String {
        "w: \(String(format: "%.2f", piece.halfWidth))"
    }
}
