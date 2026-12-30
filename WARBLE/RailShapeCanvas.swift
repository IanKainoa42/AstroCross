import SwiftUI
import UIKit
import WARBLECore
import simd

extension RailShapeEditor {
    // MARK: - Gestures

    func tapped(_ point: CGPoint, _ view: MapView) {
        notice = nil
        switch tool {
        case .rails:
            if let index = nearestHandle(to: point, view) {
                selected = selected == index ? nil : index
                return
            }
            guard let mark = nearestRail(to: point, view) else {
                if selected == nil { notice = "Tap on a rail to put a handle there" }
                selected = nil
                return
            }
            blueprint.handles.append(.init(side: mark.side, at: track.spot(atArcLength: mark.arc), offset: 0))
            selected = blueprint.handles.count - 1
        case .berms:
            if bermStart == nil, let berm = bermUnder(point, view) {
                selectedBerm = selectedBerm == berm ? nil : berm
                if selectedBerm != nil { FeedbackCenter.shared.tap() }
                return
            }
            guard let mark = nearestRail(to: point, view) else {
                notice = bermStart == nil ? "Tap on a rail to start a berm" : "Berm cancelled"
                bermStart = nil
                return
            }
            guard let start = bermStart, start.side == mark.side else {
                bermStart = mark
                return
            }
            guard let run = stretch(from: start.arc, to: mark.arc) else {
                notice = "Tap further along the rail to end the berm"
                return
            }
            guard !track.overlapsJump(mark.side, from: run.from, to: run.to) else {
                notice = "Keep the jump approach clear. End the berm before the jump."
                bermStart = nil
                return
            }
            blueprint.berms.append(.init(
                side: mark.side,
                from: track.spot(atArcLength: run.from),
                to: track.spot(atArcLength: run.to),
                hold: 0.25,
                squish: 0.35
            ))
            bermStart = nil
        case .inside:
            // A drawn inside line edits like a ride line: tap a point to
            // pick it, tap a line to pick it, again to add a point.
            makeRideLineEditable()
            if let anchor = nearestRideAnchor(to: point, view) {
                rideFocus = rideFocus == anchor.index ? nil : anchor.index
                if rideFocus != nil { notice = "Drag the handles or use Delete point · hold to delete the line" }
                return
            }
            if let hit = rideLineHit(at: point, view), hit != activeRide {
                insideLineIndex = hit
                rideFocus = nil
                FeedbackCenter.shared.tap()
                notice = "Inside line \(hit + 1) of \(blueprint.insideLines.count) · drag its points · tap it to add one"
                return
            }
            if addRideAnchor(at: point, view) {
                FeedbackCenter.shared.controlPressed()
                notice = "Point added · drag its handles to smooth it · hold to delete the line"
                return
            }
            guard let arc = nearestCentre(to: point, view) else {
                notice = insideStart == nil ? "Draw along the road, or tap its middle twice" : "Inside berm cancelled"
                insideStart = nil
                selectedInside = nil
                return
            }
            // A tap on a painted inside berm opens its thickness and flare;
            // a tap anywhere else starts painting a new one.
            if insideStart == nil, selectedInside == nil,
               let hit = blueprint.insideBerms?.lastIndex(where: { covers($0, arc) }) {
                selectedInside = hit
                notice = "Inside berm \(hit + 1) · tap clear road to paint another"
                return
            }
            if selectedInside != nil {
                selectedInside = nil
                return
            }
            guard let start = insideStart else {
                insideStart = arc
                return
            }
            guard let run = stretch(from: start, to: arc) else {
                notice = "Tap further along the road to end the inside berm"
                return
            }
            // A track still drawing its inside berms off the rail berms
            // takes them on as painted first, so this one adds to them.
            if blueprint.insideBerms == nil {
                blueprint = blueprint.paintingInsideBerms(from: track)
            }
            blueprint.insideBerms?.append(.init(
                side: .left,
                from: track.spot(atArcLength: run.from),
                to: track.spot(atArcLength: run.to)
            ))
            insideStart = nil
        case .supercross:
            tappedSupercross(point, view)
        case .jumps:
            if jumpMode == .ride {
                makeRideLineEditable()
                if rideScissors {
                    snipRideLine(at: point, view)
                    return
                }
                if let anchor = nearestRideAnchor(to: point, view) {
                    rideFocus = rideFocus == anchor.index ? nil : anchor.index
                    if rideFocus != nil { notice = "Drag either square on its own · Smooth links them · Delete removes the point" }
                    return
                }
                if let hit = rideLineHit(at: point, view), hit != activeRide {
                    rideLineIndex = hit
                    rideFocus = nil
                    FeedbackCenter.shared.tap()
                    notice = "Line \(hit + 1) of \(blueprint.rideLines.count) · drag its points · tap it to add one"
                    return
                }
                if addRideAnchor(at: point, view) {
                    FeedbackCenter.shared.controlPressed()
                    notice = "Point added · drag it to bend the line · drag its handles to smooth it · hold it to remove"
                } else {
                    notice = track.hasRideLine
                        ? "Drag a point to bend · tap a line to pick it, again to add a point · a new stroke adds a line"
                        : "Drag a stroke along the road to draw a ride line"
                }
                return
            }
            // Aim mode: a tap on an arrow picks that throw. Move mode: a tap
            // on a pin picks that pin. Either way a tap on the other kind of
            // handle just picks its jump.
            if jumpMode == .aim, let aim = nearestThrowAim(to: point, view) {
                if focusedRhythm == aim.rhythm && selectedThrowLink == aim.link {
                    selectedThrowLink = nil
                } else {
                    focusedRhythm = aim.rhythm
                    selectedThrowLink = aim.link
                    selectedPocket = nil
                    if blueprint.rhythms[aim.rhythm].throwAims == nil {
                        blueprint.rhythms[aim.rhythm].ensureThrowAims()
                    }
                }
                FeedbackCenter.shared.tap()
                return
            }
            if let pin = nearestPin(to: point, view) {
                if jumpMode == .move {
                    if focusedRhythm == pin.rhythm && selectedPocket == pin.pocket {
                        selectedPocket = nil
                    } else {
                        focusedRhythm = pin.rhythm
                        selectedPocket = pin.pocket
                        selectedThrowLink = nil
                    }
                } else {
                    focusedRhythm = pin.rhythm
                    selectedPocket = nil
                }
                FeedbackCenter.shared.tap()
                return
            }
            if let rhythm = nearestRhythm(to: point, view) {
                if focusedRhythm == rhythm {
                    focusedRhythm = nil
                    selectedPocket = nil
                    selectedThrowLink = nil
                } else {
                    focusedRhythm = rhythm
                    selectedPocket = nil
                    selectedThrowLink = nil
                }
                return
            }
            guard let mark = nearestRail(to: point, view) else {
                if focusedRhythm == nil { notice = "Tap on a rail to add a double there" }
                focusedRhythm = nil
                return
            }
            // A double centred on the tap, its first pocket on the tapped rail.
            var rhythm = TrackBlueprint.Rhythm(
                pockets: [track.spot(atArcLength: mark.arc - 0.6), track.spot(atArcLength: mark.arc + 0.6)],
                startSide: mark.side
            )
            rhythm.ensureThrowAims()
            blueprint.rhythms.append(rhythm)
            focusedRhythm = blueprint.rhythms.count - 1
            selectedPocket = nil
        case .islands:
            if let island = nearestIsland(to: point, view, within: Self.islandTapSlop) {
                selectedIsland = selectedIsland == island ? nil : island
                return
            }
            guard let placement = roadPlacement(point, view) else {
                if selectedIsland == nil { notice = "Tap on the road to set an island there" }
                selectedIsland = nil
                return
            }
            let across = track.across(offset: placement.offset, at: placement.sampleIndex)
            blueprint.islands.append(.init(
                at: track.spot(atArcLength: placement.progress * track.totalLength),
                across: (across * 50).rounded() / 50
            ))
            selectedIsland = blueprint.islands.count - 1
        case .pads, .warps:
            if let pad = padUnder(point, view) {
                selectedPad = selectedPad == pad ? nil : pad
                return
            }
            guard let placement = roadPlacement(point, view) else {
                if selectedPad == nil { notice = tool == .warps ? "Tap on the road to set a time warp there" : "Tap on the road to set a pad there" }
                selectedPad = nil
                return
            }
            let across = track.across(offset: placement.offset, at: placement.sampleIndex)
            let spot = track.spot(atArcLength: placement.progress * track.totalLength)
            if tool == .warps {
                // A time warp bunker: a roomy, sticky pocket, no pull.
                blueprint.pads.append(.init(at: spot, across: (across * 50).rounded() / 50, length: 1.0, width: 1.0, angle: 0, depth: 0, warp: TrackBlueprint.SlopePad.warpDefault))
            } else {
                blueprint.pads.append(.init(at: spot, across: (across * 50).rounded() / 50))
            }
            selectedPad = blueprint.pads.count - 1
        case .scenery:
            if let landmark = nearestLandmark(to: point, view) {
                selectedLandmark = selectedLandmark == landmark ? nil : landmark
                return
            }
            if selectedLandmark != nil {
                selectedLandmark = nil
                return
            }
            guard scenery.landmarks.count < Scenery.maximumLandmarks else {
                notice = "The sky is full: \(Scenery.maximumLandmarks) landmarks at most"
                return
            }
            let at = view.world(point)
            editScenery { $0.landmarks.append(.init(kind: stamp, x: at.x, y: at.y, hue: .random(in: 0 ... 1), turn: .random(in: 0 ... 2 * .pi))) }
            selectedLandmark = scenery.landmarks.count - 1
        case .slopes:
            // A tap on the road over a slope picks it, before the rail
            // gets a look: zoomed out, every spot on the road is within
            // reach of a rail. Start a slope inside another from off the road.
            if bermStart == nil, let slope = slopeUnder(point, view) {
                selectedSlope = selectedSlope == slope ? nil : slope
                return
            }
            guard let mark = nearestRail(to: point, view) else {
                notice = bermStart == nil ? "Tap on the rail gravity should pull toward" : "Slope cancelled"
                bermStart = nil
                selectedSlope = nil
                return
            }
            guard let start = bermStart, start.side == mark.side else {
                bermStart = mark
                selectedSlope = nil
                return
            }
            guard let run = stretch(from: start.arc, to: mark.arc) else {
                notice = "Tap further along the rail to end the slope"
                return
            }
            blueprint.slopes.append(.init(
                side: mark.side,
                from: track.spot(atArcLength: run.from),
                to: track.spot(atArcLength: run.to),
                depth: 0.6
            ))
            bermStart = nil
            selectedSlope = blueprint.slopes.count - 1
        case .forks:
            guard let placement = roadPlacement(point, view) else {
                notice = "Tap on the road"
                return
            }
            let spot = track.spot(atArcLength: placement.progress * track.totalLength)
            if forkSplitSpot == nil {
                forkSplitSpot = spot
                forkJoinSpot = nil
                blueprint.forks = []
                notice = "Split set — tap join point"
                FeedbackCenter.shared.tap()
                return
            }
            if forkJoinSpot == nil {
                forkJoinSpot = spot
                syncForkBypass(defaultStraight: true)
                FeedbackCenter.shared.tap()
            }
        }
    }

