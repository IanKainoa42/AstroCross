import SwiftUI
import WARBLECore
import simd

/// The map's Jumps tool: rhythm pins and their throw arrows.
///
/// Moving a pin and aiming its throw are separate modes (`JumpHandleMode`).
/// In Move the pins are big and the arrows faint and out of reach; in Aim
/// each arrow carries a knob on its head and the pins step back. An arrow
/// starts on its pin, so with one gesture for both a drag on a pin nearly
/// always turned into an aim.
extension RailShapeEditor {
    static let aimKnobRadius: CGFloat = 10
    /// How far the step buttons slide a pin along the lap.
    static let pinNudge = 0.1

    var jumpHint: String {
        switch jumpMode {
        case .move: "Move: drag a pin along its rail · tap a pin to nudge it · hold a pin: remove · tap a rail: new double"
        case .aim: "Drag to aim · pull for power · dashed line shows a coast at the selected entry speed"
        case .ride: "Ride lines are a sketch of where a jump goes, never a push on a ship · each stroke adds a line · drag a point to move it · drag a square handle to bend that side · Scissors cut a stretch out · Delete removes a point"
        }
    }

    /// Move / Aim switch, over the map's top-left under the tool chips.
    var jumpModeBar: some View {
        HStack(spacing: 2) {
            ForEach(JumpHandleMode.allCases, id: \.self) { mode in
                let on = jumpMode == mode
                Button {
                    guard jumpMode != mode else { return }
                    FeedbackCenter.shared.tap()
                    withAnimation(.easeInOut(duration: 0.15)) { jumpMode = mode }
                } label: {
                    Label(mode.title, systemImage: mode.symbol)
                        .font(.system(size: 12, weight: .bold, design: .rounded))
                        .padding(.horizontal, 10)
                        .frame(minHeight: 34)
                        .background(Capsule().fill(on ? Self.mint : .clear))
                        .foregroundStyle(on ? .black : .white.opacity(0.8))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(3)
        .background(Capsule().fill(Color.black.opacity(0.7)))
        .overlay(Capsule().stroke(Self.mint.opacity(0.45), lineWidth: 1))
    }

    var jumpSpeedBar: some View {
        HStack(spacing: 2) {
            Text("Entry").padding(.horizontal, 6)
            ForEach([1, 2, 4], id: \.self) { speed in
                Button {
                    jumpSpeed = speed
                } label: {
                    Text(speed == 1 ? "Cruise" : "\(speed)×")
                        .padding(.horizontal, 9)
                        .frame(minWidth: 40, minHeight: 34)
                        .contentShape(Capsule())
                        .background(Capsule().fill(jumpSpeed == speed ? Self.mint : .clear))
                        .foregroundStyle(jumpSpeed == speed ? .black : .white)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(jumpSpeed == speed ? .isSelected : [])
            }
            if jumpPreview?.request != jumpRequest { ProgressView().controlSize(.small).padding(.horizontal, 5) }
        }
        .font(.system(size: 12, weight: .bold, design: .rounded))
        .foregroundStyle(.white)
        .padding(3)
        .background(Capsule().fill(.black.opacity(0.75)))
    }

    // MARK: - Hit testing

    /// The arrow under the point, by its knob or the outer part of its
    /// shaft. Only meaningful in Aim mode.
    func nearestThrowAim(to point: CGPoint, _ view: MapView) -> (rhythm: Int, link: Int, launch: SIMD2<Double>, sampleIndex: Int)? {
        if case .throwAim(let rhythm, let link) = drag,
           let live = throwAimDragLive, live.rhythm == rhythm, live.link == link {
            return (rhythm, link, live.flight.launch, live.launchSample)
        }
        let touch = SIMD2(Double(point.x), Double(point.y))
        let flights = mappedTossFlightsForDraw()
        let candidates: [(grab: JumpGrab, distance: Double)] = flights.map { mapped in
            let ends = arrowEnds(mapped.flight, view)
            let distance = JumpGrabResolver.aimDistance(
                touch: touch,
                launch: SIMD2(Double(ends.launch.x), Double(ends.launch.y)),
                tip: SIMD2(Double(ends.tip.x), Double(ends.tip.y))
            )
            return (.aim(rhythm: mapped.rhythm, link: mapped.link), distance)
        }
        guard case .aim(let rhythm, let link) = JumpGrabResolver.resolve(mode: .aim, candidates: candidates),
              let hit = flights.first(where: { $0.rhythm == rhythm && $0.link == link }) else { return nil }
        return (rhythm, link, hit.flight.launch, hit.launchSample)
    }

    /// How far down the lap a pin's marker sits past the pocket's own spot:
    /// the marker is the pocket's lip, the very point its arrow leaves
    /// from, so it and the arrow can never part. The last pocket of a
    /// rhythm throws nowhere, so it takes the lead of the throw before it.
    func pinLead(_ pin: TrackGeometry.RhythmPocket, flights: [MappedThrowFlight]) -> Double {
        let list = track.rhythmPocketsInLapOrder(pin.rhythm)
        guard let order = list.firstIndex(where: { $0.pocket == pin.pocket }), list.count > 1 else { return 0 }
        let link = min(order, list.count - 2)
        guard let mapped = flights.first(where: { $0.rhythm == pin.rhythm && $0.link == link }),
              track.samples.indices.contains(mapped.launchSample) else { return 0 }
        var lead = track.samples[mapped.launchSample].arcLength - track.samples[list[link].sampleIndex].arcLength
        if lead < 0 { lead += track.totalLength }
        return lead
    }

    /// Where a pin's marker sits: on its rail, at the lip.
    func pinMarker(_ pin: TrackGeometry.RhythmPocket, flights: [MappedThrowFlight]) -> (index: Int, lead: Double) {
        let lead = pinLead(pin, flights: flights)
        let arc = (track.samples[pin.sampleIndex].arcLength + lead).truncatingRemainder(dividingBy: track.totalLength)
        return (track.sampleIndex(atArcLength: arc), lead)
    }

    func pinMarkerPoint(_ pin: TrackGeometry.RhythmPocket, flights: [MappedThrowFlight]) -> SIMD2<Double> {
        track.railPoint(pin.side, index: pinMarker(pin, flights: flights).index)
    }

    /// The pin a rhythm pocket shows on its rail (at its lip), nearest the point.
    func nearestPin(to point: CGPoint, _ view: MapView) -> TrackGeometry.RhythmPocket? {
        let pins = track.rhythmPockets
        let flights = mappedTossFlights()
        let candidates: [(grab: JumpGrab, distance: Double)] = pins.map { pin in
            (.pin(rhythm: pin.rhythm, pocket: pin.pocket),
             Double(point.distance(to: view.screen(pinMarkerPoint(pin, flights: flights)))))
        }
        guard case .pin(let rhythm, let pocket) = JumpGrabResolver.resolve(mode: .move, candidates: candidates) else { return nil }
        return pins.first { $0.rhythm == rhythm && $0.pocket == pocket }
    }

    /// An arrow's launch and head on screen.
    func arrowEnds(_ flight: TrackEngine.TossFlight, _ view: MapView) -> (launch: CGPoint, tip: CGPoint) {
        (view.screen(flight.launch), view.screen(flight.launch + flight.heading * Self.arrowLength(flight.toss.strength)))
    }

    static func arrowLength(_ strength: Double) -> Double { TrackBlueprint.ThrowAim.arrowLength(strength: strength) }

    // MARK: - Drawing

    /// The selected piece from the builder's list, glowing under everything.
    func drawPieceHighlight(in context: inout GraphicsContext, view: MapView) {
        guard let piece = highlightPiece, track.pieceSpans.indices.contains(piece) else { return }
        let span = track.pieceSpans[piece]
        var path = Path()
        var started = false
        for sample in track.samples where span.contains(sample.arcLength) {
            let at = view.screen(sample.point)
            if started { path.addLine(to: at) } else { path.move(to: at); started = true }
        }
        guard started else { return }
        context.stroke(path, with: .color(Color.cyan.opacity(0.28)), style: StrokeStyle(lineWidth: 12, lineCap: .round, lineJoin: .round))
        context.stroke(path, with: .color(Color.cyan.opacity(0.9)), style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round, dash: [6, 4]))
    }

    /// Pins and arrows, each drawn up or down by the Jumps mode.
    func drawJumps(in context: inout GraphicsContext, view: MapView) {
        let jumping = tool == .jumps
        let moving = jumping && jumpMode == .move
        let aiming = jumping && jumpMode == .aim
        // Arrows first, so each lip's marker (and its number) sits on the arrow's tail.
        drawTosses(in: &context, view: view, jumping: jumping)
        var pinOrder: [Int: Int] = [:]
        let flights = mappedTossFlights()
        for pin in track.rhythmPockets {
            let order = pinOrder[pin.rhythm, default: 0]
            pinOrder[pin.rhythm] = order + 1
            let at = view.screen(pinMarkerPoint(pin, flights: flights))
            let chosen = jumping && focusedRhythm == pin.rhythm
            let pinChosen = chosen && moving && selectedPocket == pin.pocket
            let grabbed = drag == .pin(rhythm: pin.rhythm, pocket: pin.pocket)
            let radius: CGFloat = grabbed ? 13 : moving ? 10 : aiming ? 6 : 5
            let dot = Path(ellipseIn: CGRect(x: at.x - radius, y: at.y - radius, width: radius * 2, height: radius * 2))
            context.fill(dot, with: .color(Self.mint.opacity(moving ? 1 : aiming ? 0.45 : 0.6)))
            context.stroke(dot, with: .color(.black.opacity(0.8)), lineWidth: 1.5)
            if chosen {
                let ringRadius = radius + (pinChosen || grabbed ? 6 : 4)
                let ring = Path(ellipseIn: CGRect(x: at.x - ringRadius, y: at.y - ringRadius, width: ringRadius * 2, height: ringRadius * 2))
                context.stroke(ring, with: .color(.white.opacity(pinChosen || grabbed ? 1 : 0.6)), lineWidth: pinChosen || grabbed ? 2.5 : 1.5)
            }
            if moving || (aiming && chosen) {
                context.draw(
                    Text("\(order + 1)")
                        .font(.system(size: moving ? 11 : 8, weight: .heavy, design: .rounded))
                        .foregroundStyle(.black),
                    at: at
                )
            }
        }
    }

    /// Each toss as the race throws it: flown through the real
    /// `TrackEngine` (`tossFlight`), so the mint arrow is the heading a ship
    /// leaves the lip on and the dashed guideline its coasting path to
    /// where it meets the far rail. Nothing here re-derives the throw.
    func drawTosses(in context: inout GraphicsContext, view: MapView, jumping: Bool) {
        let count = track.samples.count
        guard count > 0, track.toss.count == count else { return }
        let aiming = jumping && jumpMode == .aim
        let alpha = aiming ? 1.0 : jumping ? 0.4 : 0.45
        for mapped in mappedTossFlightsForDraw() {
            let flight = mapped.flight
            if flight.path.isEmpty && !aiming { continue }
            let toss = flight.toss
            let chosen = aiming && focusedRhythm == mapped.rhythm && selectedThrowLink == mapped.link
            let dragging = drag == .throwAim(rhythm: mapped.rhythm, link: mapped.link)
            let active = chosen || dragging
            let (from2, tip) = arrowEnds(flight, view)
            var guide = Path()
            guide.move(to: from2)
            for point in flight.path.dropFirst() { guide.addLine(to: view.screen(point)) }
            context.stroke(guide, with: .color(Self.mint.opacity((active ? 0.85 : 0.6) * alpha)), style: StrokeStyle(lineWidth: active ? 2 : 1.5, dash: [5, 4]))
            if let landed = flight.landing {
                let dot = view.screen(landed)
                context.fill(Path(ellipseIn: CGRect(x: dot.x - 4, y: dot.y - 4, width: 8, height: 8)), with: .color(Self.mint.opacity(alpha)))
            }
            if aiming && active {
                drawAimRange(in: &context, view: view, mapped: mapped)
            }
            let angle = atan2(tip.y - from2.y, tip.x - from2.x)
            var head: CGFloat = 7 + 5 * CGFloat(toss.strength)
            if active { head += 3 }
            var arrow = Path()
            arrow.move(to: from2)
            arrow.addLine(to: tip)
            arrow.move(to: CGPoint(x: tip.x - head * cos(angle - 0.45), y: tip.y - head * sin(angle - 0.45)))
            arrow.addLine(to: tip)
            arrow.addLine(to: CGPoint(x: tip.x - head * cos(angle + 0.45), y: tip.y - head * sin(angle + 0.45)))
            let width = (2 + 3 * CGFloat(toss.strength)) + (active ? 2 : 0)
            context.stroke(arrow, with: .color(.black.opacity(0.75 * alpha)), style: StrokeStyle(lineWidth: width + 3, lineCap: .round, lineJoin: .round))
            context.stroke(arrow, with: .color(Self.mint.opacity((active ? 1 : 0.92) * alpha)), style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
            guard aiming else { continue }
            // The knob: the one place an arrow is taken hold of.
            let knob = Self.aimKnobRadius + (dragging ? 4 : active ? 2 : 0)
            let disc = Path(ellipseIn: CGRect(x: tip.x - knob, y: tip.y - knob, width: knob * 2, height: knob * 2))
            context.fill(disc, with: .color(active ? .white : Self.mint))
            context.stroke(disc, with: .color(.black.opacity(0.85)), lineWidth: 2)
            var glyph = context.resolve(Image(systemName: "arrow.triangle.2.circlepath"))
            glyph.shading = .color(.black)
            context.draw(glyph, in: CGRect(x: tip.x - knob * 0.6, y: tip.y - knob * 0.6, width: knob * 1.2, height: knob * 1.2))
            let label = CGPoint(x: tip.x + (knob + 16) * cos(angle), y: tip.y + (knob + 16) * sin(angle))
            let setting = toss.strength == 0 ? "Coast" : "\(Int((toss.strength * 100).rounded()))% · \(Int((toss.pitch * 180 / .pi).rounded()))°"
            context.draw(
                Text(flight.path.isEmpty && !dragging ? "No release" : setting)
                    .font(.system(size: 10, weight: active ? .heavy : .semibold, design: .rounded))
                    .foregroundStyle(.white.opacity(active ? 1 : 0.85)),
                at: label
            )
        }
    }

    /// The sweep an arrow can be turned through, ±`maxThrowHeading` off the
    /// road, at the arrow's length.
    private func drawAimRange(in context: inout GraphicsContext, view: MapView, mapped: MappedThrowFlight) {
        guard track.samples.indices.contains(mapped.launchSample) else { return }
        let sample = track.samples[mapped.launchSample]
        let length = Self.arrowLength(mapped.flight.toss.strength)
        let limit = TrackBlueprint.Rhythm.maxThrowHeading * .pi / 180
        var sweep = Path()
        for step in 0 ... 24 {
            let angle = -limit + 2 * limit * Double(step) / 24
            let point = view.screen(mapped.flight.launch + (sample.tangent * cos(angle) + sample.normal * sin(angle)) * length)
            if step == 0 { sweep.move(to: point) } else { sweep.addLine(to: point) }
        }
        context.stroke(sweep, with: .color(.white.opacity(0.35)), style: StrokeStyle(lineWidth: 2, lineCap: .round, dash: [3, 4]))
    }

    // MARK: - Fine controls

    /// Step buttons for the selected pin or arrow, for when a finger is too
    /// coarse.
    @ViewBuilder
    func jumpNudgeRow(_ index: Int) -> some View {
        let rhythm = blueprint.rhythms[index]
        switch jumpMode {
        case .move:
            if let pocket = selectedPocket, rhythm.pockets.indices.contains(pocket) {
                HStack(spacing: 6) {
                    Text("Pin \(pocket + 1)")
                        .font(.system(size: 10, weight: .semibold))
                        .frame(width: 40, alignment: .leading)
                    nudgeButton("chevron.backward.2", "Slide pin back") { nudgePin(index, pocket, by: -Self.pinNudge * 3) }
                    nudgeButton("chevron.backward", "Slide pin back a little") { nudgePin(index, pocket, by: -Self.pinNudge) }
                    nudgeButton("chevron.forward", "Slide pin on a little") { nudgePin(index, pocket, by: Self.pinNudge) }
                    nudgeButton("chevron.forward.2", "Slide pin on") { nudgePin(index, pocket, by: Self.pinNudge * 3) }
                }
            } else {
                nudgeTip("Tap a pin to slide it a step at a time.")
            }
        case .aim:
            if let link = selectedThrowLink, let aims = rhythm.throwAims, aims.indices.contains(link) {
                HStack(spacing: 6) {
                    Text("Throw \(link + 1)")
                        .font(.system(size: 10, weight: .semibold))
                        .frame(width: 48, alignment: .leading)
                    nudgeButton("arrow.counterclockwise", "Turn toward the left rail") { nudgeAim(index, link, degrees: 5) }
                    nudgeButton("arrow.clockwise", "Turn toward the right rail") { nudgeAim(index, link, degrees: -5) }
                    nudgeButton("minus", "Less power") { nudgeAim(index, link, strength: -0.05) }
                    nudgeButton("plus", "More power") { nudgeAim(index, link, strength: 0.05) }
                }
            } else {
                nudgeTip("Tap an arrow to turn it or change its power a step at a time.")
            }
        case .ride:
            nudgeTip("Throws are read off the ride line · tap a throw below to fine-tune it.")
        }
    }

    /// Ride-line controls under the mode switch: which line is picked,
    /// point tools, whether it cuts the road, and deleting it. A line
    /// never pulls a ship.
    var rideLineBar: some View {
        let line = rideLine
        return VStack(alignment: .leading, spacing: 6) {
            if let line, let active = activeRide {
                if blueprint.rideLines.count > 1 {
                    HStack(spacing: 6) {
                        Button {
                            rideLineIndex = (active + blueprint.rideLines.count - 1) % blueprint.rideLines.count
                            rideFocus = nil
                            FeedbackCenter.shared.tap()
                        } label: {
                            Image(systemName: "chevron.left").frame(minWidth: 28, minHeight: 28).contentShape(Rectangle())
                        }
                        Text("Line \(active + 1) of \(blueprint.rideLines.count)")
                            .font(.system(size: 11, weight: .bold, design: .rounded))
                        Button {
                            rideLineIndex = (active + 1) % blueprint.rideLines.count
                            rideFocus = nil
                            FeedbackCenter.shared.tap()
                        } label: {
                            Image(systemName: "chevron.right").frame(minWidth: 28, minHeight: 28).contentShape(Rectangle())
                        }
                    }
                    .buttonStyle(.bordered)
                    .tint(.white)
                    .controlSize(.small)
                }
                if let focus = rideFocus, line.points.indices.contains(focus) {
                    HStack(spacing: 6) {
                        Text("Point \(focus + 1)")
                            .font(.system(size: 11, weight: .bold, design: .rounded))
                        Button { smoothRideAnchor(focus) } label: {
                            Label("Smooth", systemImage: "point.topleft.down.to.point.bottomright.curvepath")
                                .frame(minHeight: 28).contentShape(Rectangle())
                        }
                        .tint(Self.mint)
                        Button { resetRideAnchor(focus) } label: {
                            Label("Reset", systemImage: "arrow.counterclockwise")
                                .frame(minHeight: 28).contentShape(Rectangle())
                        }
                        .tint(.white)
                        Button { deleteRideAnchor(focus) } label: {
                            Label("Delete point", systemImage: "xmark.circle")
                                .frame(minHeight: 28).contentShape(Rectangle())
                        }
                        .tint(.red)
                        .keyboardShortcut(.delete, modifiers: [])
                    }
                    .buttonStyle(.bordered)
                    .font(.system(size: 11, weight: .semibold))
                    .controlSize(.small)
                }
                HStack(spacing: 6) {
                    Button { simplifyRideLine() } label: {
                        Label("Fewer points", systemImage: "minus.circle")
                            .frame(minHeight: 28).contentShape(Rectangle())
                    }
                    .buttonStyle(.bordered)
                    .tint(Self.mint)
                    Toggle(isOn: Binding(
                        get: { rideScissors },
                        set: { on in
                            rideScissors = on
                            rideFocus = nil
                            FeedbackCenter.shared.tap()
                            notice = on ? "Scissors on · drag along the line to cut that stretch out · tap it to snip a gap" : nil
                        }
                    )) {
                        Label("Scissors", systemImage: "scissors")
                            .frame(minHeight: 28)
                    }
                    .toggleStyle(.button)
                    .buttonStyle(.bordered)
                    .tint(Color(red: 1, green: 0.34, blue: 0.36))
                    .accessibilityHint("Cuts a stretch out of the ride line")
                    Toggle("Cut road", isOn: Binding(
                        get: { line.cut },
                        set: { on in rideLine?.cut = on }
                    ))
                    .toggleStyle(.button)
                    .buttonStyle(.bordered)
                    .tint(Self.mint)
                    Button {
                        FeedbackCenter.shared.controlPressed()
                        rideLine = nil
                        notice = "Line deleted · Undo puts it back"
                    } label: {
                        Label("Delete line", systemImage: "trash")
                            .frame(minHeight: 28)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.bordered)
                    .tint(.red)
                }
                .font(.system(size: 11, weight: .semibold))
                .controlSize(.small)
            } else {
                Text("No ride line yet")
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white.opacity(0.7))
            }
        }
        .foregroundStyle(.white)
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.black.opacity(0.65)))
    }

    private func nudgeTip(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 9, weight: .medium))
            .foregroundStyle(.white.opacity(0.55))
            .fixedSize(horizontal: false, vertical: true)
    }

    private func nudgeButton(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button {
            FeedbackCenter.shared.tap()
            action()
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .bold))
                .frame(width: 36, height: 30)
                .background(RoundedRectangle(cornerRadius: 7).fill(Self.mint.opacity(0.18)))
                .overlay(RoundedRectangle(cornerRadius: 7).stroke(Self.mint.opacity(0.5), lineWidth: 1))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    func nudgePin(_ index: Int, _ pocket: Int, by distance: Double) {
        guard blueprint.rhythms.indices.contains(index),
              let moved = blueprint.rhythms[index].nudgingPocket(pocket, by: distance, on: track) else { return }
        blueprint.rhythms[index] = moved
    }

    func nudgeAim(_ index: Int, _ link: Int, degrees: Double = 0, strength: Double = 0) {
        guard blueprint.rhythms.indices.contains(index),
              var aims = blueprint.rhythms[index].throwAims, aims.indices.contains(link) else { return }
        aims[link] = aims[link].nudged(degrees: degrees, strength: strength)
        blueprint.rhythms[index].throwAims = aims
        blueprint.rhythms[index].syncPocketGeometryFromAims()
    }
}

extension JumpHandleMode {
    var title: String {
        switch self {
        case .move: "Move pins"
        case .aim: "Aim throws"
        case .ride: "Ride line"
        }
    }

    var symbol: String {
        switch self {
        case .move: "arrow.left.and.right.circle.fill"
        case .aim: "scope"
        case .ride: "scribble.variable"
        }
    }
}
