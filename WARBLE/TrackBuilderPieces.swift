import SwiftUI
import WARBLECore

/// The builder's list: the jumps on the lap, then every piece with its
/// inspector.
extension TrackBuilderView {
    // MARK: - Course jumps

    var jumpsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Jumps on lap")
                .font(.display(13))
                .foregroundStyle(RailShapeEditor.mint)
            Text("Pins may sit anywhere on the track. Select one to edit on the map.")
                .font(.text(10))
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
                                .font(.display(12))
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

    func jumpSummary(_ rhythm: TrackBlueprint.Rhythm, index: Int) -> String {
        let kind = rhythm.count == 2 ? "Double" : rhythm.count == 3 ? "Triple" : rhythm.count == 4 ? "Quad" : "Rhythm"
        return "Jump \(index + 1) · \(kind) · \(rhythm.count) pins"
    }

    // MARK: - Piece Row & Inspector

    func pieceRow(index: Int, piece: TrackBlueprint.Piece) -> some View {
        let isSelected = piece.id == selectedPieceID

        return VStack(spacing: 10) {
            // On a phone the list is too narrow for the name beside the buttons.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    pieceName(index: index, piece: piece).fixedSize(horizontal: true, vertical: false)
                    Spacer()
                    pieceButtons(index: index, piece: piece)
                }
                VStack(alignment: .leading, spacing: 6) {
                    pieceName(index: index, piece: piece)
                    HStack {
                        Spacer()
                        pieceButtons(index: index, piece: piece)
                    }
                }
            }
            // Hold the header and drag it onto another piece to put it there.
            .contentShape(Rectangle())
            .draggable(piece.id.uuidString) {
                Label(title(for: piece.shape), systemImage: iconName(for: piece.shape))
                    .font(.display(13))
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

    private func pieceName(index: Int, piece: TrackBlueprint.Piece) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "line.3.horizontal")
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(.white.opacity(0.35))

            Text("#\(index + 1)")
                .font(.figure(12))
                .foregroundStyle(.white.opacity(0.4))
                .frame(width: 28, alignment: .leading)

            Image(systemName: iconName(for: piece.shape))
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(pieceColor(for: piece))

            VStack(alignment: .leading, spacing: 2) {
                Text(title(for: piece.shape))
                    .font(.display(13))
                HStack(spacing: 6) {
                    Text(subtitle(for: piece))
                        .font(.text(11))
                        .foregroundStyle(.white.opacity(0.5))

                    ForEach(bermSides(onPiece: index), id: \.self) { side in
                        Text("BERM \(side == .left ? "L" : "R")")
                            .font(.figure(9, weight: 700))
                            .padding(.horizontal, 4)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(Color.purple.opacity(0.35)))
                            .foregroundStyle(Color(red: 0.9, green: 0.5, blue: 1.0))
                    }

                    if let sx = blueprint.supercrossRhythms.first(where: { $0.at.piece == index }) {
                        Text(sx.title.uppercased())
                            .font(.figure(9, weight: 700))
                            .padding(.horizontal, 4)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(RailShapeEditor.supercrossAmber.opacity(0.28)))
                            .foregroundStyle(RailShapeEditor.supercrossAmber)
                    }

                    if let warble = piece.warble {
                        switch warble {
                        case let .teeth(side, _, _):
                            Text("BUNKER \(side == .left ? "L" : "R")\((piece.toothStyle ?? .zigzag) == .zigzag ? "" : " · \((piece.toothStyle ?? .zigzag).title.uppercased())")")
                                .font(.figure(9, weight: 700))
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
                            .font(.figure(9, weight: 700))
                            .padding(.horizontal, 4)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(RailShapeEditor.mint.opacity(0.25)))
                            .foregroundStyle(RailShapeEditor.mint)
                    }