    func held(_ point: CGPoint, _ view: MapView) {
        notice = nil
        switch tool {
        case .rails:
            guard let index = nearestHandle(to: point, view) else {
                notice = "No handle there to remove"
                return
            }
            blueprint.handles.remove(at: index)
            selected = nil
            FeedbackCenter.shared.controlPressed()
        case .berms:
            guard let mark = nearestRail(to: point, view) else {
                notice = "No berm there to remove"
                return
            }
            let before = blueprint.berms.count
            blueprint.berms.removeAll { $0.side == mark.side && covers($0, mark.arc) }
            if blueprint.berms.count == before {
                notice = "No berm painted there"
            } else {
                bermStart = nil
                FeedbackCenter.shared.controlPressed()
            }
        case .inside:
            makeRideLineEditable()
            if let line = rideLineHit(at: point, view) ?? nearestLine(to: point, view) {
                deleteInsideLine(line)
                return
            }
            guard let arc = nearestCentre(to: point, view) else {
                notice = "No inside berm there to remove"
                return
            }
            if blueprint.insideBerms == nil {
                blueprint = blueprint.paintingInsideBerms(from: track)
            }
            let before = blueprint.insideBerms?.count ?? 0
            selectedInside = nil
            if let hit = blueprint.insideBerms?.lastIndex(where: { covers($0, arc) }) {
                blueprint.insideBerms?.remove(at: hit)
            }
            if (blueprint.insideBerms?.count ?? 0) == before {
                notice = "No inside berm painted there"
            } else {
                insideStart = nil
                FeedbackCenter.shared.controlPressed()
            }
        case .supercross:
            heldSupercross(point, view)
        case .jumps:
            if jumpMode == .ride, let anchor = nearestRideAnchor(to: point, view) {
                deleteRideAnchor(anchor.index)
                return
            }
            guard jumpMode == .move else {
                notice = jumpMode == .ride ? "Hold a point to remove it · Delete line removes the line" : "Switch to Move pins to remove a pin"
                return
            }
            guard let pin = nearestPin(to: point, view), blueprint.rhythms.indices.contains(pin.rhythm),
                  blueprint.rhythms[pin.rhythm].pockets.indices.contains(pin.pocket) else {
                notice = "No pin there to remove"
                return
            }
            // A pin off a triple or quad; a double's pin takes the double with it.
            if blueprint.rhythms[pin.rhythm].count > 2 {
                blueprint.rhythms[pin.rhythm].removePocket(at: pin.pocket)
                // One aim per pair: one pin fewer, one throw fewer.
                if blueprint.rhythms[pin.rhythm].throwAims != nil { blueprint.rhythms[pin.rhythm].ensureThrowAims() }
                selectedPocket = nil
                selectedThrowLink = nil
                notice = "Pin removed · Undo puts it back"
            } else {
                blueprint.rhythms.remove(at: pin.rhythm)
                focusedRhythm = nil
                notice = "Jump removed · Undo puts it back"
            }
            FeedbackCenter.shared.controlPressed()
        case .islands:
            guard let island = nearestIsland(to: point, view) else {
                notice = "No island there to remove"
                return
            }
            blueprint.islands.remove(at: island)
            selectedIsland = nil
            FeedbackCenter.shared.controlPressed()
        case .pads, .warps:
            guard let pad = padUnder(point, view) else {
                notice = tool == .warps ? "No time warp there to remove" : "No pad there to remove"
                return
            }
            blueprint.pads.remove(at: pad)
            selectedPad = nil
            FeedbackCenter.shared.controlPressed()
        case .scenery:
            guard let landmark = nearestLandmark(to: point, view) else {
                notice = "No landmark there to remove"
                return
            }
            editScenery { $0.landmarks.remove(at: landmark) }
            selectedLandmark = nil
            FeedbackCenter.shared.controlPressed()
        case .slopes:
            let arc = nearestRail(to: point, view)?.arc
                ?? roadPlacement(point, view).map { $0.progress * track.totalLength }
            guard let arc else {
                notice = "No slope there to remove"
                return
            }
            let before = blueprint.slopes.count
            blueprint.slopes.removeAll { covers($0, arc) }
            if blueprint.slopes.count == before {
                notice = "No slope painted there"
            } else {
                bermStart = nil
                selectedSlope = nil
                FeedbackCenter.shared.controlPressed()
            }
        case .forks:
            blueprint.forks = []
            forkSplitSpot = nil
            forkJoinSpot = nil
            notice = "Fork removed"
        }
    }

    // The bitmap is clipped to the viewport, even at maximum zoom. Keep
    // world bounds so the last frame follows a pan until the next is ready.
    struct BermLayer: Sendable {
        let image: CGImage
        let world: CGRect

        func draw(in context: inout GraphicsContext, view: MapView) {
            let top = view.screen(SIMD2(world.minX, world.maxY))
            let size = CGSize(width: world.width * view.perUnit, height: world.height * view.perUnit)
            context.draw(Image(decorative: image, scale: 1), in: CGRect(origin: top, size: size))
        }
    }

    struct BermRequest: Equatable {
        let blueprint: TrackBlueprint
        let configuration: TrackConfiguration
        let unit: CGFloat
        let viewport: CGRect
        let scale: CGFloat

        init(blueprint: TrackBlueprint, configuration: TrackConfiguration, view: MapView, scale: CGFloat) {
            self.blueprint = blueprint
            self.configuration = configuration
            unit = view.perUnit
            let origin = view.screen(.zero)
            viewport = CGRect(x: -origin.x, y: origin.y - view.fit.size.height,
                              width: view.fit.size.width, height: view.fit.size.height).integral
            self.scale = min(2, scale)
        }
    }

    func renderBerms(_ request: BermRequest) async {
        let light = TrackScene.bridgeLight(track: track, scenery: scenery)
        let shadow = TrackScene.shadowOffset(awayFrom: light.position, track: track)
        let unit = request.unit
        let styles = (0 ... track.topTier).map { tier in
            TrackScene.bermWallWash([], road: tier == 0 ? TrackScene.tarmac : TrackScene.deckColor(tier: tier),
                                     configuration: configuration, pointsPerUnit: unit, shadow: shadow)
        }
        let job = Task.detached(priority: .userInitiated) { [track, configuration] in
            var layers: [Int: BermLayer] = [:]
            let quads = TrackScene.bermQuads(track: track, configuration: configuration, deformation: nil,
                                             range: track.samples.indices, pointsPerUnit: unit)
            let guides = TrackScene.lipGuides(track: track, configuration: configuration, deformation: nil,
                                              range: track.samples.indices, unit: unit)
            for tier in styles.indices {
                guard !Task.isCancelled, styles.indices.contains(tier) else { continue }
                var wall = styles[tier]
                wall.quads = quads.filter { $0.tier == tier }
                wall.guides = guides.filter { $0.tier == tier }
                let frame = wall.bounds.insetBy(dx: -5, dy: -5).integral.intersection(request.viewport)
                guard !frame.isEmpty, let image = TrackScene.paint([], in: frame, scale: request.scale, wall: wall) else { continue }
                let world = CGRect(x: frame.minX / unit, y: frame.minY / unit,
                                   width: frame.width / unit, height: frame.height / unit)
                layers[tier] = BermLayer(image: image, world: world)
            }
            return layers
        }
        let result = await withTaskCancellationHandler { await job.value } onCancel: { job.cancel() }
        if !Task.isCancelled { bermLayers = result }
    }

    func bermMidpoint(_ stretch: TrackBlueprint.BermStretch) -> Int? {
        guard let from = track.arcLength(of: stretch.from), var to = track.arcLength(of: stretch.to),
              track.totalLength > 0 else { return nil }
        if to < from { to += track.totalLength }
        let mid = ((from + to) / 2).truncatingRemainder(dividingBy: track.totalLength)
        return track.sampleIndex(atArcLength: mid)
    }

    func drawBermLabel(_ number: Int, in context: inout GraphicsContext, view: MapView) {
        let stretch = blueprint.berms[number]
        guard let index = bermMidpoint(stretch) else { return }
        guard track.jumpZone(stretch.side, at: index) == .clear else { return }
        let inward = -track.samples[index].normal * stretch.side.sign
        let at = view.screen(track.railPoint(stretch.side, index: index) + inward * (track.halfWidth(stretch.side, index: index) * 0.5))
        let text = Text(BermHeat.label(stretch, defaultWidth: configuration.bermBowlWidth, configuration: configuration)).font(.text(9, .bold)).foregroundColor(.white)
        let resolved = context.resolve(text)
        let size = resolved.measure(in: CGSize(width: 400, height: 40))
        let box = CGRect(x: at.x - size.width / 2 - 5, y: at.y - size.height / 2 - 3, width: size.width + 10, height: size.height + 6)
        context.fill(Path(roundedRect: box, cornerRadius: 5), with: .color(.black.opacity(0.65)))
        context.stroke(Path(roundedRect: box, cornerRadius: 5), with: .color(Self.violet), lineWidth: 1.5)
        context.draw(resolved, at: at)
    }

