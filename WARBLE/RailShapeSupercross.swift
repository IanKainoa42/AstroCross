import SwiftUI
import WARBLECore
import simd

/// Track Builder tool for 3D Supercross vertical rhythm sections: tap the road
/// to place a preset (Double, Triple, Quad, Tabletop, Whoops, 6-Pack), drag to
/// slide it along the lap, pick presets or add/remove individual humps, and
/// customize height, spacing, takeoff lip, landing downside, and tabletop deck.
extension RailShapeEditor {
    static let supercrossAmber = Color(red: 1.0, green: 0.56, blue: 0.16)

    // MARK: - Top-left preset stamp bar

    var supercrossStampBar: some View {
        HStack(spacing: 3) {
            ForEach(TrackBlueprint.SupercrossRhythm.Preset.allCases) { preset in
                let on = supercrossPreset == preset
                Button {
                    FeedbackCenter.shared.tap()
                    supercrossPreset = preset
                } label: {
                    Text(preset.title)
                        .font(.display(11))
                        .padding(.horizontal, 9)
                        .frame(minHeight: 30)
                        .background(Capsule().fill(on ? Self.supercrossAmber : .clear))
                        .foregroundStyle(on ? .black : .white.opacity(0.85))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(3)
        .background(Capsule().fill(Color.black.opacity(0.75)))
        .overlay(Capsule().stroke(Self.supercrossAmber.opacity(0.5), lineWidth: 1))
    }

    // MARK: - Hit testing

    /// Returns the section and optional mound index closest to `point`, within
    /// grab reach.
    func nearestSupercross(to point: CGPoint, _ view: MapView) -> (section: Int, mound: Int)? {
        var best: (section: Int, mound: Int, distance: CGFloat)?
        for crest in track.moundCrests {
            guard blueprint.supercrossRhythms.indices.contains(crest.section) else { continue }
            let screen = view.screen(track.samples[crest.sampleIndex].point)
            let d = point.distance(to: screen)
            if d <= Self.reach * 1.35, d < (best?.distance ?? .infinity) {
                best = (crest.section, crest.mound, d)
            }
        }
        if let best { return (best.section, best.mound) }
        // Fallback: tap anywhere over a mound's footprint on the road.
        if let placement = roadPlacement(point, view) {
            let owner = track.moundOwner[placement.sampleIndex]
            if owner >= 0, track.moundCrests.indices.contains(owner) {
                let crest = track.moundCrests[owner]
                if blueprint.supercrossRhythms.indices.contains(crest.section) {
                    return (crest.section, crest.mound)
                }
            }
        }
        return nil
    }

    // MARK: - Gestures

    func tappedSupercross(_ point: CGPoint, _ view: MapView) {
        if let hit = nearestSupercross(to: point, view) {
            if selectedSupercross == hit.section {
                // Tapping a different mound inside the selected section focuses
                // that individual mound; tapping the same one toggles back to All.
                selectedSupercrossMound = selectedSupercrossMound == hit.mound ? nil : hit.mound
            } else {
                selectedSupercross = hit.section
                selectedSupercrossMound = nil
            }
            FeedbackCenter.shared.tap()
            return
        }
        guard let placement = roadPlacement(point, view) else {
            if selectedSupercross == nil {
                notice = "Tap on a straight to drop a \(supercrossPreset.title)"
            }
            selectedSupercross = nil
            selectedSupercrossMound = nil
            return
        }
        let spot = track.spot(atArcLength: placement.progress * track.totalLength)
        let section = TrackBlueprint.SupercrossRhythm(at: spot, preset: supercrossPreset)
        blueprint.supercrossRhythms.append(section)
        selectedSupercross = blueprint.supercrossRhythms.count - 1
        selectedSupercrossMound = nil
        FeedbackCenter.shared.controlPressed()
    }

    func heldSupercross(_ point: CGPoint, _ view: MapView) {
        guard let hit = nearestSupercross(to: point, view),
              blueprint.supercrossRhythms.indices.contains(hit.section) else {
            notice = "No rhythm section there to remove"
            return
        }
        blueprint.supercrossRhythms.remove(at: hit.section)
        selectedSupercross = nil
        selectedSupercrossMound = nil
        notice = "Rhythm section removed · Undo puts it back"
        FeedbackCenter.shared.controlPressed()
    }

    func grabSupercross(_ start: CGPoint, _ view: MapView) -> Drag? {
        guard let hit = nearestSupercross(to: start, view),
              blueprint.supercrossRhythms.indices.contains(hit.section),
              let firstArc = track.arcLength(of: blueprint.supercrossRhythms[hit.section].at) else { return nil }
        selectedSupercross = hit.section
        let anchorIndex = track.sampleIndex(atArcLength: firstArc)
        let grabbedWorld = view.world(start)
        let grabbedPlace = track.placement(of: grabbedWorld, near: anchorIndex)
        var offset = grabbedPlace.progress * track.totalLength - firstArc
        if offset > track.totalLength * 0.5 { offset -= track.totalLength }
        if offset < -track.totalLength * 0.5 { offset += track.totalLength }
        pinLead = offset
        dragGrab = grabbedWorld
        dragStart = grabbedPlace
        dragHint = grabbedPlace.sampleIndex
        return .supercross(hit.section)
    }

    func dragSupercross(_ index: Int, toArc arc: Double) {
        guard blueprint.supercrossRhythms.indices.contains(index) else { return }
        var target = (arc - pinLead).truncatingRemainder(dividingBy: track.totalLength)
        if target < 0 { target += track.totalLength }
        blueprint.supercrossRhythms[index].at = track.spot(atArcLength: target)
    }

    // MARK: - Map Drawing

    /// Draws all 3D Supercross rhythm sections on the 2D builder map: amber
    /// takeoff faces, bright white crest bars, cool mint landing downsides,
    /// and numbered badges on each crest.
    func drawSupercrossMounds(in context: inout GraphicsContext, view: MapView) {
        guard track.hasSupercrossMounds else { return }
        let editing = tool == .supercross
        let count = track.samples.count
        let alpha: Double = editing ? 0.92 : 0.60

        // Shaded takeoff & landing strips across the road.
        for i in 0 ..< count {
            let h = track.moundHeight[i]
            guard h > 0.08 else { continue }
            let next = (i + 1) % count
            let owner = track.moundOwner[i]
            let isSelected = editing && owner >= 0 && track.moundCrests.indices.contains(owner)
                && track.moundCrests[owner].section == selectedSupercross
            let slope = track.moundSlope[i]
            let plateau = track.moundPlateau[i]
            let color: Color
            if plateau {
                color = Color.cyan.opacity((isSelected ? 0.48 : 0.30) * alpha)
            } else if slope >= 0 {
                let intensity = min(1, slope / 14.0)
                color = Self.supercrossAmber.opacity((0.20 + 0.48 * intensity) * (isSelected ? 1.15 : 0.9) * alpha)
            } else {
                let intensity = min(1, -slope / 12.0)
                color = Self.mint.opacity((0.18 + 0.44 * intensity) * (isSelected ? 1.15 : 0.9) * alpha)
            }
            var quad = Path()
            quad.move(to: view.screen(track.railPoint(.left, index: i)))
            quad.addLine(to: view.screen(track.railPoint(.left, index: next)))
            quad.addLine(to: view.screen(track.railPoint(.right, index: next)))
            quad.addLine(to: view.screen(track.railPoint(.right, index: i)))
            quad.closeSubpath()
            context.fill(quad, with: .color(color))
        }

        // Crisp crest bars across the road + mound numbers.
        for crest in track.moundCrests {
            let i = crest.sampleIndex
            let left = view.screen(track.railPoint(.left, index: i))
            let right = view.screen(track.railPoint(.right, index: i))
            let mid = view.screen(track.samples[i].point)
            let chosenSection = editing && selectedSupercross == crest.section
            let chosenMound = chosenSection && selectedSupercrossMound == crest.mound

            var bar = Path()
            bar.move(to: left)
            bar.addLine(to: right)
            context.stroke(
                bar,
                with: .color(chosenMound ? .white : (chosenSection ? Self.supercrossAmber : .white.opacity(0.8 * alpha))),
                style: StrokeStyle(lineWidth: chosenMound ? 3.5 : (chosenSection ? 2.5 : 1.6), lineCap: .round)
            )

            let badgeRadius: CGFloat = chosenMound ? 10 : (chosenSection ? 8.5 : (editing ? 7.5 : 5.5))
            let dot = Path(ellipseIn: CGRect(x: mid.x - badgeRadius, y: mid.y - badgeRadius, width: badgeRadius * 2, height: badgeRadius * 2))
            context.fill(dot, with: .color(chosenMound ? .white : Self.supercrossAmber.opacity(editing ? 0.95 : 0.7)))
            context.stroke(dot, with: .color(.black.opacity(0.85)), lineWidth: 1.4)
            if editing || chosenSection {
                context.draw(
                    Text("\(crest.mound + 1)")
                        .font(.display(chosenMound ? 10 : 9, weight: 700))
                        .foregroundStyle(.black),
                    at: mid
                )
            }
        }
    }

    // MARK: - Customization Panel

    func supercrossPanel(_ index: Int) -> some View {
        let section = blueprint.supercrossRhythms[index]
        func update(_ change: (inout TrackBlueprint.SupercrossRhythm) -> Void) {
            guard blueprint.supercrossRhythms.indices.contains(index) else { return }
            change(&blueprint.supercrossRhythms[index])
        }
        let moundIdx = selectedSupercrossMound.flatMap { section.mounds.indices.contains($0) ? $0 : nil }
        let headerTitle = moundIdx.map { "\(section.title) · Hump #\($0 + 1)" } ?? "\(section.title) · \(section.mounds.count) humps"

        return panel(headerTitle, close: {
            selectedSupercross = nil
            selectedSupercrossMound = nil
        }, accent: Self.supercrossAmber) {
            // Preset picker row
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 68), spacing: 4)], spacing: 4) {
                ForEach(TrackBlueprint.SupercrossRhythm.Preset.allCases) { preset in
                    Button {
                        FeedbackCenter.shared.tap()
                        update { $0.applyPreset(preset) }
                        selectedSupercrossMound = nil
                    } label: {
                        Text(preset.title)
                            .font(.display(10))
                            .frame(maxWidth: .infinity, minHeight: 24)
                            .background(RoundedRectangle(cornerRadius: 6).fill(Self.supercrossAmber.opacity(0.18)))
                            .overlay(RoundedRectangle(cornerRadius: 6).stroke(Self.supercrossAmber.opacity(0.45), lineWidth: 1))
                            .foregroundStyle(.white)
                    }
                    .buttonStyle(.plain)
                }
            }

            // Hump count + duplicate + delete row
            HStack(spacing: 6) {
                Button {
                    FeedbackCenter.shared.tap()
                    update { $0.appendMound() }
                } label: {
                    Label("Add", systemImage: "plus")
                        .font(.display(10))
                        .padding(.horizontal, 8)
                        .frame(minHeight: 26)
                }
                .buttonStyle(.bordered)
                .tint(Self.supercrossAmber)
                .disabled(section.mounds.count >= TrackBlueprint.SupercrossRhythm.maximumMounds)

                Button {
                    FeedbackCenter.shared.tap()
                    let target = moundIdx ?? (section.mounds.count - 1)
                    update { $0.removeMound(at: target) }
                    if let m = selectedSupercrossMound, m >= blueprint.supercrossRhythms[index].mounds.count {
                        selectedSupercrossMound = nil
                    }
                } label: {
                    Label("Drop", systemImage: "minus")
                        .font(.display(10))
                        .padding(.horizontal, 8)
                        .frame(minHeight: 26)
                }
                .buttonStyle(.bordered)
                .tint(.white)
                .disabled(section.mounds.count <= 1)

                Spacer(minLength: 0)

                Button {
                    guard blueprint.supercrossRhythms.indices.contains(index),
                          let startArc = track.arcLength(of: section.at) else { return }
                    var copy = section
                    let shift = section.totalSpan + 0.6
                    copy.at = track.spot(atArcLength: (startArc + shift).truncatingRemainder(dividingBy: track.totalLength))
                    blueprint.supercrossRhythms.append(copy)
                    selectedSupercross = blueprint.supercrossRhythms.count - 1
                    selectedSupercrossMound = nil
                    FeedbackCenter.shared.tap()
                } label: {
                    Image(systemName: "plus.square.on.square")
                        .font(.system(size: 12))
                        .frame(width: 28, height: 26)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Duplicate rhythm section")

                Button {
                    guard blueprint.supercrossRhythms.indices.contains(index) else { return }
                    blueprint.supercrossRhythms.remove(at: index)
                    selectedSupercross = nil
                    selectedSupercrossMound = nil
                    FeedbackCenter.shared.controlPressed()
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 12))
                        .frame(width: 28, height: 26)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.red)
                .accessibilityLabel("Remove rhythm section")
            }