                    if piece.raised {
                        Text("BRIDGE")
                            .font(.figure(9, weight: 700))
                            .padding(.horizontal, 4)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(Color.blue.opacity(0.3)))
                            .foregroundStyle(.cyan)
                    }
                }
            }
        }
    }

    private func pieceButtons(index: Int, piece: TrackBlueprint.Piece) -> some View {
        // Move, duplicate and delete: big enough to hit, found by id
        // when they fire.
        HStack(spacing: 2) {
            rowButton("chevron.up", "Move piece up", enabled: index > 0) { movePiece(piece.id, by: -1) }
            rowButton("chevron.down", "Move piece down", enabled: index < blueprint.pieces.count - 1) { movePiece(piece.id, by: 1) }
            rowButton("plus.square.on.square", "Duplicate piece", enabled: blueprint.canDuplicatePiece(at: index)) { duplicatePiece(id: piece.id) }
            rowButton("trash", "Delete piece", enabled: blueprint.pieces.count > 1, tint: .red) { deletePiece(id: piece.id) }
        }
    }

    // MARK: - Detailed Piece Inspector

    func pieceInspector(piece: TrackBlueprint.Piece) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Divider().background(Color.white.opacity(0.1))

            // Piece Shape Configuration
            switch piece.shape {
            case let .straight(len):
                HStack {
                    Text("Length:")
                        .font(.text(12))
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
                        .font(.text(12))
                        .frame(width: 70, alignment: .leading)
                    Text("Flex Straight (auto-solved loop closure)")
                        .font(.text(12, .semibold))
                        .foregroundStyle(.cyan)
                }
            case let .arc(radius, degrees):
                VStack(spacing: 8) {
                    HStack {
                        Text("Degrees:")
                            .font(.text(12))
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
                            .font(.text(12))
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
                        .font(.text(12))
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
                    .font(.text(11))
                    .foregroundStyle(.secondary)
            case let .bankTurn(left):
                HStack {
                    Text("Turn:")
                        .font(.text(12))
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
                    .font(.text(11))
                    .foregroundStyle(.secondary)
            case let .split(left), let .merge(left):
                HStack {
                    Text("Road 2:")
                        .font(.text(12))
                        .frame(width: 70, alignment: .leading)
                    Picker("Road 2", selection: Binding(
                        get: { left },
                        set: { side in
                            update(piece.id) { piece in
                                if case .split = piece.shape { piece.shape = .split(left: side) } else { piece.shape = .merge(left: side) }
                            }
                        }
                    )) {
                        Text("On the left").tag(true)
                        Text("On the right").tag(false)
                    }
                    .pickerStyle(.segmented)
                }
                Text("The pieces between the two Ys are Road 1. Switch to Road 2 above the map and build it with the same pieces and tools. It finds its own way back to the Y that joins, and bridges what it crosses.")
                    .font(.text(11))
                    .foregroundStyle(.secondary)
            }

            // Width Slider
            HStack {
                Text("Width:")
                    .font(.text(12))
                    .frame(width: 70, alignment: .leading)
                Slider(value: Binding(
                    get: { piece.halfWidth },
                    set: { width in update(piece.id) { $0.halfWidth = round(width * 50) / 50 } }
                ), in: 0.25 ... 4.0)
                Text(String(format: "%.2f", piece.halfWidth))
                    .font(.system(size: 11, design: .monospaced))
                    .frame(width: 40)
            }

            if !piece.shape.isY {
            // Warble Selector (berms are painted on the map)
            HStack(spacing: 8) {
                Text("Rail:")
                    .font(.text(12))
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
            }
            .font(.text(11))

            // A guard rail down the whole piece; part of one is laid on the map.
            HStack(spacing: 8) {
                Text("Guard:")
                    .font(.text(12))
                    .frame(width: 70, alignment: .leading)
                ForEach([RailSide.left, .right], id: \.self) { side in
                    let on = guardRail(piece, side) != nil
                    Button(side == .left ? "Left Guard Rail" : "Right Guard Rail") { toggleGuard(piece, side) }
                        .buttonStyle(.bordered)
                        .tint(on ? .orange : .white.opacity(0.3))
                }
            }
            .font(.text(11))

            if case let .teeth(side, spacing, depth) = piece.warble {
                bunkerControls(piece: piece, side: side, spacing: spacing, depth: depth)
            }

            rhythmControls(piece: piece)

            // Bridge Toggle
            Toggle("Elevated Bridge Section", isOn: Binding(
                get: { piece.raised },
                set: { raised in update(piece.id) { $0.raised = raised } }
            ))
            .font(.text(12))
            }
        }
        .padding(.top, 4)
    }

    // MARK: - Fork Y

    /// Road 1, or road 2 from the Y that splits to the Y that joins.
    var listedPieces: [(offset: Int, element: TrackBlueprint.Piece)] {
        let lap = blueprint, all = Array(lap.pieces.enumerated())
        guard lap.isSecondRoad, let range = lap.forkRange else { return all.map { (offset: $0.offset, element: $0.element) } }
        return all[range].map { (offset: $0.offset, element: $0.element) }
    }

    /// Which of the Y's two roads is being built.
    var roadSwitch: some View {
        HStack(spacing: 2) {
            ForEach([false, true], id: \.self) { second in
                Button {
                    buildRoad(second: second)
                } label: {
                    Text(second ? "Road 2" : "Road 1")
                        .font(.display(11))
                        .lineLimit(1)
                        .fixedSize()
                        .padding(.horizontal, 10)
                        .frame(minHeight: 32)
                        .background(Capsule().fill(onRoadTwo == second ? RailShapeEditor.forkOrange : .clear))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .foregroundStyle(onRoadTwo == second ? .black : .white.opacity(0.75))
                .accessibilityAddTraits(onRoadTwo == second ? .isSelected : [])
            }
        }
        .padding(2)
        .background(Capsule().fill(Color.black.opacity(0.6)))
    }

    func buildRoad(second: Bool) {
        guard onRoadTwo != second else { return }
        onRoadTwo = second
        focusedRhythm = nil
        // New pieces go on the end of the road picked.
        if let range = blueprint.forkRange { selectedPieceID = blueprint.pieces[range.upperBound - 1].id }
        FeedbackCenter.shared.tap()
    }

    /// The Y goes in at the selected piece, or at the nearest one with room
    /// for it that leaves the rest of the lap where it is.
    func addFork(left: Bool) {
        let hadOld = !course.forks.isEmpty
        var next = course
        guard let placed = next.placeFork(at: selectedIndex ?? course.pieces.count - 1, left: left) else {
            showToast("No room for a Fork Y on this loop · make a flex straight longer")
            return
        }
        course = next
        onRoadTwo = false
        buildRoad(second: true)
        editorCollapsed = false
        showToast(placed.moved ? "Too tight there · Fork went on the straight at #\(placed.road + 1)"
            : hadOld ? "Fork replaced the old second road · now building Road 2"
            : "Fork added · now building Road 2")
    }

    /// A second road from before the Fork Y: it still races, but is no longer built.
    var oldForkRow: some View {
        HStack(spacing: 10) {
            Image(systemName: "arrow.triangle.branch")
                .foregroundStyle(RailShapeEditor.forkOrange)
            Text("Old second road. Adding a Fork Y replaces it.")
                .font(.text(12))
            Spacer()
            Button("Remove", role: .destructive) {
                course = course.withoutFork()
                showToast("Second road removed · Undo brings it back")
            }
            .buttonStyle(.bordered)
            .tint(.red)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10).fill(RailShapeEditor.forkOrange.opacity(0.12)))
    }

    func legendItem(_ colour: Color, _ label: String, _ count: Int) -> some View {
        HStack(spacing: 4) {
            Circle().fill(colour).frame(width: 8, height: 8)
            Text("\(label) (\(count))")
                .font(.text(11, .medium))
                .foregroundStyle(.white.opacity(0.8))
                .lineLimit(1)
        }
    }

    // MARK: - Bunker teeth

    /// A bunker's teeth: which shape (zigzag, spikes, claws, saw,
    /// crystals), how far they bite into the road, and how far apart.
    func bunkerControls(piece: TrackBlueprint.Piece, side: RailSide, spacing: Double, depth: Double) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text("Teeth:")
                    .font(.text(12))
                    .frame(width: 70, alignment: .leading)
                Picker("Teeth", selection: Binding(
                    get: { piece.toothStyle ?? .zigzag },
                    set: { style in update(piece.id) { $0.toothStyle = style == .zigzag ? nil : style } }
                )) {
                    ForEach(TrackBlueprint.ToothStyle.allCases) { style in
                        Text(style.title).tag(style)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }
            HStack {
                Text("Bite:")
                    .font(.text(12))
                    .frame(width: 70, alignment: .leading)
                Slider(value: Binding(
                    get: { depth },
                    set: { value in update(piece.id) { $0.warble = .teeth(side: side, spacing: spacing, depth: (value * 200).rounded() / 200) } }
                ), in: 0.02 ... 0.16)
                Text(String(format: "%.3f", depth))
                    .font(.system(size: 11, design: .monospaced))
                    .frame(width: 44)
            }
            HStack {
                Text("Gap:")
                    .font(.text(12))
                    .frame(width: 70, alignment: .leading)
                Slider(value: Binding(
                    get: { spacing },
                    set: { value in update(piece.id) { $0.warble = .teeth(side: side, spacing: (value * 100).rounded() / 100, depth: depth) } }
                ), in: 0.2 ... 0.9)
                Text(String(format: "%.2f", spacing))
                    .font(.system(size: 11, design: .monospaced))
                    .frame(width: 44)
            }
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.orange.opacity(0.10)))
    }

    // MARK: - Rhythm (doubles and triples)

    /// Pockets bulged out of alternating rails along this piece, each a
    /// berm: carry one, hop to the next. Live to its sliders.
    @ViewBuilder
    func rhythmControls(piece: TrackBlueprint.Piece) -> some View {
        if let index = blueprint.pieces.firstIndex(where: { $0.id == piece.id }) {
            if let slot = blueprint.rhythms.firstIndex(where: { $0.touches(piece: index) }) {
                let rhythm = blueprint.rhythms[slot]
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Text("Rhythm:")
                            .font(.text(12))
                            .frame(width: 70, alignment: .leading)
                        Picker("Pockets", selection: Binding(
                            get: { rhythm.count },
                            set: { count in
                                guard let track = solvedTrack else { return }
                                updateRhythm(slot) {
                                    $0 = track.resizing($0, to: count)
                                    // One aim per pair of pins.
                                    if $0.throwAims != nil { $0.ensureThrowAims() }
                                }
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
                            guard blueprint.rhythms.indices.contains(slot) else { return }
                            blueprint.rhythms.remove(at: slot)
                            focusedRhythm = nil
                            FeedbackCenter.shared.controlPressed()
                        } label: {
                            Image(systemName: "trash").font(.system(size: 11))
                        }
                        .buttonStyle(.bordered)
                        .tint(.red.opacity(0.8))
                        .accessibilityLabel("Remove rhythm")
                    }
                    HStack(spacing: 8) {
                        Text("Map:")
                            .font(.text(12))
                            .frame(width: 70, alignment: .leading)
                        mapJumpButton("Move pins", "arrow.left.and.right.circle.fill", slot: slot, mode: .move)
                        mapJumpButton("Aim throws", "scope", slot: slot, mode: .aim)
                    }
                    HStack(spacing: 8) {
                        Text("First:")
                            .font(.text(12))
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
                        .font(.text(12))
                        .frame(maxWidth: 130)
                        Toggle("Chicane", isOn: Binding(
                            get: { rhythm.chicane > 0 },
                            set: { on in updateRhythm(slot) { $0.chicane = on ? 0.8 : 0 } }
                        ))
                        .font(.text(12))
                        .frame(maxWidth: 130)
                    }
                    if let aims = rhythm.throwAims, !aims.isEmpty {
                        // Aimed throws size their own pockets; the old depth,
                        // width and toss sliders would do nothing here.
                        Text(aims.enumerated().map { "Throw \($0.offset + 1): \(Int($0.element.heading.rounded()))° · \(Int(($0.element.strength * 100).rounded()))%" }.joined(separator: "   "))
                            .font(.figure(10))
                            .foregroundStyle(RailShapeEditor.mint.opacity(0.9))
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        rhythmSlider("Depth", value: Binding(
                            get: { rhythm.depth },
                            set: { depth in updateRhythm(slot) { $0.depth = (depth * 100).rounded() / 100 } }
                        ), in: 0.05 ... 0.6)
                        rhythmSlider("Width", value: Binding(
                            get: { rhythm.width },
                            set: { width in updateRhythm(slot) { $0.width = (width * 20).rounded() / 20 } }
                        ), in: 0.3 ... 4)
                        rhythmSlider("Toss", value: Binding(
                            get: { rhythm.toss },
                            set: { toss in updateRhythm(slot) { $0.toss = (toss * 20).rounded() / 20 } }
                        ), in: 0 ... 1, percent: true)
                    }
                    Text("Landing lean · straight to forward")
                        .font(.text(11)).foregroundStyle(.secondary)
                    let pins = solvedTrack?.lapOrder(of: rhythm).map(\.pocket) ?? Array(rhythm.pockets.indices)
                    ForEach(pins.indices, id: \.self) { position in
                        let pin = pins[position]
                        rhythmSlider("Pin \(position + 1)", value: Binding(
                            get: { rhythm.landingBlend(for: pin) },
                            set: { value in updateRhythm(slot) { $0.setLandingBlend(value, for: pin) } }
                        ), in: 0 ... 1, percent: true)
                    }
                    if rhythm.chicane > 0 {
                        rhythmSlider("Chicane", value: Binding(
                            get: { rhythm.chicane },
                            set: { share in updateRhythm(slot) { $0.chicane = (share * 20).rounded() / 20 } }
                        ), in: 0.05 ... 1, percent: true)
                    }
                }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 8).fill(RailShapeEditor.mint.opacity(0.08)))
            } else {
                HStack(spacing: 8) {
                    Text("Rhythm:")
                        .font(.text(12))
                        .frame(width: 70, alignment: .leading)
                    ForEach([(2, "Add Double"), (3, "Add Triple"), (4, "Add Quad")], id: \.0) { count, title in
                        Button(title) {
                            var rhythm = TrackBlueprint.Rhythm(piece: index, count: count)
                            rhythm.ensureThrowAims()
                            blueprint.rhythms.append(rhythm)
                            // Straight onto the map, ready to place.
                            tool = .jumps
                            jumpMode = .move
                            focusedRhythm = blueprint.rhythms.count - 1
                            FeedbackCenter.shared.tap()
                        }
                        .buttonStyle(.bordered)
                        .tint(RailShapeEditor.mint)
                    }
                }
                .font(.text(11))
            }
        }
    }

    func rhythmSlider(_ label: String, value: Binding<Double>, in range: ClosedRange<Double>, percent: Bool = false) -> some View {
        HStack {
            Text("\(label):")
                .font(.text(12))
                .frame(width: 70, alignment: .leading)
            Slider(value: value, in: range)
                .tint(RailShapeEditor.mint)
            Text(percent ? "\(Int((value.wrappedValue * 100).rounded()))%" : String(format: "%.2f", value.wrappedValue))
                .font(.system(size: 11, design: .monospaced))
                .frame(width: 40)
        }
    }

    func updateRhythm(_ slot: Int, _ change: (inout TrackBlueprint.Rhythm) -> Void) {
        guard blueprint.rhythms.indices.contains(slot) else { return }
        change(&blueprint.rhythms[slot])
    }

    func rowButton(_ symbol: String, _ label: String, enabled: Bool, tint: Color = .white, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(tint.opacity(enabled ? 0.85 : 0.2))
                .frame(width: 34, height: 34)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(enabled ? 0.06 : 0.02)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .disabled(!enabled)
        .accessibilityLabel(label)
    }

    /// Opens this jump on the map in Move or Aim, ready to drag.
    func mapJumpButton(_ title: String, _ symbol: String, slot: Int, mode: JumpHandleMode) -> some View {
        let on = tool == .jumps && focusedRhythm == slot && jumpMode == mode
        return Button {
            FeedbackCenter.shared.tap()
            withAnimation(.easeInOut(duration: 0.15)) {
                tool = .jumps
                jumpMode = mode
                focusedRhythm = slot
                if mode == .aim, blueprint.rhythms.indices.contains(slot), blueprint.rhythms[slot].throwAims == nil {
                    blueprint.rhythms[slot].ensureThrowAims()
                }
            }
        } label: {
            Label(title, systemImage: symbol)
                .font(.display(11))
                .frame(minHeight: 22)
        }
        .buttonStyle(.bordered)
        .tint(on ? RailShapeEditor.mint : .white.opacity(0.6))
    }
}