    func drawBermOutline(_ number: Int, in context: inout GraphicsContext, view: MapView, selected: Bool) {
        let stretch = blueprint.berms[number]
        let side = stretch.side
        let count = track.samples.count
        let samples = track.samples.indices.filter { track.tier($0) >= 0 && track.jumpZone(side, at: $0) == .clear && covers(stretch, track.samples[$0].arcLength) }
        guard samples.count >= 2 else { return }
        func rail(_ i: Int) -> CGPoint { view.screen(track.railPoint(side, index: i % count)) }
        func foot(_ i: Int) -> CGPoint {
            let index = i % count
            guard let face = TrackEngine.bowlProfile(side: side, index: index, track: track,
                                                     configuration: configuration) else { return rail(i) }
            let sample = track.samples[index]
            return view.screen(sample.point + sample.normal * (side.sign * face.visibleFoot))
        }
        // Split into runs of consecutive samples (a berm can wrap the lap).
        var runs: [[Int]] = []
        for i in samples {
            if let last = runs.last?.last, i == last + 1 { runs[runs.count - 1].append(i) } else { runs.append([i]) }
        }
        if runs.count > 1, runs[0][0] == 0, runs[runs.count - 1].last == count - 1 {
            let tail = runs.removeLast()
            runs[0] = tail + runs[0].map { $0 + count }
        }
        for run in runs where run.count >= 1 {
            let span = run + [run[run.count - 1] + 1]
            var band = Path()
            band.addLines(span.map(rail) + span.reversed().map(foot))
            band.closeSubpath()
            context.stroke(band, with: .color(Self.violet.opacity(selected ? 1 : 0.6)),
                           style: StrokeStyle(lineWidth: selected ? 1.8 : 1, lineJoin: .round))
        }
    }

    func covers(_ stretch: TrackBlueprint.BermStretch, _ arc: Double) -> Bool {
        guard let from = track.arcLength(of: stretch.from), var to = track.arcLength(of: stretch.to) else { return false }
        if to <= from { to += track.totalLength }
        let at = arc < from ? arc + track.totalLength : arc
        return at <= to
    }

    /// Takes hold of whatever the drag started on, or pans the map.
    private func grab(_ start: CGPoint, _ view: MapView) -> Drag? {
        switch tool {
        case .rails:
            guard let index = nearestHandle(to: start, view), let spot = handlePoint(blueprint.handles[index]) else { return nil }
            selected = index
            dragFrom = blueprint.handles[index].offset
            return hold(.handle(index), at: spot.knob, near: spot.index)
        case .berms:
            guard let end = nearestBermEnd(to: start, view) else { return nil }
            bermStart = nil
            return hold(.bermEnd(end.berm, from: end.from), at: end.at, near: nil)
        case .supercross:
            return grabSupercross(start, view)
        case .jumps:
            // One mode, one kind of handle: nothing else under the finger
            // can be taken by mistake, and a miss pans the map.
            switch jumpMode {
            case .aim:
                guard let aim = nearestThrowAim(to: start, view) else { return nil }
                focusedRhythm = aim.rhythm
                selectedThrowLink = aim.link
                selectedPocket = nil
                if blueprint.rhythms[aim.rhythm].throwAims == nil {
                    blueprint.rhythms[aim.rhythm].ensureThrowAims()
                }
                beginThrowAimDrag(rhythm: aim.rhythm, link: aim.link, view: view)
                FeedbackCenter.shared.tap()
                return hold(.throwAim(rhythm: aim.rhythm, link: aim.link), at: aim.launch, near: aim.sampleIndex)
            case .move:
                guard let pin = nearestPin(to: start, view) else { return nil }
                focusedRhythm = pin.rhythm
                selectedThrowLink = nil
                selectedPocket = pin.pocket
                FeedbackCenter.shared.tap()
                // The marker is the lip, which sits down the lap from the
                // pocket's own spot: grab the lip, and carry that lead.
                let marker = pinMarker(pin, flights: mappedTossFlights())
                pinLead = marker.lead
                return hold(.pin(rhythm: pin.rhythm, pocket: pin.pocket), at: track.railPoint(pin.side, index: marker.index), near: marker.index)
            case .ride:
                // On an anchor: move it. Anywhere else on or off the road
                // starts a fresh line; off the road the rail opens out to take it.
                makeRideLineEditable()
                if rideScissors {
                    // Scissors take every press: nothing under the finger
                    // is moved, the drag marks what to cut out.
                    let placement = track.placement(of: view.world(start))
                    stroke = [StrokePoint(
                        arc: placement.progress * track.totalLength,
                        across: rideAcross(placement),
                        sampleIndex: placement.sampleIndex
                    )]
                    return hold(.rideCut, at: view.world(start), near: placement.sampleIndex)
                }
                if let arm = nearestRideArm(to: start, view) {
                    FeedbackCenter.shared.tap()
                    rideFocus = arm.anchor
                    return hold(.rideArm(arm.anchor, forward: arm.forward), at: arm.world, near: arm.sampleIndex)
                }
                if let anchor = nearestRideAnchor(to: start, view) {
                    FeedbackCenter.shared.tap()
                    rideFocus = anchor.index
                    return hold(.rideAnchor(anchor.index), at: anchor.world, near: anchor.sampleIndex)
                }
                let placement = track.placement(of: view.world(start))
                stroke = [StrokePoint(
                    arc: placement.progress * track.totalLength,
                    across: rideAcross(placement),
                    sampleIndex: placement.sampleIndex
                )]
                return hold(.rideStroke, at: view.world(start), near: placement.sampleIndex)
            }
        case .islands:
            guard let island = nearestIsland(to: start, view) else { return nil }
            if let block = track.blocks.first(where: { $0.island == island }) {
                return hold(.island(island), at: islandCentre(block), near: block.sampleIndex)
            }
            if let poly = track.centreSpinePolyline(islandIndex: island), !poly.points.isEmpty {
                let centre = poly.points[poly.points.count / 2]
                return hold(.island(island), at: centre, near: poly.sampleIndex)
            }
            return nil
        case .slopes:
            return nil
        case .pads, .warps:
            guard let pad = padUnder(start, view) else { return nil }
            selectedPad = pad
            let centre = track.pads[pad].centre
            return hold(.pad(pad), at: track.samples[centre].point + track.samples[centre].normal * track.offset(across: track.pads[pad].across, at: centre), near: centre)
        case .scenery:
            guard let landmark = nearestLandmark(to: start, view) else { return nil }
            selectedLandmark = landmark
            return hold(.landmark(landmark), at: scenery.landmarks[landmark].position, near: nil)
        case .inside:
            makeRideLineEditable()
            if let arm = nearestRideArm(to: start, view) {
                FeedbackCenter.shared.tap()
                rideFocus = arm.anchor
                return hold(.rideArm(arm.anchor, forward: arm.forward), at: arm.world, near: arm.sampleIndex)
            }
            if let anchor = nearestRideAnchor(to: start, view) {
                FeedbackCenter.shared.tap()
                rideFocus = anchor.index
                return hold(.rideAnchor(anchor.index), at: anchor.world, near: anchor.sampleIndex)
            }
            guard let placement = roadPlacement(start, view) else { return nil }
            insideStart = nil
            stroke = [StrokePoint(
                arc: placement.progress * track.totalLength,
                across: track.across(offset: placement.offset, at: placement.sampleIndex),
                sampleIndex: placement.sampleIndex
            )]
            return hold(.stroke, at: view.world(start), near: placement.sampleIndex)
        case .forks:
            return nil
        }
    }

    private func hold(_ drag: Drag, at point: SIMD2<Double>, near hint: Int?) -> Drag {
        let placement = track.placement(of: point, near: hint)
        dragGrab = point
        dragStart = placement
        dragHint = placement.sampleIndex
        return drag
    }