            // Target selector: All humps vs. individual hump #1..N
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    moundChip("All", active: moundIdx == nil) { selectedSupercrossMound = nil }
                    ForEach(section.mounds.indices, id: \.self) { m in
                        moundChip("#\(m + 1)", active: moundIdx == m) { selectedSupercrossMound = m }
                    }
                }
            }

            // Sliders (either whole section or selected individual hump)
            if let m = moundIdx {
                let mound = section.mounds[m]
                slider("Height", value: Binding(
                    get: { mound.clampedHeight },
                    set: { v in update { $0.mounds[m].height = (v * 20).rounded() / 20 } }
                ), in: TrackBlueprint.SupercrossRhythm.Mound.heightRange, format: "%.1fr")
                if m > 0 {
                    slider("Gap", value: Binding(
                        get: { mound.clampedGap },
                        set: { v in update { $0.mounds[m].gap = (v * 20).rounded() / 20 } }
                    ), in: TrackBlueprint.SupercrossRhythm.Mound.gapRange, format: "%.2f")
                }
                slider("Footprint", value: Binding(
                    get: { mound.clampedLength },
                    set: { v in update { $0.mounds[m].length = (v * 20).rounded() / 20 } }
                ), in: TrackBlueprint.SupercrossRhythm.Mound.lengthRange, format: "%.2f")
                slider("Takeoff lip", value: Binding(
                    get: { mound.clampedTakeoff },
                    set: { v in update { $0.mounds[m].takeoff = (v * 20).rounded() / 20 } }
                ), in: TrackBlueprint.SupercrossRhythm.Mound.steepnessRange, format: "%.0f%%", scale: 100)
                slider("Landing", value: Binding(
                    get: { mound.clampedLanding },
                    set: { v in update { $0.mounds[m].landing = (v * 20).rounded() / 20 } }
                ), in: TrackBlueprint.SupercrossRhythm.Mound.steepnessRange, format: "%.0f%%", scale: 100)
                slider("Tabletop", value: Binding(
                    get: { mound.clampedPlateau },
                    set: { v in update { $0.mounds[m].plateau = (v * 20).rounded() / 20 } }
                ), in: TrackBlueprint.SupercrossRhythm.Mound.plateauRange, format: "%.2f")
            } else {
                slider("Height", value: Binding(
                    get: { section.averageHeight },
                    set: { v in update { $0.setSectionHeight((v * 20).rounded() / 20) } }
                ), in: TrackBlueprint.SupercrossRhythm.Mound.heightRange, format: "%.1fr")
                if section.mounds.count > 1 {
                    slider("Spacing", value: Binding(
                        get: { section.averageGap },
                        set: { v in update { $0.setSectionGap((v * 20).rounded() / 20) } }
                    ), in: TrackBlueprint.SupercrossRhythm.Mound.gapRange, format: "%.2f")
                }
                slider("Takeoff lip", value: Binding(
                    get: { section.averageTakeoff },
                    set: { v in update { $0.setSectionTakeoff((v * 20).rounded() / 20) } }
                ), in: TrackBlueprint.SupercrossRhythm.Mound.steepnessRange, format: "%.0f%%", scale: 100)
                slider("Landing", value: Binding(
                    get: { section.averageLanding },
                    set: { v in update { $0.setSectionLanding((v * 20).rounded() / 20) } }
                ), in: TrackBlueprint.SupercrossRhythm.Mound.steepnessRange, format: "%.0f%%", scale: 100)
                if section.mounds.count == 1 {
                    slider("Tabletop", value: Binding(
                        get: { section.mounds[0].clampedPlateau },
                        set: { v in update { $0.mounds[0].plateau = (v * 20).rounded() / 20 } }
                    ), in: TrackBlueprint.SupercrossRhythm.Mound.plateauRange, format: "%.2f")
                }
            }
        }
    }

    private func moundChip(_ label: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button {
            FeedbackCenter.shared.tap()
            action()
        } label: {
            Text(label)
                .font(.display(10))
                .padding(.horizontal, 8)
                .frame(minHeight: 22)
                .background(Capsule().fill(active ? Self.supercrossAmber : Color.white.opacity(0.12)))
                .foregroundStyle(active ? .black : .white)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}