    func panned(_ phase: UIGestureRecognizer.State, _ start: CGPoint, _ move: CGSize, _ view: MapView) {
        switch phase {
        case .began:
            notice = nil
            if let grabbed = grab(start, view) {
                drag = grabbed
                dragFit = view.fit
            } else {
                panStart = pan
            }
        case .changed:
            guard let drag, let dragStart else {
                pan = CGSize(width: panStart.width + move.width, height: panStart.height + move.height)
                return
            }
            // A landmark hangs in the sky, not on the road: it goes
            // wherever the finger does.
            if case .landmark(let index) = drag {
                guard scenery.landmarks.indices.contains(index) else { return }
                let at = dragGrab + view.world(move)
                editScenery {
                    $0.landmarks[index].x = (at.x * 100).rounded() / 100
                    $0.landmarks[index].y = (at.y * 100).rounded() / 100
                }
                return
            }
            if case .throwAim(let rhythm, let link) = drag {
                // The finger itself, not the launch dragged by the finger's
                // travel: the grab is on the knob, away from the launch.
                let finger = CGPoint(x: start.x + move.width, y: start.y + move.height)
                applyThrowAimDrag(rhythm: rhythm, link: link, finger: finger, view: view, launchWorld: dragGrab, sampleIndex: dragHint)
                return
            }
            // Where the grabbed thing is now: along the lap and across the
            // road, measured on the road under it, so it follows a corner.
            let placement = track.placement(of: dragGrab + view.world(move), near: dragHint)
            dragHint = placement.sampleIndex
            let arc = placement.progress * track.totalLength
            let spot = track.spot(atArcLength: arc)
            switch drag {
            case .throwAim:
                return
            case .supercross(let index):
                dragSupercross(index, toArc: arc)
            case .handle(let index):
                guard blueprint.handles.indices.contains(index) else { return }
                let side = blueprint.handles[index].side
                // No limit on the push: whatever the rail can't take, the
                // geometry eases back and the knob shows as asked → got.
                let offset = dragFrom + side.sign * (placement.offset - dragStart.offset)
                blueprint.handles[index].at = spot
                blueprint.handles[index].offset = (offset * 200).rounded() / 200
            case .bermEnd(let index, let from):
                guard blueprint.berms.indices.contains(index),
                      let other = track.arcLength(of: from ? blueprint.berms[index].to : blueprint.berms[index].from) else { return }
                // Forward from its start to its end, never flipped round the lap.
                var run = (from ? other - arc : arc - other).truncatingRemainder(dividingBy: track.totalLength)
                if run < 0 { run += track.totalLength }
                guard run >= 0.1, run <= track.totalLength / 2 else { return }
                guard !track.overlapsJump(blueprint.berms[index].side, from: from ? arc : other, to: from ? other : arc) else {
                    notice = "Keep the jump approach clear."
                    return
                }
                if from { blueprint.berms[index].from = spot } else { blueprint.berms[index].to = spot }
            case .pin(let rhythm, let pocket):
                guard blueprint.rhythms.indices.contains(rhythm), blueprint.rhythms[rhythm].pockets.indices.contains(pocket) else { return }
                blueprint.rhythms[rhythm].pockets[pocket] = track.spot(atArcLength: arc - pinLead)
            case .island(let index):
                guard blueprint.islands.indices.contains(index) else { return }
                let across = track.across(offset: placement.offset, at: placement.sampleIndex)
                blueprint.islands[index].at = spot
                blueprint.islands[index].across = (across * 50).rounded() / 50
            case .pad(let index):
                guard blueprint.pads.indices.contains(index) else { return }
                let across = track.across(offset: placement.offset, at: placement.sampleIndex)
                blueprint.pads[index].at = spot
                blueprint.pads[index].across = (across * 50).rounded() / 50
            case .landmark:
                return
            case .rideAnchor(let index):
                // An inside line stays on the road; a ride line may go past a rail.
                moveRideAnchor(index, arc: arc, across: editingInside ? max(-1, min(1, rideAcross(placement))) : rideAcross(placement))
            case .rideArm(let index, let forward):
                moveRideArm(index, forward: forward, arc: arc, across: editingInside ? max(-1, min(1, rideAcross(placement))) : rideAcross(placement))
            case .stroke, .rideStroke, .rideCut:
                guard let last = stroke.last, lapGap(arc, last.arc) >= Self.strokeStep else { return }
                stroke.append(StrokePoint(
                    arc: arc,
                    across: drag == .rideStroke || drag == .rideCut
                        ? rideAcross(placement)
                        : track.across(offset: placement.offset, at: placement.sampleIndex),
                    sampleIndex: placement.sampleIndex
                ))
            }
        default:
            if case .throwAim(let rhythm, let link) = drag {
                finalizeThrowAimDrag(rhythm: rhythm, link: link)
            }
            if drag == .stroke { finishStroke() }
            if drag == .rideStroke { finishRideStroke() }
            if drag == .rideCut { finishRideCut() }
            drag = nil
            dragStart = nil
            dragFit = nil
        }
    }

    /// Arc length between the points of a drawn line.
    static let strokeStep = 0.08

    private func finishStroke() {
        defer { stroke = [] }
        guard stroke.count >= 2 else {
            notice = "Draw further along the road for an inside line"
            return
        }
        // A few anchors with a smooth curve through them, as a tapped berm
        // is smooth, and editable like a ride line. Across is on the uncut
        // road, the scale the lanes are laid on.
        let points = stroke.map { point in
            (arc: point.arc, across: track.insideLineAcross(offset: track.offset(across: point.across, at: point.sampleIndex), at: point.sampleIndex))
        }
        let anchored = anchoredRideLine(points, pull: 0, cut: false)
        blueprint.insideLines.append(.init(points: anchored.points, curve: true))
        insideLineIndex = blueprint.insideLines.count - 1
        rideFocus = nil
        notice = "Inside line drawn · drag its points to fix it · tap it to add one"
    }

    /// Across the uncut road for the ride stroke, allowed well past the rail:
    /// wherever it goes out, the rail opens to take it.
    private func rideAcross(_ placement: TrackGeometry.Placement) -> Double {
        // An inside line is laid on the road's own width, not its rails.
        if editingInside { return track.insideLineAcross(offset: placement.offset, at: placement.sampleIndex) }
        let width = placement.offset >= 0 ? track.uncutLeft[placement.sampleIndex] : track.uncutRight[placement.sampleIndex]
        guard width > 1e-9 else { return 0 }
        let limit = TrackBlueprint.rideOvershoot
        return max(-limit, min(limit, placement.offset / width))
    }

    private func finishRideStroke() {
        defer { stroke = [] }
        guard stroke.count >= 4 else {
            notice = "Draw further along the road for a ride line"
            return
        }
        var next = blueprint
        // A fresh stroke is a new line beside the others: no cut (the
        // toggle under it opts in), as a few anchors to fix it up with.
        next.rideLines.append(anchoredRideLine(stroke.map { (arc: $0.arc, across: $0.across) },
                                               pull: TrackBlueprint.RideLine.defaultPull, cut: false))
        let laid = TrackGeometry(blueprint: next)
        guard laid.rideStrengths.last?.contains(where: { $0 > 0 }) == true else {
            notice = "That line didn't take · draw it along the road, not across"
            return
        }
        blueprint = next
        rideLineIndex = next.rideLines.count - 1
        rideFocus = max(0, (next.rideLines.last?.points.count ?? 1) / 2)
        let opened = laid.leftWidth.indices.contains { laid.leftWidth[$0] > laid.uncutLeft[$0] + 1e-6 || laid.rightWidth[$0] > laid.uncutRight[$0] + 1e-6 }
        notice = opened
            ? "Line \(next.rideLines.count) drawn · drag a point or its square handles · each cutout past the rail is a jump"
            : "Line \(next.rideLines.count) drawn · drag a point or its square handles past a rail to cut a jump"
        FeedbackCenter.shared.controlPressed()
    }

    func pinched(_ phase: UIGestureRecognizer.State, _ scale: CGFloat, _ anchor: CGPoint, _ view: MapView) {
        switch phase {
        case .began:
            pinchStart = (zoom, pan, anchor)
        case .changed:
            guard let start = pinchStart else { return }
            let next = min(Self.maximumZoom, max(1, start.zoom * scale))
            let middle = CGPoint(x: view.fit.size.width / 2, y: view.fit.size.height / 2)
            // Whatever was under the fingers when the pinch began stays under them.
            let ratio = next / start.zoom
            zoom = next
            pan = CGSize(
                width: anchor.x - middle.x - (start.anchor.x - middle.x - start.pan.width) * ratio,
                height: anchor.y - middle.y - (start.anchor.y - middle.y - start.pan.height) * ratio
            )
        default:
            pinchStart = nil
        }
    }

    func scrolled(_ phase: UIGestureRecognizer.State, _ move: CGSize) {
        switch phase {
        case .began:
            panStart = pan
        case .changed:
            pan = CGSize(width: panStart.width + move.width, height: panStart.height + move.height)
        default:
            break
        }
    }

    // MARK: - Drawing

    /// The sky's colour and its landmarks, under everything else.
    func drawScenery(in context: inout GraphicsContext, view: MapView) {
        let sky = scenery
        context.fill(Path(CGRect(origin: .zero, size: view.fit.size)), with: .color(Color(uiColor: SceneryArt.background(sky.theme))))
        if let glow = SceneryArt.sky(sky, size: view.fit.size) {
            context.draw(Image(uiImage: glow), in: CGRect(origin: .zero, size: view.fit.size))
        }
        for landmark in sky.landmarks {
            let centre = view.screen(landmark.position)
            let half = CGFloat(landmark.size * view.perUnit) * SceneryArt.scale(landmark.kind) * SceneryArt.extent(landmark.kind)
            guard half > 1 else { continue }
            // Wholly off the glass, whatever its turn (1.5 covers the
            // square's diagonal): zoomed in, don't paint an image unseen.
            let reach = half * 1.5
            guard centre.x + reach > 0, centre.x - reach < view.fit.size.width,
                  centre.y + reach > 0, centre.y - reach < view.fit.size.height else { continue }
            let image = SceneryArt.image(landmark.kind, hue: landmark.hue, pixels: min(1024, half * 2 * 2))
            var layer = context
            layer.opacity = SceneryArt.alpha(landmark.kind)
            layer.translateBy(x: centre.x, y: centre.y)
            // SpriteKit turns counter-clockwise with y up; the map's y runs down.
            layer.rotate(by: .radians(-landmark.turn))
            layer.draw(Image(uiImage: image), in: CGRect(x: -half, y: -half, width: half * 2, height: half * 2))
        }
    }

    /// Rings over each landmark while the scenery tool is up, so a faint
    /// nebula can still be found and grabbed.
    func drawLandmarkMarks(in context: inout GraphicsContext, view: MapView) {
        for (index, landmark) in scenery.landmarks.enumerated() {
            let centre = view.screen(landmark.position)
            let radius = max(10, CGFloat(landmark.size * view.perUnit))
            let ring = Path(ellipseIn: CGRect(x: centre.x - radius, y: centre.y - radius, width: radius * 2, height: radius * 2))
            let chosen = index == selectedLandmark
            context.stroke(ring, with: .color(.white.opacity(chosen ? 0.9 : 0.35)), style: StrokeStyle(lineWidth: chosen ? 2 : 1, dash: chosen ? [] : [4, 4]))
        }
    }

    /// Gravity slopes on one level: green deepening toward the low rail,
    /// as far across as the pull is strong, and arrows pointing downhill.
    /// Chevrons at each spine end: the eased ramp onto the track.
    private func drawSpineEntries(poly: [SIMD2<Double>], in context: inout GraphicsContext, view: MapView) {
        guard poly.count >= 2 else { return }
        for ends in [(poly[0], poly[1]), (poly[poly.count - 1], poly[poly.count - 2])] {
            let tip = view.screen(ends.0)
            let back = view.screen(ends.1)
            let dx = tip.x - back.x, dy = tip.y - back.y
            let len = max(1, hypot(dx, dy))
            let ux = dx / len, uy = dy / len
            let wing = 9.0
            var arrow = Path()
            arrow.move(to: tip)
            arrow.addLine(to: CGPoint(x: tip.x - ux * 14 - uy * wing, y: tip.y - uy * 14 + ux * wing))
            arrow.move(to: tip)
            arrow.addLine(to: CGPoint(x: tip.x - ux * 14 + uy * wing, y: tip.y - uy * 14 - ux * wing))
            context.stroke(arrow, with: .color(Self.mint.opacity(0.85)), style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
        }
    }

    private func drawSlopes(in context: inout GraphicsContext, view: MapView, indices: [Int], level: Int) {
        let alpha = tool == .slopes ? 1.0 : 0.6
        for (slot, index) in indices.enumerated() where track.tier(index) == level {
            let next = indices[(slot + 1) % indices.count]
            let slope = simd_length(track.slopeVector(at: index)), onward = simd_length(track.slopeVector(at: next))
            let low: RailSide = track.slope(at: index) >= 0 ? .left : .right
            guard slope > 0.02, onward > 0.02, (track.slope(at: next) >= 0 ? RailSide.left : .right) == low, track.tier(next) == level else { continue }
            // The pull is the same across the whole road, so the shade covers
            // it edge to edge; strength shows as how deep the green is.
            let high: RailSide = low == .left ? .right : .left
            var quad = Path()
            quad.addLines([
                view.screen(track.railPoint(low, index: index)),
                view.screen(track.railPoint(low, index: next)),
                view.screen(track.railPoint(high, index: next)),
                view.screen(track.railPoint(high, index: index)),
            ])
            quad.closeSubpath()
            let strength = min(1, (slope + onward) / 2 / 2)
            context.fill(quad, with: .color(Self.slopeGreen.opacity((0.08 + 0.30 * strength) * alpha)))
        }

        // Arrows every so often down the middle of the road.
        var arrows = Path()
        var last = -Double.infinity
        for index in indices where track.tier(index) == level {
            let pull = track.slopeVector(at: index)
            let slope = simd_length(pull)
            let arc = track.samples[index].arcLength
            guard slope > 0.05 else { continue }
            // Spaced on screen, so the arrows never pile into a zigzag zoomed out.
            guard arc - last > max(0.5, 30 / view.perUnit) || arc < last else { continue }
            last = arc
            let sample = track.samples[index]
            let centre = view.screen(sample.point)
            let downhill = view.screen(sample.point + pull / slope)
            var direction = CGVector(dx: downhill.x - centre.x, dy: downhill.y - centre.y)
            let length = max(0.001, hypot(direction.dx, direction.dy))
            direction = CGVector(dx: direction.dx / length, dy: direction.dy / length)
            let road = CGFloat((track.halfWidth(.left, index: index) + track.halfWidth(.right, index: index)) * view.perUnit)
            let size = min(4 + 5 * CGFloat(min(1, slope)), max(3, road * 0.3))
            let tip = CGPoint(x: centre.x + direction.dx * size, y: centre.y + direction.dy * size)
            let back = CGPoint(x: centre.x - direction.dx * size * 0.4, y: centre.y - direction.dy * size * 0.4)
            arrows.move(to: CGPoint(x: back.x - direction.dy * size * 0.8, y: back.y + direction.dx * size * 0.8))
            arrows.addLine(to: tip)
            arrows.addLine(to: CGPoint(x: back.x + direction.dy * size * 0.8, y: back.y - direction.dx * size * 0.8))
        }
        context.stroke(arrows, with: .color(Self.slopeGreen.opacity(0.95 * alpha)), style: StrokeStyle(lineWidth: 2.2, lineCap: .round, lineJoin: .round))
    }

    /// A smooth curve through every point: a Catmull-Rom spline as cubic
    /// Beziers, so a line through the track's samples shows no chords.
    static func addSmoothCurve(_ path: inout Path, _ points: [CGPoint], move: Bool) {
        guard let first = points.first else { return }
        if move { path.move(to: first) } else { path.addLine(to: first) }
        guard points.count > 1 else { return }
        for i in 0 ..< points.count - 1 {
            let p0 = points[max(0, i - 1)], p1 = points[i], p2 = points[i + 1], p3 = points[min(points.count - 1, i + 2)]
            path.addCurve(to: p2,
                          control1: CGPoint(x: p1.x + (p2.x - p0.x) / 6, y: p1.y + (p2.y - p0.y) / 6),
                          control2: CGPoint(x: p2.x - (p3.x - p1.x) / 6, y: p2.y - (p3.y - p1.y) / 6))
        }
    }

    /// A closed smooth band: out along one edge, back along the other.
    static func addSmoothRibbon(_ path: inout Path, _ edge: [CGPoint], _ other: [CGPoint]) {
        guard edge.count >= 2, other.count == edge.count else { return }
        addSmoothCurve(&path, edge, move: true)
        addSmoothCurve(&path, other.reversed(), move: false)
        path.closeSubpath()
    }

    /// The ride line in green over the road, and the road it cut away as a
    /// dashed ghost of the old rails.
    func drawRideLine(in context: inout GraphicsContext, view: MapView, indices: [Int]) {
        let riding = tool == .jumps && jumpMode == .ride
        if track.hasRideLine {
            var ghost = Path()
            var line = Path()
            var others = Path()
            for (slot, index) in indices.enumerated() {
                let next = indices[(slot + 1) % indices.count]
                let sample = track.samples[index]
                let after = track.samples[next]
                for side in RailSide.allCases {
                    let uncut = side == .left ? track.uncutLeft : track.uncutRight
                    let width = side == .left ? track.leftWidth : track.rightWidth
                    guard uncut[index] - width[index] > 0.01 || uncut[next] - width[next] > 0.01 else { continue }
                    ghost.move(to: view.screen(sample.point + sample.normal * side.sign * uncut[index]))
                    ghost.addLine(to: view.screen(after.point + after.normal * side.sign * uncut[next]))
                }
                for number in track.rideStrengths.indices {
                    let strength = track.rideStrengths[number], offset = track.rideOffsets[number]
                    guard strength[index] > 0.05, strength[next] > 0.05 else { continue }
                    if number == activeRide {
                        line.move(to: view.screen(sample.point + sample.normal * offset[index]))
                        line.addLine(to: view.screen(after.point + after.normal * offset[next]))
                    } else {
                        others.move(to: view.screen(sample.point + sample.normal * offset[index]))
                        others.addLine(to: view.screen(after.point + after.normal * offset[next]))
                    }
                }
            }
            context.stroke(ghost, with: .color(.white.opacity(riding ? 0.4 : 0.22)), style: StrokeStyle(lineWidth: 1, dash: [3, 4]))
            // The line being edited stands out; the others sit back until tapped.
            context.stroke(others, with: .color(Self.slopeGreen.opacity(riding ? 0.5 : 0.6)), style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
            context.stroke(line, with: .color(Self.slopeGreen.opacity(riding ? 0.95 : 0.6)), style: StrokeStyle(lineWidth: riding ? 3 : 2, lineCap: .round, lineJoin: .round))
            drawRideJumps(in: &context, view: view, riding: riding)
            if riding { drawRideAnchors(in: &context, view: view) }
        }
        guard riding, stroke.count >= 1 else { return }
        var path = Path()
        for (number, point) in stroke.enumerated() {
            let sample = track.samples[point.sampleIndex]
            let at = view.screen(sample.point + sample.normal * track.uncutOffset(across: point.across, at: point.sampleIndex))
            if number == 0 { path.move(to: at) } else { path.addLine(to: at) }
        }
        if drag == .rideCut {
            // The part being cut out, in red under a lighter dash.
            context.stroke(path, with: .color(Color(red: 1, green: 0.28, blue: 0.3).opacity(0.9)), style: StrokeStyle(lineWidth: 8, lineCap: .round, lineJoin: .round))
            context.stroke(path, with: .color(.white), style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round, dash: [3, 5]))
            return
        }
        context.stroke(path, with: .color(.white), style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round, dash: [6, 4]))
    }

    /// Each cutout as a jump: its rail in the jump mint, a pin at its
    /// deepest point, and the throw the race makes off it -- arrow and
    /// dashed guideline, flown through the engine like a rhythm pocket's.
    func drawRideJumps(in context: inout GraphicsContext, view: MapView, riding: Bool) {
        let alpha = riding ? 1.0 : 0.6
        for (number, cutout) in track.rideCutouts.enumerated() {
            let at = view.screen(track.railPoint(cutout.side, index: cutout.peak))
            let dot = Path(ellipseIn: CGRect(x: at.x - 5, y: at.y - 5, width: 10, height: 10))
            context.fill(dot, with: .color(Self.mint.opacity(alpha)))
            context.stroke(dot, with: .color(.black.opacity(0.8)), lineWidth: 1.5)
            if riding {
                context.draw(Text("\(number + 1)").font(.text(12, .bold)).foregroundStyle(.white),
                             at: CGPoint(x: at.x, y: at.y - 14))
                if number == landingIndex {
                    context.stroke(Path(ellipseIn: CGRect(x: at.x - 8, y: at.y - 8, width: 16, height: 16)),
                                   with: .color(.white), lineWidth: 2)
                }
            }
        }
        for flight in rideTossFlights() {
            let (from, tip) = arrowEnds(flight, view)
            var guide = Path()
            guide.move(to: from)
            for point in flight.path.dropFirst() { guide.addLine(to: view.screen(point)) }
            context.stroke(guide, with: .color(Self.mint.opacity(0.75 * alpha)), style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
            if let landed = flight.landing {
                let dot = view.screen(landed)
                context.fill(Path(ellipseIn: CGRect(x: dot.x - 4, y: dot.y - 4, width: 8, height: 8)), with: .color(Self.mint.opacity(alpha)))
            }
            let angle = atan2(tip.y - from.y, tip.x - from.x)
            let head: CGFloat = 7 + 5 * CGFloat(flight.toss.strength)
            var arrow = Path()
            arrow.move(to: from)
            arrow.addLine(to: tip)
            arrow.move(to: CGPoint(x: tip.x - head * cos(angle - 0.45), y: tip.y - head * sin(angle - 0.45)))
            arrow.addLine(to: tip)
            arrow.addLine(to: CGPoint(x: tip.x - head * cos(angle + 0.45), y: tip.y - head * sin(angle + 0.45)))
            let width = 2 + 3 * CGFloat(flight.toss.strength)
            context.stroke(arrow, with: .color(.black.opacity(0.75 * alpha)), style: StrokeStyle(lineWidth: width + 3, lineCap: .round, lineJoin: .round))
            context.stroke(arrow, with: .color(Self.mint.opacity(0.92 * alpha)), style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
        }
    }

    /// Each crossing that was stacked or can't be: a ring round it, red
    /// where two roads still share a level, and each road's tier written
    /// beside it so the pilot sees which goes over.
    private func drawCrossings(in context: inout GraphicsContext, view: MapView) {
        for crossing in track.crossings where crossing.restacked || crossing.problem != nil {
            let centre = view.screen(crossing.point)
            let unsafe = crossing.problem != nil
            let radius: CGFloat = 16
            let ring = Path(ellipseIn: CGRect(x: centre.x - radius, y: centre.y - radius, width: radius * 2, height: radius * 2))
            context.stroke(ring, with: .color(unsafe ? .red : .cyan), style: StrokeStyle(lineWidth: unsafe ? 3 : 1.5, dash: unsafe ? [] : [4, 3]))
            for pass in crossing.passes {
                // Just past where the road leaves the overlap.
                let count = track.samples.count
                let index = (pass.last + 6) % count
                let spot = view.screen(track.samples[index].point)
                let label = Text("\(pass.tier)").font(.text(11, .heavy)).foregroundColor(unsafe ? .red : .white)
                context.draw(label, at: spot)
            }
        }
    }

    func draw(in context: inout GraphicsContext, view: MapView) {
        let count = track.samples.count
        let step = zoom > 3 ? 1 : 2
        let indices = Array(stride(from: 0, to: count, by: step))
        let left = indices.map { view.screen(track.railPoint(.left, index: $0)) }
        let right = indices.map { view.screen(track.railPoint(.right, index: $0)) }

        // The ground and everything on it first, then the decks, so a
        // bridge covers the road it crosses -- berms and all.
        let runs = track.levelRuns(indices, length: 8)
        for level in 0 ... track.topTier {
            let raised = level > 0
            // One fill per level: runs filled one by one each half-cleared
            // the seam they share, leaving a hairline of the berm beneath.
            var tarmac = Path()
            for run in runs where run.level == level {
                tarmac.addLines(run.slots.map { left[$0] } + run.slots.reversed().map { right[$0] })
                tarmac.closeSubpath()
            }
            // Raised road overlaps stay translucent in the builder so the
            // ground-level route remains visible beneath bridges and crossings.
            context.fill(tarmac, with: .color(.white.opacity(raised ? 0.045 : 0.12)))
            drawSlopes(in: &context, view: view, indices: indices, level: level)
            bermLayers[level]?.draw(in: &context, view: view)
            for run in runs where run.level == level {
                var rails = Path()
                rails.addLines(run.slots.map { left[$0] })
                rails.move(to: right[run.slots[0]])
                rails.addLines(run.slots.map { right[$0] })
                context.stroke(rails, with: .color(tint.opacity(0.85)), lineWidth: 1.2)
            }
            // Berms as the rail actually carries them, merges and all.
            for side in RailSide.allCases {
                let berm = track.bermLine(side, indices: indices, rail: side == .left ? left : right, level: level)
                context.stroke(berm, with: .color(Self.violet.opacity(0.65)), style: StrokeStyle(lineWidth: 1.3, lineCap: .round))
            }
            // A hairpin's outside hill in orange, so the U-turn stands out.
            var hairpin = Path()
            // A bank turn's banked way in in gold.
            var bank = Path()
            for (slot, index) in indices.enumerated() where track.inHairpin[index] && track.tier(index) == level {
                let next = indices[(slot + 1) % indices.count]
                guard track.inHairpin[next] else { continue }
                let banked = track.bankTurn[index] != 0
                guard banked || track.hairpinHill[index] != 0 else { continue }
                for side in RailSide.allCases where track.isBermed(side, at: index) {
                    let rail = side == .left ? left : right
                    if banked {
                        bank.move(to: rail[slot])
                        bank.addLine(to: rail[(slot + 1) % indices.count])
                    } else {
                        hairpin.move(to: rail[slot])
                        hairpin.addLine(to: rail[(slot + 1) % indices.count])
                    }
                }
            }
            context.stroke(hairpin, with: .color(Self.hairpinAmber), style: StrokeStyle(lineWidth: 4.5, lineCap: .round))
            context.stroke(bank, with: .color(Self.bankGold), style: StrokeStyle(lineWidth: 4.5, lineCap: .round))
            // Inside berms where they hold: down the middle, or wherever
            // across the road a line was drawn. Each is a lens that swells
            // with its strength, so its Silk swell shows here as in the race
            // (Ian 2026-12-06: a constant-width line read as unchanged). The
            // lens is as wide as the rut holds at full strength, with a faint
            // band out to where it lets go, so Width and Thickness show
            // (Ian 2026-12-20: "I would like to be able to control how
            // wide"). Each run is one smooth ribbon through its samples, not
            // a quad per sample (Ian 2026-12-20: "I still want the Bezier
            // curves to be smoother than this").
            var inside = Path()
            var swell = Path()
            var grab = Path()
            let least = 3 / max(Double(view.perUnit), 1e-6)
            for lane in track.insideLanes.indices {
                let strength = track.insideLanes[lane].strength
                var run: [Int] = []
                func flush() {
                    defer { run = [] }
                    guard run.count >= 2 else { return }
                    var centre: [CGPoint] = [], coreOut: [CGPoint] = [], coreIn: [CGPoint] = [], reachOut: [CGPoint] = [], reachIn: [CGPoint] = []
                    for (number, index) in run.enumerated() {
                        let at = track.insideBermPoint(lane: lane, at: index)
                        let screen = view.screen(at)
                        // Thin to a point every couple of screen points so the
                        // spline through them is smooth, keeping both ends.
                        if number > 0, number < run.count - 1, let last = centre.last,
                           hypot(screen.x - last.x, screen.y - last.y) < 2 { continue }
                        let sample = track.samples[index]
                        let width = track.lineWidth.indices.contains(index) ? track.lineWidth[index] : 0
                        let reach = 0.35 * width * min(2.5, max(0.2, track.insideLanes[lane].thickness(at: index))) * strength[index]
                        let core = max(least * strength[index], 0.55 * reach)
                        // On the road only: a band never spills past a rail.
                        let offset = track.insideLanes[lane].offset[index]
                        let leftRail = track.halfWidth(.left, index: index), rightRail = -track.halfWidth(.right, index: index)
                        func edge(_ by: Double) -> CGPoint {
                            view.screen(sample.point + sample.normal * min(leftRail, max(rightRail, offset + by)))
                        }
                        centre.append(screen)
                        coreOut.append(edge(core))
                        coreIn.append(edge(-core))
                        reachOut.append(edge(reach))
                        reachIn.append(edge(-reach))
                    }
                    Self.addSmoothRibbon(&swell, coreOut, coreIn)
                    Self.addSmoothRibbon(&grab, reachOut, reachIn)
                    Self.addSmoothCurve(&inside, centre, move: true)
                }
                for index in indices {
                    if track.tier(index) == level, strength.indices.contains(index), strength[index] > 0.02 {
                        run.append(index)
                    } else {
                        flush()
                    }
                }
                flush()
            }
            context.fill(grab, with: .color(Self.insideBlue.opacity(tool == .inside ? 0.12 : 0.07)))
            context.fill(swell, with: .color(Self.insideBlue.opacity(tool == .inside ? 0.38 : 0.26)))
            context.stroke(inside, with: .color(Self.insideBlue.opacity(tool == .inside ? 1 : 0.7)), style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
        }

        // Preview the same continuous strip and bristle angles as the race.
        if !track.rhythmPockets.isEmpty || !track.rideCutouts.isEmpty {
            var brush = Path()
            for side in RailSide.allCases {
                for i in track.samples.indices {
                    guard let lean = track.jumpZone(side, at: i).lean else { continue }
                    let edge = track.railPoint(side, index: i)
                    brush.move(to: view.screen(edge))
                    brush.addLine(to: view.screen(track.railPoint(side, index: (i + 1) % count)))
                    if i.isMultiple(of: 3) {
                        let sample = track.samples[i]
                        brush.move(to: view.screen(edge))
                        brush.addLine(to: view.screen(edge + sample.tangent * (0.02 * lean) - sample.normal * (0.06 * side.sign)))
                    }
                }
            }
            context.stroke(brush, with: .color(Self.mint), style: StrokeStyle(lineWidth: 1.4, lineCap: .round))
        }
        drawRideLine(in: &context, view: view, indices: indices)
        drawSupercrossMounds(in: &context, view: view)
        drawCrossings(in: &context, view: view)

        // Where each painted inside berm starts and ends.
        if tool == .inside {
            if let chosen = selectedInside, let berms = blueprint.insideBerms, berms.indices.contains(chosen) {
                let lit = track.samples.indices.filter { covers(berms[chosen], track.samples[$0].arcLength) }
                var band = Path()
                for (number, index) in lit.enumerated() {
                    let at = view.screen(track.insideBermPoint(lane: 0, at: index))
                    if number == 0 || lit[number - 1] != index - 1 { band.move(to: at) } else { band.addLine(to: at) }
                }
                context.stroke(band, with: .color(.white.opacity(0.85)), style: StrokeStyle(lineWidth: 6, lineCap: .round, lineJoin: .round))
                context.stroke(band, with: .color(Self.insideBlue), style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
            }
            for stretch in blueprint.insideBerms ?? [] {
                for spot in [stretch.from, stretch.to] {
                    guard let arc = track.arcLength(of: spot) else { continue }
                    let point = view.screen(track.samples[track.sampleIndex(atArcLength: arc)].point)
                    context.fill(Path(ellipseIn: CGRect(x: point.x - 4, y: point.y - 4, width: 8, height: 8)), with: .color(.white))
                    context.stroke(Path(ellipseIn: CGRect(x: point.x - 4, y: point.y - 4, width: 8, height: 8)), with: .color(Self.insideBlue), lineWidth: 2)
                }
            }
            // The edited line's anchors and the focused anchor's arms.
            drawRideAnchors(in: &context, view: view)
            // An old freehand line's ends (until it is turned into anchors).
            for line in blueprint.insideLines where line.curve != true {
                for spot in [line.points.first, line.points.last].compactMap({ $0 }) {
                    guard let arc = track.arcLength(of: spot.at) else { continue }
                    let index = track.sampleIndex(atArcLength: arc)
                    let point = view.screen(track.samples[index].point + track.samples[index].normal * track.insideLineOffset(across: spot.across, at: index))
                    context.fill(Path(ellipseIn: CGRect(x: point.x - 4, y: point.y - 4, width: 8, height: 8)), with: .color(.white))
                    context.stroke(Path(ellipseIn: CGRect(x: point.x - 4, y: point.y - 4, width: 8, height: 8)), with: .color(Self.insideBlue), lineWidth: 2)
                }
            }
            // The line being drawn.
            if stroke.count >= 1 {
                var path = Path()
                for (number, point) in stroke.enumerated() {
                    let sample = track.samples[point.sampleIndex]
                    let at = view.screen(sample.point + sample.normal * track.offset(across: point.across, at: point.sampleIndex))
                    if number == 0 { path.move(to: at) } else { path.addLine(to: at) }
                }
                context.stroke(path, with: .color(.white), style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round, dash: [6, 4]))
            }
            if let start = insideStart {
                let point = view.screen(track.samples[track.sampleIndex(atArcLength: start)].point)
                let ring = Path(ellipseIn: CGRect(x: point.x - 9, y: point.y - 9, width: 18, height: 18))
                context.fill(ring, with: .color(Self.insideBlue))
                context.stroke(ring, with: .color(.white), lineWidth: 2)
            }
        }

        // The piece picked in the builder's list.
        drawPieceHighlight(in: &context, view: view)

        // Islands: solid, rounded at both ends, as wide as they stand.
        for block in track.blocks where block.spine.count >= 1 {
            var spine = Path()
            spine.addLines(block.spine.map { view.screen($0) })
            if block.spine.count == 1, let only = block.spine.first { spine.addLine(to: view.screen(only)) }
            let width = CGFloat(block.radius * 2 * view.perUnit)
            let chosen = tool == .islands && selectedIsland == block.island
            let grabbed = drag == .island(block.island)
            context.stroke(spine, with: .color(chosen || grabbed ? .white : .black.opacity(0.85)), style: StrokeStyle(lineWidth: width + (chosen || grabbed ? 5 : 3), lineCap: .round, lineJoin: .round))
            context.stroke(spine, with: .color(Self.rock.opacity(tool == .islands ? 1 : 0.8)), style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
        }

        // Centre spines are not solid blocks: they ride the centreline arrays.
        for index in blueprint.islands.indices where blueprint.islands[index].isSpine {
            guard let poly = track.centreSpinePolyline(islandIndex: index), poly.points.count >= 2 else { continue }
            var path = Path()
            path.addLines(poly.points.map { view.screen($0) })
            let faceWidth = CGFloat(max(0.08, poly.grindHalf * 2.8) * view.perUnit)
            let grindWidth = CGFloat(max(0.03, poly.grindHalf * 0.55) * view.perUnit)
            let chosen = tool == .islands && selectedIsland == index
            let grabbed = drag == .island(index)
            let halo = chosen || grabbed ? 5.0 : 3.0
            context.stroke(path, with: .color(chosen || grabbed ? .white : .black.opacity(0.85)),
                           style: StrokeStyle(lineWidth: faceWidth + halo, lineCap: .round, lineJoin: .round))
            context.stroke(path, with: .color(Self.mint.opacity(tool == .islands ? 0.95 : 0.7)),
                           style: StrokeStyle(lineWidth: faceWidth, lineCap: .round, lineJoin: .round))
            context.stroke(path, with: .color(.white.opacity(0.9)),
                           style: StrokeStyle(lineWidth: grindWidth + (chosen ? 2 : 0), lineCap: .round, lineJoin: .round))
            drawSpineEntries(poly: poly.points, in: &context, view: view)
        }

        // Slope pads: a soft green patch with a chevron pointing the pull.
        // Time warps: a violet pocket with rings drawn in toward its heart.
        for index in track.pads.indices {
            let outline = track.padOutline(index)
            guard outline.count > 2 else { continue }
            var patch = Path()
            patch.addLines(outline.map { view.screen($0) })
            patch.closeSubpath()
            if track.isWarp(index) {
                drawWarp(index, outline: outline, patch: patch, in: &context, view: view)
                continue
            }
            let chosen = tool == .pads && selectedPad == index
            let grabbed = drag == .pad(index)
            context.fill(patch, with: .color(Self.slopeGreen.opacity(tool == .pads ? 0.45 : 0.25)))
            context.stroke(patch, with: .color(chosen || grabbed ? .white : Self.slopeGreen.opacity(0.9)), style: StrokeStyle(lineWidth: chosen || grabbed ? 2.5 : 1.2, lineJoin: .round))
            let field = track.pads[index]
            let sample = track.samples[field.centre]
            let from = sample.point + sample.normal * track.offset(across: field.across, at: field.centre)
            let heading = sample.tangent * cos(field.radians) + sample.normal * sin(field.radians)
            let a = view.screen(from - heading * 0.12), b = view.screen(from + heading * 0.12)
            var arrow = Path()
            arrow.move(to: a)
            arrow.addLine(to: b)
            let angle = atan2(Double(b.y - a.y), Double(b.x - a.x))
            for side in [-0.5, 0.5] {
                arrow.move(to: b)
                arrow.addLine(to: CGPoint(x: b.x - CGFloat(cos(angle + side)) * 7, y: b.y - CGFloat(sin(angle + side)) * 7))
            }
            context.stroke(arrow, with: .color(.white.opacity(0.9)), style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
        }

        // Rhythm pins and their throws, up or down by the Jumps mode.
        drawJumps(in: &context, view: view)

        // Leave the selected face visible underneath the live controls.
        if tool == .berms {
            for number in blueprint.berms.indices where number != selectedBerm && number != hoveredBerm {
                drawBermLabel(number, in: &context, view: view)
            }
            if let hover = hoveredBerm, hover != selectedBerm, blueprint.berms.indices.contains(hover) {
                drawBermOutline(hover, in: &context, view: view, selected: false)
            }
            if let chosen = selectedBerm, blueprint.berms.indices.contains(chosen) {
                drawBermOutline(chosen, in: &context, view: view, selected: true)
            }
        }

        // Where each painted stretch starts and ends.
        if tool == .berms {
            for stretch in blueprint.berms {
                for spot in [stretch.from, stretch.to] {
                    guard let arc = track.arcLength(of: spot) else { continue }
                    let point = view.screen(track.railPoint(stretch.side, index: track.sampleIndex(atArcLength: arc)))
                    context.fill(Path(ellipseIn: CGRect(x: point.x - 4, y: point.y - 4, width: 8, height: 8)), with: .color(.white))
                    context.stroke(Path(ellipseIn: CGRect(x: point.x - 4, y: point.y - 4, width: 8, height: 8)), with: .color(Self.violet), lineWidth: 2)
                }
            }
            if case .bermEnd(let berm, let from) = drag, blueprint.berms.indices.contains(berm),
               let arc = track.arcLength(of: from ? blueprint.berms[berm].from : blueprint.berms[berm].to) {
                let point = view.screen(track.railPoint(blueprint.berms[berm].side, index: track.sampleIndex(atArcLength: arc)))
                let ring = Path(ellipseIn: CGRect(x: point.x - 9, y: point.y - 9, width: 18, height: 18))
                context.stroke(ring, with: .color(.white), lineWidth: 2)
            }
            if let start = bermStart {
                let point = view.screen(track.railPoint(start.side, index: track.sampleIndex(atArcLength: start.arc)))
                let ring = Path(ellipseIn: CGRect(x: point.x - 9, y: point.y - 9, width: 18, height: 18))
                context.fill(ring, with: .color(Self.violet))
                context.stroke(ring, with: .color(.white), lineWidth: 2)
            }
        }

        if tool == .forks {
            for fork in blueprint.forks {
                for (spot, color) in [(fork.split, Color.yellow), (fork.join, Color.green)] {
                    guard let arc = track.arcLength(of: spot) else { continue }
                    let sample = track.sampleIndex(atArcLength: arc)
                    let point = view.screen(track.samples[sample].point)
                    let radius: CGFloat = 7
                    let dot = Path(ellipseIn: CGRect(x: point.x - radius, y: point.y - radius, width: radius * 2, height: radius * 2))
                    context.fill(dot, with: .color(color))
                    context.stroke(dot, with: .color(.white), lineWidth: 2)
                }
            }
            if let split = forkSplitSpot, forkJoinSpot == nil, let arc = track.arcLength(of: split) {
                let sample = track.sampleIndex(atArcLength: arc)
                let point = view.screen(track.samples[sample].point)
                let ring = Path(ellipseIn: CGRect(x: point.x - 9, y: point.y - 9, width: 18, height: 18))
                context.fill(ring, with: .color(.yellow))
                context.stroke(ring, with: .color(.white), lineWidth: 2)
            }
            for fork in track.forks where fork.samples.count >= 2 {
                var path = Path()
                path.move(to: view.screen(fork.samples[0].point))
                for sample in fork.samples.dropFirst() {
                    path.addLine(to: view.screen(sample.point))
                }
                context.stroke(path, with: .color(Color.orange.opacity(0.85)), style: StrokeStyle(lineWidth: 2.5, dash: [6, 4]))
            }
        }

        if tool == .slopes {
            for (number, stretch) in blueprint.slopes.enumerated() {
                let chosen = selectedSlope == number
                for spot in [stretch.from, stretch.to] {
                    guard let arc = track.arcLength(of: spot) else { continue }
                    let point = view.screen(track.railPoint(stretch.side, index: track.sampleIndex(atArcLength: arc)))
                    let radius: CGFloat = chosen ? 6 : 4
                    let dot = Path(ellipseIn: CGRect(x: point.x - radius, y: point.y - radius, width: radius * 2, height: radius * 2))
                    context.fill(dot, with: .color(.white))
                    context.stroke(dot, with: .color(Self.slopeGreen), lineWidth: 2)
                }
            }
            if let start = bermStart {
                let point = view.screen(track.railPoint(start.side, index: track.sampleIndex(atArcLength: start.arc)))
                let ring = Path(ellipseIn: CGRect(x: point.x - 9, y: point.y - 9, width: 18, height: 18))
                context.fill(ring, with: .color(Self.slopeGreen))
                context.stroke(ring, with: .color(.white), lineWidth: 2)
            }
        }

        // Handles: a stalk from where the rail would be to the knob, where
        // the handle asks it to be. Held short, a ring marks where the rail
        // actually landed and the label reads asked → got.
        for (index, handle) in blueprint.handles.enumerated() {
            guard let spot = handlePoint(handle) else { continue }
            let knob = view.screen(spot.knob)
            let outward = track.samples[spot.index].normal * handle.side.sign
            let rest = view.screen(spot.knob - outward * handle.offset)
            let colour: Color = handle.offset > 0.004 ? .cyan : handle.offset < -0.004 ? .orange : .white
            let active = tool == .rails
            let heldBack = abs(spot.held) > 0.01
            var stalk = Path()
            stalk.move(to: rest)
            stalk.addLine(to: knob)
            context.stroke(stalk, with: .color(colour.opacity(active ? 0.8 : 0.35)), style: StrokeStyle(lineWidth: 2, dash: [3, 3]))
            if heldBack {
                let landed = view.screen(spot.rail)
                let ring = Path(ellipseIn: CGRect(x: landed.x - 5, y: landed.y - 5, width: 10, height: 10))
                context.stroke(ring, with: .color(.yellow.opacity(active ? 1 : 0.4)), lineWidth: 2)
            }
            let radius: CGFloat = draggingHandle == index ? 11 : active ? 8 : 5
            let dot = Path(ellipseIn: CGRect(x: knob.x - radius, y: knob.y - radius, width: radius * 2, height: radius * 2))
            context.fill(dot, with: .color(colour.opacity(active ? 1 : 0.4)))
            context.stroke(dot, with: .color(.black.opacity(0.8)), lineWidth: 1.5)
            if active, selected == index {
                let ring = Path(ellipseIn: CGRect(x: knob.x - radius - 4, y: knob.y - radius - 4, width: (radius + 4) * 2, height: (radius + 4) * 2))
                context.stroke(ring, with: .color(.white), lineWidth: 2)
            }
            if active, draggingHandle == index || heldBack {
                let label = heldBack
                    ? String(format: "%+.2f → %+.2f", handle.offset, handle.offset - spot.held)
                    : String(format: "%+.2f", handle.offset)
                context.draw(
                    Text(label)
                        .font(.figure(11))
                        .foregroundStyle(heldBack ? .yellow : colour),
                    at: CGPoint(x: knob.x, y: knob.y - 22)
                )
            }
        }

        let line = track.startLine
        var start = Path()
        start.move(to: view.screen(line.0))
        start.addLine(to: view.screen(line.1))
        context.stroke(start, with: .color(.white), lineWidth: 3)
    }
}

extension CGPoint {
    func distance(to other: CGPoint) -> CGFloat {
        hypot(x - other.x, y - other.y)
    }

    func distanceToSegment(_ a: CGPoint, _ b: CGPoint) -> CGFloat {
        let dx = b.x - a.x, dy = b.y - a.y
        let lengthSquared = dx * dx + dy * dy
        guard lengthSquared > 1e-9 else { return distance(to: a) }
        let t = max(0, min(1, ((x - a.x) * dx + (y - a.y) * dy) / lengthSquared))
        let projection = CGPoint(x: a.x + t * dx, y: a.y + t * dy)
        return distance(to: projection)
    }
}

/// Taps, holds, one-finger drags, pinches and trackpad scrolls on the map,
/// with where they happened. UIKit, because SwiftUI's long press doesn't
/// say where it landed.
struct MapGestureSurface: UIViewRepresentable {
    let onTap: (CGPoint) -> Void
    let onHold: (CGPoint) -> Void
    /// Phase, where the drag started, and how far it has gone.
    let onPan: (UIGestureRecognizer.State, CGPoint, CGSize) -> Void
    let onPinch: (UIGestureRecognizer.State, CGFloat, CGPoint) -> Void
    let onScroll: (UIGestureRecognizer.State, CGSize) -> Void
    /// Where the pointer is, or nil once it leaves (Catalyst, iPad pointer).
    var onHover: ((CGPoint?) -> Void)? = nil

    func makeUIView(context: Context) -> MapGestureView {
        let view = MapGestureView()
        update(view)
        return view
    }

    func updateUIView(_ view: MapGestureView, context: Context) {
        update(view)
    }

    private func update(_ view: MapGestureView) {
        view.onTap = onTap
        view.onHold = onHold
        view.onPan = onPan
        view.onPinch = onPinch
        view.onScroll = onScroll
        view.onHover = onHover
    }
}

final class MapGestureView: UIView, UIGestureRecognizerDelegate {
    var onTap: ((CGPoint) -> Void)?
    var onHold: ((CGPoint) -> Void)?
    var onPan: ((UIGestureRecognizer.State, CGPoint, CGSize) -> Void)?
    var onPinch: ((UIGestureRecognizer.State, CGFloat, CGPoint) -> Void)?
    var onScroll: ((UIGestureRecognizer.State, CGSize) -> Void)?
    var onHover: ((CGPoint?) -> Void)?

    private var panOrigin: CGPoint = .zero

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isMultipleTouchEnabled = true

        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped))
        let hold = UILongPressGestureRecognizer(target: self, action: #selector(held))
        // Long enough that a pin pressed and then dragged slowly is moved,
        // not removed; a wobble while holding still counts as a hold.
        hold.minimumPressDuration = 0.6
        hold.allowableMovement = 8
        let pan = UIPanGestureRecognizer(target: self, action: #selector(panned))
        pan.maximumNumberOfTouches = 1
        pan.allowedScrollTypesMask = []
        let scroll = UIPanGestureRecognizer(target: self, action: #selector(scrolled))
        scroll.allowedScrollTypesMask = .all
        scroll.allowedTouchTypes = []
        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(pinched))
        let hover = UIHoverGestureRecognizer(target: self, action: #selector(hovered))
        for recognizer in [tap, hold, pan, scroll, pinch, hover] as [UIGestureRecognizer] {
            recognizer.delegate = self
            addGestureRecognizer(recognizer)
        }
    }

    required init?(coder: NSCoder) { nil }

    @objc private func tapped(_ recognizer: UITapGestureRecognizer) {
        guard recognizer.state == .ended else { return }
        onTap?(recognizer.location(in: self))
    }

    @objc private func hovered(_ recognizer: UIHoverGestureRecognizer) {
        switch recognizer.state {
        case .began, .changed: onHover?(recognizer.location(in: self))
        default: onHover?(nil)
        }
    }

    @objc private func held(_ recognizer: UILongPressGestureRecognizer) {
        guard recognizer.state == .began else { return }
        onHold?(recognizer.location(in: self))
    }

    @objc private func panned(_ recognizer: UIPanGestureRecognizer) {
        let move = recognizer.translation(in: self)
        if recognizer.state == .began {
            let here = recognizer.location(in: self)
            panOrigin = CGPoint(x: here.x - move.x, y: here.y - move.y)
        }
        onPan?(recognizer.state, panOrigin, CGSize(width: move.x, height: move.y))
    }

    @objc private func pinched(_ recognizer: UIPinchGestureRecognizer) {
        onPinch?(recognizer.state, recognizer.scale, recognizer.location(in: self))
    }

    @objc private func scrolled(_ recognizer: UIPanGestureRecognizer) {
        let move = recognizer.translation(in: self)
        onScroll?(recognizer.state, CGSize(width: move.x, height: move.y))
    }

    /// A trackpad scroll can pan the map mid-pinch; nothing else overlaps.
    func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        let pair = [recognizer, other]
        return pair.contains { $0 is UIPinchGestureRecognizer } && pair.contains { $0.allowedTouchTypes.isEmpty }
    }
}

// MARK: - Time warp bunkers on the map

extension RailShapeEditor {
    static let warpViolet = Color(red: 0.62, green: 0.36, blue: 1.0)
    static let warpGlow = Color(red: 0.4, green: 0.95, blue: 1.0)

    /// A time warp bunker on the builder's map: a violet pocket, rings
    /// closing in toward its heart, and an hourglass at the middle, so it
    /// reads at a glance as "this slows you", not as a slope.
    func drawWarp(_ index: Int, outline: [SIMD2<Double>], patch: Path, in context: inout GraphicsContext, view: MapView) {
        let chosen = tool == .warps && selectedPad == index
        let grabbed = drag == .pad(index)
        let strength = track.pads[index].warp
        let centre = outline.reduce(SIMD2<Double>(0, 0), +) / Double(outline.count)
        context.fill(patch, with: .color(Self.warpViolet.opacity((tool == .warps ? 0.30 : 0.18) + 0.25 * strength)))
        for ring in 1 ... 3 {
            let scale = 1 - Double(ring) * 0.24
            var path = Path()
            path.addLines(outline.map { view.screen(centre + ($0 - centre) * scale) })
            path.closeSubpath()
            context.stroke(path, with: .color(Self.warpGlow.opacity(0.22 + 0.12 * Double(ring))), style: StrokeStyle(lineWidth: 1, lineJoin: .round, dash: [3, 3]))
        }
        context.stroke(patch, with: .color(chosen || grabbed ? .white : Self.warpGlow.opacity(0.9)), style: StrokeStyle(lineWidth: chosen || grabbed ? 2.5 : 1.4, lineJoin: .round))
        let middle = view.screen(centre)
        context.draw(
            Text(Image(systemName: "hourglass")).font(.system(size: 12, weight: .bold)).foregroundColor(.white.opacity(0.9)),
            at: middle
        )
    }
}
