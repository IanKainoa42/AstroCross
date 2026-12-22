import WARBLECore
import SpriteKit
import UIKit
import simd

extension TrackScene {
    // MARK: - Building

    func layoutMoved() {
        layoutQuietAt = CACurrentMediaTime() + Self.layoutQuietSeconds
    }

    func build() {
        guard !isBuilt, size.width > 1, size.height > 1 else { return }
        if !builtSinceReset, CACurrentMediaTime() < layoutQuietAt { return }
        // During the lights the grid is still, so a slightly longer slice
        // finishes the track before the green instead of spilling 50–60 ms
        // frames into the first seconds of the race (build 123).
        let budget = snapshot?.phase == .countdown ? 0.010 : Self.buildFrameSeconds
        let chunkLimit = snapshot?.phase == .countdown ? Self.chunksPerBuildFrame * 2 : Self.chunksPerBuildFrame
        let deadline = CACurrentMediaTime() + budget
        if !buildProgress.prepared {
            prepareBuild()
            // Backdrop and star-field paint can fill the budget on their
            // own; chunks wait for the next frame so this one stays short
            // once scenery has been prewarmed in the lobby.
            if CACurrentMediaTime() >= deadline { return }
        }
        let deformation = buildDeformation
            ?? snapshot?.deformation
            ?? RailDeformation(sampleCount: track.samples.count)
        var built = 0
        while !buildProgress.isComplete,
              built < chunkLimit,
              CACurrentMediaTime() < deadline {
            let slice = buildProgress.take(1)
            guard let index = slice.first else { break }
            addBuiltChunk(index: index, deformation: deformation)
            built += 1
        }
        if buildProgress.isComplete {
            finishBuild(deformation: deformation)
        } else {
            bakePaintings()
        }
    }

    private func prepareBuild() {
        // Reveal the grid in one frame once every layer is ready: a race's
        // first build stays hidden whatever the phase, so ships and smoke
        // never show over a track that has not painted yet.
        let hide = coverUp || TrackReveal.hidesOnBuild(
            firstBuildOfRace: !builtSinceReset,
            countdown: snapshot?.phase == .countdown
        )
        trackLayer.isHidden = hide
        actorLayer.isHidden = hide
        effectLayer.isHidden = hide
        builtSinceReset = true
        frameTrack()
        starLayer.removeAllChildren()
        trackLayer.removeAllChildren()
        actorLayer.removeAllChildren()
        chunks = []
        chunkBounds = []
        chunkShown = []
        ships = []
        resetEngineSmoke()

        let deformation = snapshot?.deformation ?? RailDeformation(sampleCount: track.samples.count)
        buildDeformation = deformation
        (kickerMask, teethMask, jumpMask) = Self.kickers(on: track)
        buildBackdrop()
        let count = track.samples.count
        spans = Self.spans(count: count, level: track.tier)
        chunkOf = Array(repeating: 0, count: count)
        for (index, span) in spans.enumerated() {
            for i in span { chunkOf[i] = index }
        }
        buildProgress.prepare(total: spans.count)
    }

    private func addBuiltChunk(index: Int, deformation: RailDeformation) {
        let span = spans[index]
            let chunk = Chunk()
            style(chunk)
            chunk.paintings.forEach { trackLayer.addChild($0.sprite) }
            chunk.loose.forEach { trackLayer.addChild($0) }
            chunks.append(chunk)
            chunkBounds.append(footprint(of: span))
            chunkShown.append(true)
            // A chunk up on a bridge draws over the road and ships beneath
            // it, and throws a shadow down onto them. No chunk is part deck
            // and part ground: one that was drew ground over the deck.
            // A deck over a deck goes up another `deckLift`, darker
            // underneath and lighter on top, so the stack reads at a glance.
            let tier = track.tier(span.lowerBound)
            if tier > 0 {
                let lift = Self.lift(tier)
                chunk.paintings.forEach { $0.sprite.zPosition += lift }
                chunk.loose.forEach { $0.zPosition += lift }
                chunk.slopeMarks.zPosition += lift
                // Shade on the road and the ships under the deck, one way.
                chunk.shadow.fillColor = SKColor(white: 0, alpha: tier > 1 ? 0.55 : 0.45)
                chunk.shadow.strokeColor = .clear
                chunk.shadow.zPosition = lift - 1
                trackLayer.addChild(chunk.shadow)
                chunk.tarmac.fillColor = Self.deckColor(tier: tier)
                chunk.halo.strokeColor = Self.deckLatticeColor.withAlphaComponent(0.40 * FeatureInk.glow)
                chunk.halo.lineWidth = stroke(0.06, atLeast: 3)
                chunk.lattice.run(.repeatForever(.sequence([
                    .fadeAlpha(to: 1, duration: 1.6),
                    .fadeAlpha(to: 0.78, duration: 1.6),
                ])))
            }
            // Shells sit dark; only a ship riding them lights them (`ledGlow`).
            chunk.bermBands.forEach { $0.alpha = 0.3 }
            draw(chunk: index, deformation: deformation)
            if !chunk.slopeMarks.children.isEmpty { trackLayer.addChild(chunk.slopeMarks) }
            applyShown(chunk: index)

    }

    private func finishBuild(deformation: RailDeformation) {
        buildLEDs()
        drawnLeft = deformation.left
        drawnRight = deformation.right
        drawnRevision = deformation.revision
        drawnWear = snapshot?.rutMap.wear ?? []
        rutDirty = []
        rutDrawnAt = [:]
        railDirty = []
        railDrawnAt = [:]
        buildPullArrow()
        addIslands()
        addWarpPockets()
        addStartLine()
        addSprintZones()
        buildShips()
        isBuilt = true
        buildDeformation = nil
    }


    func buildLEDs() {
        let count = track.samples.count
        ledField = LEDField(kinds: LED.allCases.count, count: count)
        ledOffset = Array(repeating: 0, count: count)
        ledLane = Array(repeating: 0, count: count)
        ledDots = Array(repeating: false, count: count)
        for (i, _) in marks(0 ..< count, every: Self.ledDotSpacing) { ledDots[i] = true }
        ledNodes = LED.allCases.map { kind in
            (0 ..< Self.ledBuckets).map { bucket in
                (0 ..< TrackGeometry.tierLimit).map { tier in
                    let node = SKShapeNode()
                    let colour = Self.ledColours[kind.rawValue]
                    let level = CGFloat(bucket + 1) / CGFloat(Self.ledBuckets)
                    // Plain alpha, not additive: stacked glow washed to white.
                    node.fillColor = colour.withAlphaComponent(0.25 + 0.4 * level)
                    node.strokeColor = colour.withAlphaComponent(0.35 + 0.65 * level)
                    node.lineWidth = stroke(0.006 + 0.004 * Double(level), atLeast: 0.8 + level)
                    node.lineJoin = .round
                    let base: CGFloat = kind == .slope ? 0.75 : kind == .centre ? 1.6 : 4.3
                    node.zPosition = base + CGFloat(bucket) * 0.001 + Self.lift(tier)
                    node.isHidden = true
                    trackLayer.addChild(node)
                    return node
                }
            }
        }
        ledWasLit = false
    }

    /// Lights what each ship is riding, fades the rest, and redraws the lit
    /// cells. Intensity is the push the ship is getting: berm strength near
    /// the rail, slope pull, inside-berm height, all scaled by speed.
    func updateLEDs(_ snapshot: TrackState, dt: Double) {
        let count = track.samples.count
        guard ledField.count == count, !ledNodes.isEmpty else { return }
        // Only the cells alight are visited: a lap is thousands of samples
        // and a trail a few dozen of them.
        var kindLit = ledField.fade(by: Float(dt * 1.7))
        let top = max(configuration.terminalSpeed, 1e-6)
        // Just the cells under the ship and the one behind it; the fade
        // behind it does the trailing.
        func inject(_ kind: LED, _ centre: Int, _ amount: Double, ahead: Int, offset: Double = 0, lane: Int = 0) {
            guard amount > 0.03 else { return }
            for (d, w) in [(0, Float(1)), (-ahead, Float(0.6))] {
                let i = (centre + d + count) % count
                if ledField.raise(kind.rawValue, i, to: Float(min(1, amount)) * w) { kindLit[kind.rawValue] = true }
                if kind == .slope { ledOffset[i] = offset }
                if kind == .centre { ledLane[i] = lane }
            }
        }
        for (carIndex, car) in snapshot.cars.enumerated() where !car.wrecked {
            let i = min(max(0, car.sampleIndex), count - 1)
            let s = track.samples[i]
            let offset = simd_dot(car.position - s.point, s.normal)
            let speed = min(1, car.speed / top)
            let ahead = simd_dot(car.velocity, s.tangent) >= 0 ? 1 : -1
            for side in RailSide.allCases {
                let strength = track.berm(side, at: i)
                guard strength > 0.05 else { continue }
                let near = (offset * side.sign) / max(track.halfWidth(side, index: i), 1e-6)
                let reach = max(0, min(1, (near - 0.45) / 0.5))
                inject(side == .left ? .bermLeft : .bermRight, i, strength * reach * (0.35 + 0.65 * speed), ahead: ahead)
            }
            let pull = simd_length(track.slopeVector(at: i))
            if pull > 0.05 { inject(.slope, i, min(1, pull) * (0.45 + 0.55 * speed), ahead: ahead, offset: offset) }
            if let lane = track.insideLane(near: offset, at: i) {
                let ridge = lane.strength
                let gap = abs(offset - lane.offset)
                let reach = max(0, 1 - gap / (0.1 * ridge + 0.06))
                inject(.centre, i, ridge * reach * (0.35 + 0.65 * speed), ahead: ahead, lane: lane.lane)
                if carIndex == 0, !spectating, reach > 0 {
                    FeedbackCenter.shared.ridgeBump(strength: ridge * reach * (0.4 + 0.6 * speed))
                }
            }
        }
        let lit = kindLit.contains(true)
        guard lit || ledWasLit else { return }
        ledWasLit = lit
        let deformation = snapshot.deformation
        func wrap(_ i: Int) -> Int { (i % count + count) % count }
        for kind in LED.allCases {
            let k = kind.rawValue
            guard kindLit[k] else {
                for b in 0 ..< Self.ledBuckets {
                    for r in 0 ..< TrackGeometry.tierLimit where !ledNodes[k][b][r].isHidden {
                        ledNodes[k][b][r].path = nil
                        ledNodes[k][b][r].isHidden = true
                    }
                }
                continue
            }
            let paths = (0 ..< Self.ledBuckets).map { _ in (0 ..< TrackGeometry.tierLimit).map { _ in CGMutablePath() } }
            for i in ledField.drawnSegments(k) {
                let level = ledField.segmentLevel(k, i)
                let bucket = min(Self.ledBuckets - 1, Int(level * Float(Self.ledBuckets)))
                let path = paths[bucket][min(track.tier(i), TrackGeometry.tierLimit - 1)]
                let j = wrap(i + 1)
                switch kind {
                case .bermLeft, .bermRight:
                    let side: RailSide = kind == .bermLeft ? .left : .right
                    guard track.berm(side, at: i) > 0.05, track.berm(side, at: j) > 0.05 else { continue }
                    func edge(_ m: Int, _ share: Double) -> CGPoint {
                        let inward = -track.samples[m].normal * side.sign
                        let bank = 0.4 * track.halfWidth(side, index: m) * track.berm(side, at: m)
                        return point(track.railPoint(side, index: m, deformation: deformation) + inward * (bank * share))
                    }
                    guard ledDots[i] else { continue }
                    let centre = edge(i, Self.ledDotDepth)
                    let r = CGFloat(Self.ledDotRadius) * pointsPerUnit
                    path.addEllipse(in: CGRect(x: centre.x - r, y: centre.y - r, width: 2 * r, height: 2 * r))
                case .slope:
                    guard simd_length(track.slopeVector(at: i)) > 0.05 else { continue }
                    let half = configuration.shipRadius * 0.18
                    func lane(_ m: Int, _ sign: Double) -> CGPoint {
                        point(track.samples[wrap(m)].point + track.samples[wrap(m)].normal * (ledOffset[i] + sign * half))
                    }
                    path.addLines(between: [lane(i, 1), lane(i + 1, 1), lane(i + 1, -1), lane(i, -1)])
                    path.closeSubpath()
                    // The pull itself, pointing the way it pushes the hull.
                    let pull = track.slopeVector(at: i)
                    let felt = simd_length(pull)
                    let middle = track.samples[i].point + track.samples[i].normal * ledOffset[i]
                    chevron(into: path, at: middle, pointing: pull / felt, size: configuration.shipRadius * (0.9 + 0.5 * min(1, felt)))
                case .centre:
                    let lane = ledLane[i]
                    let strength = track.insideLanes[lane].strength
                    guard strength[i] > 0.05, strength[j] > 0.05 else { continue }
                    func side(_ m: Int, _ sign: Double) -> CGPoint {
                        let along = track.insideBermDirection(lane: lane, at: m)
                        let across = SIMD2(-along.y, along.x)
                        return point(track.insideBermPoint(lane: lane, at: m) + across * (sign * 0.032 * strength[m]))
                    }
                    // Two strips, one down each edge of the ridge.
                    for sign in [-1.0, 1.0] {
                        path.addLines(between: [side(i, sign), side(j, sign), side(j, sign * 0.6), side(i, sign * 0.6)])
                        path.closeSubpath()
                    }
                }
            }
            for b in 0 ..< Self.ledBuckets {
                for r in 0 ..< TrackGeometry.tierLimit {
                    let node = ledNodes[k][b][r]
                    // A bucket with nothing in it that already shows nothing
                    // is left alone: setting a shape node's path is not free.
                    if paths[b][r].isEmpty, node.isHidden { continue }
                    node.path = paths[b][r]
                    node.isHidden = paths[b][r].isEmpty
                }
            }
        }
    }

    /// Islands: solid blocks on the road, rimmed like the rails so they
    /// read as something to go round.
    func addIslands() {
        for block in track.blocks where !block.spine.isEmpty {
            let path = CGMutablePath()
            path.move(to: point(block.spine[0]))
            for spot in block.spine.dropFirst() { path.addLine(to: point(spot)) }
            if block.spine.count == 1 { path.addLine(to: point(block.spine[0])) }
            let width = CGFloat(block.radius * 2) * pointsPerUnit
            let lift = Self.lift(block.tier)
            let shadow = SKShapeNode(path: path)
            shadow.strokeColor = SKColor(white: 0, alpha: 0.46)
            shadow.lineWidth = width
            shadow.lineCap = .round
            shadow.lineJoin = .round
            shadow.position = point(bridgeShadowFall * 0.24)
            shadow.zPosition = 3.4 + lift
            trackLayer.addChild(shadow)
            let rim = SKShapeNode(path: path)
            rim.strokeColor = Self.railColor.withAlphaComponent(0.95)
            rim.lineWidth = width + stroke(0.02, atLeast: 2)
            rim.lineCap = .round
            rim.lineJoin = .round
            rim.zPosition = 3.5 + lift
            let body = SKShapeNode(path: path)
            body.strokeColor = FeatureInk.island
            body.lineWidth = width
            body.lineCap = .round
            body.lineJoin = .round
            body.zPosition = 3.6 + lift
            trackLayer.addChild(rim)
            trackLayer.addChild(body)
        }
    }

    /// Scales and turns the lap to fill the play area. The bounds take in a
    /// fully bent rail on both sides, so a dent never pushes the track off
    /// the glass mid-race.
    func frameTrack() {
        let bounds = railBounds(for: track)
        let low = bounds.low
        let high = bounds.high
        let area = CGRect(
            x: -size.width / 2 + playInsets.left,
            y: -size.height / 2 + playInsets.bottom,
            width: max(1, size.width - playInsets.left - playInsets.right),
            height: max(1, size.height - playInsets.top - playInsets.bottom)
        )
        let extent = high - low
        let upright = min(area.width / CGFloat(extent.x), area.height / CGFloat(extent.y))
        let turned = min(area.width / CGFloat(extent.y), area.height / CGFloat(extent.x))
        let quarterTurn = turned > upright
        // This is the current track's fit scale, used only to determine how
        // much of it needs follow-pan once we apply the shared reference zoom.
        naturalPoints = max(1, max(upright, turned) * 0.985)
        let reference = railBounds(for: TrackCatalog.track(id: "iansmaze"))
        let referenceExtent = reference.high - reference.low
        let referenceUpright = min(area.width / CGFloat(referenceExtent.x), area.height / CGFloat(referenceExtent.y))
        let referenceTurned = min(area.width / CGFloat(referenceExtent.y), area.height / CGFloat(referenceExtent.x))
        // Ian's Maze fills 80% at rest. That exact points-per-unit value—not
        // each map's own bounds—is the camera scale for every course.
        appliedIanMazeCoverage = ianMazeCoverage
        pointsPerUnit = max(1, max(referenceUpright, referenceTurned) * 0.985 / appliedIanMazeCoverage)
        
        let centre = point((low + high) / 2)
        let placed = quarterTurn ? CGPoint(x: -centre.y, y: centre.x) : centre
        worldLayer.zRotation = quarterTurn ? .pi / 2 : 0
        worldLayer.position = CGPoint(x: area.midX - placed.x, y: area.midY - placed.y)
        
        if pointsPerUnit > naturalPoints {
            // The coverage rule is zoomed in, so calculate the pan leeway.
            let scaledExtentX = CGFloat(extent.x) * pointsPerUnit
            let scaledExtentY = CGFloat(extent.y) * pointsPerUnit
            let widthSlack = max(0, (quarterTurn ? scaledExtentY : scaledExtentX) - area.width) / 2
            let heightSlack = max(0, (quarterTurn ? scaledExtentX : scaledExtentY) - area.height) / 2
            boundsMaxPan = CGPoint(x: widthSlack, y: heightSlack)
        } else {
            boundsMaxPan = .zero
        }
        let onGlassX = CGFloat(extent.x) * pointsPerUnit
        let onGlassY = CGFloat(extent.y) * pointsPerUnit
        lapOnGlass = quarterTurn ? CGSize(width: onGlassY, height: onGlassX) : CGSize(width: onGlassX, height: onGlassY)
        playArea = area.size
        panOffset = .zero
        let corners = [low, SIMD2(low.x, high.y), high, SIMD2(high.x, low.y)].map { worldLayer.convert(point($0), to: self) }
        let xs = corners.map(\.x), ys = corners.map(\.y)
        sceneTrackBounds = CGRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!)
    }

    /// The fully bendable rail envelope, shared by live and reference tracks.
    func railBounds(for geometry: TrackGeometry) -> (low: SIMD2<Double>, high: SIMD2<Double>) {
        var low = SIMD2<Double>(repeating: .greatestFiniteMagnitude)
        var high = -low
        for index in geometry.samples.indices {
            let sample = geometry.samples[index]
            for side in RailSide.allCases {
                let reach = geometry.halfWidth(side, index: index) + configuration.bendCap
                let rail = sample.point + sample.normal * (side.sign * reach)
                low = simd_min(low, rail)
                high = simd_max(high, rail)
            }
        }
        return (low, high)
    }

    /// A chunk's road in `trackLayer` points, out past both rails by a
    /// margin wide enough for a dent, a berm band or a slope mark.
    func footprint(of span: Range<Int>) -> CGRect {
        var low = SIMD2<Double>(repeating: .greatestFiniteMagnitude)
        var high = -low
        for i in span.lowerBound ... min(span.upperBound, track.samples.count - 1) {
            let sample = track.samples[i]
            for edge in [sample.point + sample.normal * track.leftWidth[i], sample.point - sample.normal * track.rightWidth[i]] {
                low = simd_min(low, edge)
                high = simd_max(high, edge)
            }
        }
        let a = point(low), b = point(high)
        let margin = max(48, CGFloat(configuration.shipRadius) * pointsPerUnit * 4)
        return CGRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y).insetBy(dx: -margin, dy: -margin)
    }

    /// The glass in `trackLayer` points, with a margin so a chunk is back in
    /// the tree before it slides into view.
    func visibleTrackRect() -> CGRect? {
        guard let view, view.bounds.width > 1, view.bounds.height > 1 else { return nil }
        let b = view.bounds
        var rect = CGRect.null
        for corner in [CGPoint(x: b.minX, y: b.minY), CGPoint(x: b.maxX, y: b.minY), CGPoint(x: b.minX, y: b.maxY), CGPoint(x: b.maxX, y: b.maxY)] {
            let local = convert(convertPoint(fromView: corner), to: trackLayer)
            rect = rect.union(CGRect(origin: local, size: .zero))
        }
        guard !rect.isNull, rect.width.isFinite, rect.height.isFinite else { return nil }
        return rect.insetBy(dx: -rect.width * 0.25, dy: -rect.height * 0.25)
    }

    /// Takes the chunks off the glass out of the draw list. SpriteKit culls
    /// on its own, but to cull a shape node it strokes the node's whole path
    /// again (`CGPathCreateCopyByStrokingPath`) on every frame, on the main
    /// thread -- and every chunk keeps its lattice and berm bands as live
    /// shape nodes, so the whole lap's were stroked every frame just to
    /// learn they were off screen. Slope marks are sprites, but a lap of
    /// them still costs a visit each.
    func cullChunks() {
        guard let visible = visibleTrackRect() else { return }
        for index in chunks.indices where index < chunkBounds.count {
            let show = chunkBounds[index].intersects(visible)
            guard show != chunkShown[index] else { continue }
            chunkShown[index] = show
            applyShown(chunk: index)
        }
    }

    /// Puts a chunk's nodes in or out of the draw list. A loose shape node
    /// with nothing to draw stays out even on screen: SpriteKit visits
    /// every one of them every frame all the same.
    func applyShown(chunk index: Int) {
        guard chunks.indices.contains(index), index < chunkShown.count else { return }
        let show = chunkShown[index]
        let chunk = chunks[index]
        for node in chunk.loose {
            node.isHidden = !show || (node.path?.isEmpty ?? true)
        }
        chunk.paintings.forEach { $0.sprite.isHidden = !show }
        chunk.shadow.isHidden = !show
        chunk.slopeMarks.isHidden = !show
    }

    /// Chunks of at most `chunkSize` samples, cut again wherever the track
    /// goes up onto a deck or comes down off one.
    static func spans(count: Int, level: (Int) -> Int) -> [Range<Int>] {
        guard count > 0 else { return [] }
        var spans: [Range<Int>] = []
        var start = 0
        for i in 1 ... count where i == count || i - start == chunkSize || level(i) != level(i - 1) {
            spans.append(start ..< i)
            start = i
        }
        return spans
    }

    /// Where each rail is pressed in: bumps (kickers), bunker teeth, and the
    /// pockets of a rhythm section's jumps -- each marked in its own colour.
    static func kickers(on track: TrackGeometry) -> (bumps: [[Bool]], teeth: [[Bool]], jumps: [[Bool]]) {
        let count = track.samples.count
        let empty = [[Bool]](repeating: [Bool](repeating: false, count: count), count: 2)
        var bumps = empty, teeth = empty, jumps = empty
        // Read the pieces off the track being drawn. Looking the blueprint
        // back up by id used to hand back a stock track's pieces — or nothing
        // at all — so a custom track's teeth and kickers went unmarked.
        for (piece, span) in zip(track.blueprint.pieces, track.pieceSpans) {
            guard let warble = piece.warble else { continue }
            if case .berm = warble { continue }
            var isTeeth = false
            if case .teeth = warble { isTeeth = true }
            let length = span.upperBound - span.lowerBound
            for index in 0 ..< count where span.contains(track.samples[index].arcLength) {
                let kick = TrackGeometry.kick(warble, style: piece.toothStyle, at: track.samples[index].arcLength - span.lowerBound, along: length)
                if kick.left > 0.006 {
                    if isTeeth { teeth[RailSide.left.rawValue][index] = true } else { bumps[RailSide.left.rawValue][index] = true }
                }
                if kick.right > 0.006 {
                    if isTeeth { teeth[RailSide.right.rawValue][index] = true } else { bumps[RailSide.right.rawValue][index] = true }
                }
            }
        }
        // The whole strip follows the simulation, from landing through exit.
        for side in RailSide.allCases {
            for i in track.samples.indices where track.jumpZone(side, at: i).lean != nil {
                jumps[side.rawValue][i] = true
            }
        }
        return (bumps, teeth, jumps)
    }

    /// A line that keeps its share of the road at any scale, never thinner
    /// than `floor` points.
    func stroke(_ units: CGFloat, atLeast floor: CGFloat) -> CGFloat {
        max(floor, units * pointsPerUnit)
    }

    static func weight(_ feature: FeatureLook.Feature) -> CGFloat { feature.weight }

    func style(_ chunk: Chunk) {
        for node in chunk.all {
            node.fillColor = .clear
            node.strokeColor = .clear
            node.lineJoin = .round
        }
        chunk.tarmac.fillColor = Self.tarmac
        chunk.tarmac.zPosition = 0

        // Guide lines along lane boundaries
        chunk.guideLines.strokeColor = Self.guideLineColor
        chunk.guideLines.lineWidth = stroke(0.008, atLeast: 0.6)
        chunk.guideLines.zPosition = 1

        // Centerline dashes - distinct, high-visibility track dashes
        chunk.dashes.strokeColor = SKColor(white: 1, alpha: 0.35)
        chunk.dashes.lineWidth = stroke(0.012, atLeast: 1.0)
        chunk.dashes.zPosition = 1.2

        // Motocross split-lane center dividers
        chunk.laneDividers.strokeColor = SKColor(white: 1.0, alpha: 0.35)
        chunk.laneDividers.lineWidth = stroke(0.012, atLeast: 1.1)
        chunk.laneDividers.lineCap = .round
        chunk.laneDividers.zPosition = 1.1

        // Motocross center berm ridges for inside banking
        // A rut reads as sunk into the road: a dark floor with a lit edge.
        chunk.centerBermMound.fillColor = SKColor(white: 0, alpha: 0.26)
        chunk.centerBermMound.strokeColor = Self.centerBermGlow.withAlphaComponent(0.30)
        chunk.centerBermMound.lineWidth = stroke(0.006, atLeast: 0.6)
        chunk.centerBermMound.zPosition = 1.45

        chunk.centerBermGlow.strokeColor = SKColor(white: 0.02, alpha: 0.82)
        chunk.centerBermGlow.lineWidth = stroke(0.055 * Self.weight(.inside), atLeast: 4.5 * Self.weight(.inside))
        chunk.centerBermGlow.lineCap = .round
        chunk.centerBermGlow.zPosition = 1.5

        chunk.centerBerm.strokeColor = Self.centerBermColor
        chunk.centerBerm.lineWidth = stroke(0.024 * Self.weight(.inside), atLeast: 2.2 * Self.weight(.inside))
        chunk.centerBerm.lineCap = .round
        chunk.centerBerm.zPosition = 1.6

        // Dynamic Gravity Ruts: dark charcoal tarmac grooves that get darker and darker
        chunk.ruts.strokeColor = SKColor(red: 0.012, green: 0.016, blue: 0.028, alpha: 0.85)
        chunk.ruts.lineWidth = stroke(0.022, atLeast: 2.0)
        chunk.ruts.lineCap = .round
        chunk.ruts.lineJoin = .round
        chunk.ruts.zPosition = 1.4

        // 3D rut trench lip highlights
        chunk.rutLips.strokeColor = SKColor(white: 0.45, alpha: 0.22)
        chunk.rutLips.lineWidth = stroke(0.008, atLeast: 0.8)
        chunk.rutLips.lineCap = .round
        chunk.rutLips.lineJoin = .round
        chunk.rutLips.zPosition = 1.3

        // The deck's weave, on a deck only.
        chunk.lattice.strokeColor = Self.deckLatticeColor.withAlphaComponent(0.5)
        chunk.lattice.lineWidth = stroke(0.008 * Self.weight(.bridge), atLeast: 0.7 * Self.weight(.bridge))
        chunk.lattice.zPosition = 0.5

        // Gravity slopes under everything painted on the road (baked into
        // the ground with the tarmac); berms over them, since a berm's rail
        // is where a slope may pull a ship to.
        for (band, node) in chunk.slopeBands.enumerated() {
            node.fillColor = Self.slopeColor.withAlphaComponent([0.08, 0.12, 0.16][band])
        }
        for (band, node) in chunk.bermBands.enumerated() {
            node.fillColor = Self.bermBankColor.withAlphaComponent([0.15, 0.25, 0.35][band])
            node.zPosition = 2.5 + CGFloat(band) * 0.01
        }

        // The bowl as a wall coming up off the screen: dark at its foot,
        // lighter and lighter up the face, a bright lip edge on top.
        chunk.bermFoot.strokeColor = SKColor(white: 0, alpha: 0.32)
        chunk.bermFoot.lineWidth = stroke(0.05, atLeast: 4)
        chunk.bermFoot.lineCap = .round
        chunk.bermDrop.strokeColor = SKColor(white: 0, alpha: 0.5)
        chunk.bermDrop.lineWidth = stroke(0.07, atLeast: 5)
        chunk.bermDrop.lineCap = .round
        for node in chunk.bermRamp {
            node.fillColor = FeatureInk.lifted(Self.bermBankColor, by: 0.3).withAlphaComponent(0.10)
        }
        chunk.bermContours.strokeColor = FeatureInk.lifted(Self.bermBankColor, by: 0.35).withAlphaComponent(0.24)
        chunk.bermContours.lineWidth = stroke(0.006, atLeast: 0.7)
        chunk.bermContours.lineCap = .round
        chunk.bermEdge.strokeColor = FeatureInk.lifted(Self.bermBankColor, by: 0.5).withAlphaComponent(0.8)
        chunk.bermEdge.lineWidth = stroke(0.011 * Self.weight(.berm), atLeast: 1.2)
        chunk.bermEdge.lineCap = .round
        chunk.bermEdge.lineJoin = .round

        chunk.bermMound.fillColor = Self.bermBankColor.withAlphaComponent(0.22)
        chunk.bermMound.strokeColor = Self.bermBankColor.withAlphaComponent(0.12)
        chunk.bermMound.lineWidth = stroke(0.006, atLeast: 0.6)
        chunk.bermMound.lineJoin = .round

        chunk.bermCrest.strokeColor = Self.bermLipColor.withAlphaComponent(0.22)
        chunk.bermCrest.lineWidth = stroke(0.014 * Self.weight(.berm), atLeast: 1.3 * Self.weight(.berm))
        chunk.bermCrest.lineCap = .round
        chunk.bermCrest.lineJoin = .round
        chunk.bermCrest.zPosition = 4.1

        chunk.bermLip.strokeColor = Self.bermLipColor.withAlphaComponent(0.9)
        chunk.bermLip.lineWidth = stroke(0.024 * Self.weight(.berm), atLeast: 2.2 * Self.weight(.berm))
        chunk.bermLip.lineCap = .round
        chunk.bermLip.zPosition = 4.2

        chunk.hairpinLip.strokeColor = Self.hairpinColor.withAlphaComponent(0.85)
        chunk.hairpinLip.lineWidth = stroke(0.03 * Self.weight(.hairpin), atLeast: 2.6 * Self.weight(.hairpin))
        chunk.hairpinLip.lineCap = .round
        chunk.hairpinLip.zPosition = 4.3
        chunk.hairpinMarks.strokeColor = FeatureInk.lifted(Self.hairpinColor, by: 0.2).withAlphaComponent(0.9)
        chunk.hairpinMarks.lineWidth = stroke(0.012, atLeast: 1.4)
        chunk.hairpinMarks.lineCap = .round
        chunk.hairpinMarks.lineJoin = .round
        chunk.hairpinMarks.zPosition = 1.9
        chunk.hairpinMound.fillColor = Self.hairpinColor.withAlphaComponent(0.3)
        chunk.hairpinMound.strokeColor = .clear
        chunk.hairpinMound.lineWidth = stroke(0.014, atLeast: 1.2)
        chunk.hairpinMound.lineJoin = .round
        chunk.bankLip.strokeColor = Self.bankColor.withAlphaComponent(0.85)
        chunk.bankLip.lineWidth = chunk.hairpinLip.lineWidth
        chunk.bankLip.lineCap = .round
        chunk.bankLip.zPosition = 4.3
        chunk.bankMarks.strokeColor = FeatureInk.lifted(Self.bankColor, by: 0.2).withAlphaComponent(0.9)
        chunk.bankMarks.lineWidth = chunk.hairpinMarks.lineWidth
        chunk.bankMarks.lineCap = .round
        chunk.bankMarks.lineJoin = .round
        chunk.bankMarks.zPosition = 1.9
        chunk.bankMound.fillColor = Self.bankColor.withAlphaComponent(0.3)
        chunk.bankMound.strokeColor = .clear

        let kerbWidth = 0.016 * pointsPerUnit
        chunk.kerbRed.strokeColor = Self.kerbColor.withAlphaComponent(0.85)
        chunk.kerbRed.lineWidth = kerbWidth
        chunk.kerbRed.lineCap = .butt
        chunk.kerbRed.zPosition = 2
        chunk.kerbWhite.strokeColor = SKColor(white: 1, alpha: 0.8)
        chunk.kerbWhite.lineWidth = kerbWidth
        chunk.kerbWhite.lineCap = .butt
        chunk.kerbWhite.zPosition = 2

        chunk.halo.strokeColor = Self.railColor.withAlphaComponent(0.22 * FeatureInk.glow)
        chunk.halo.lineWidth = stroke(0.036, atLeast: 1.5)
        chunk.halo.zPosition = 3
        chunk.core.strokeColor = Self.railColor.withAlphaComponent(0.95)
        chunk.core.lineWidth = stroke(0.013, atLeast: 0.8)
        chunk.core.zPosition = 4

        chunk.kickers.strokeColor = Self.kickerColor
        chunk.kickers.lineWidth = stroke(0.022 * Self.weight(.kicker), atLeast: 1.2 * Self.weight(.kicker))
        chunk.kickers.lineCap = .round
        chunk.kickers.zPosition = 5
        chunk.teeth.strokeColor = Self.teethColor
        chunk.teeth.lineWidth = stroke(0.022 * Self.weight(.teeth), atLeast: 1.2 * Self.weight(.teeth))
        chunk.teeth.lineCap = .round
        chunk.teeth.zPosition = 5.05
        chunk.jumps.strokeColor = Self.jumpColor
        chunk.jumps.lineWidth = stroke(0.014 * Self.weight(.jumps), atLeast: 0.9 * Self.weight(.jumps))
        chunk.jumps.lineCap = .round
        chunk.jumps.zPosition = 5.1

        chunk.dents.lineWidth = stroke(0.026, atLeast: 1.4)
        chunk.dents.lineCap = .round
        chunk.dents.zPosition = 6
    }

    func draw(chunk index: Int, deformation: RailDeformation) {
        drawRails(chunk: index, deformation: deformation)
        let chunk = chunks[index]
        let count = track.samples.count
        let start = spans[index].lowerBound
        let end = spans[index].upperBound
        func wrap(_ i: Int) -> Int { (i % count + count) % count }

        // Guide lines and motocross split-lane center dividers
        let guidePath = CGMutablePath()
        let dividerPath = CGMutablePath()

        for i in start ..< end {
            let next = wrap(i + 1)
            let s1 = track.samples[i]
            let s2 = track.samples[next]
            let gL1 = point(s1.point + s1.normal * (track.leftWidth[i] * 0.50))
            let gL2 = point(s2.point + s2.normal * (track.leftWidth[next] * 0.50))
            guidePath.move(to: gL1)
            guidePath.addLine(to: gL2)

            let gR1 = point(s1.point - s1.normal * (track.rightWidth[i] * 0.50))
            let gR2 = point(s2.point - s2.normal * (track.rightWidth[next] * 0.50))
            guidePath.move(to: gR1)
            guidePath.addLine(to: gR2)

            // Motocross split-lane center divider on wide corners / hairpins
            let totalWidth = track.leftWidth[i] + track.rightWidth[i]
            if totalWidth > 0.72 || abs(track.curvature[i]) > 0.75 {
                if (i / 3).isMultiple(of: 2) {
                    dividerPath.move(to: point(s1.point))
                    dividerPath.addLine(to: point(s2.point))
                }
            }
        }
        chunk.guideLines.path = guidePath
        chunk.laneDividers.path = dividerPath

        // A hairpin's outside half is a hill (`TrackGeometry.hairpinHill`):
        // rows of chevrons climb it pointing back down toward the inside,
        // the way it pushes a ship, so the U-turn reads as one you turn in on.
        let hairpinMarkPath = CGMutablePath()
        for (i, _) in marks(start ..< end, every: 0.16) {
            let index = wrap(i)
            let hill = track.hairpinHill[index]
            guard abs(hill) > 0.3 else { continue }
            let sample = track.samples[index]
            let down = sample.normal * (hill > 0 ? 1 : -1)
            let half = hill > 0 ? track.rightWidth[index] : track.leftWidth[index]
            let size = min(half * 0.22, 0.08)
            for height in [0.38, 0.7] {
                let centre = sample.point - down * (half * height)
                let tip = centre + down * (size * 0.5)
                let back = centre - down * (size * 0.5)
                hairpinMarkPath.move(to: point(back + sample.tangent * size))
                hairpinMarkPath.addLine(to: point(tip))
                hairpinMarkPath.addLine(to: point(back - sample.tangent * size))
            }
        }
        chunk.hairpinMarks.path = hairpinMarkPath

        // A bank turn's way in (`TrackGeometry.bankTurn`): low chevrons
        // shove toward the inside, the way the hull goes, and up the bank a
        // hook curls from the travel round toward the rail, the way the
        // nose swings.
        let bankMarkPath = CGMutablePath()
        for (i, _) in marks(start ..< end, every: 0.16) {
            let index = wrap(i)
            let bank = track.bankTurn[index]
            guard abs(bank) > 0.3 else { continue }
            let sample = track.samples[index]
            let down = sample.normal * (bank > 0 ? 1 : -1)
            let half = bank > 0 ? track.rightWidth[index] : track.leftWidth[index]
            let size = min(half * 0.22, 0.08)
            let centre = sample.point - down * (half * 0.35)
            let tip = centre + down * (size * 0.5)
            let back = centre - down * (size * 0.5)
            bankMarkPath.move(to: point(back + sample.tangent * size))
            bankMarkPath.addLine(to: point(tip))
            bankMarkPath.addLine(to: point(back - sample.tangent * size))
            // The hook: a quarter turn from along the road to up the bank.
            let pivot = sample.point - down * (half * 0.72) - sample.tangent * size
            let hook = (0 ... 6).map { step -> SIMD2<Double> in
                let angle = Double(step) / 6 * .pi / 2
                return pivot + (sample.tangent * sin(angle) - down * (1 - cos(angle))) * (size * 1.4)
            }
            bankMarkPath.addLines(between: hook.map(point))
            let end = hook[6], up = -down
            bankMarkPath.move(to: point(end - up * (size * 0.45) + sample.tangent * (size * 0.4)))
            bankMarkPath.addLine(to: point(end))
            bankMarkPath.addLine(to: point(end - up * (size * 0.45) - sample.tangent * (size * 0.4)))
        }
        chunk.bankMarks.path = bankMarkPath

        drawSlopeMarks(chunk: index)

        // Motocross center berm ridges for inside lines
        let centerGlowPath = CGMutablePath()
        let centerLinePath = CGMutablePath()
        // The inside berm's mound, as wide as the berm is tall, so it swells
        // in the middle and thins to nothing at its ends.
        let moundPath = CGMutablePath()
        // Each lane on its own, so two side by side both draw.
        for lane in track.insideLanes.indices {
            let strength = track.insideLanes[lane].strength
            for i in start ..< end {
                let next = wrap(i + 1)
                // Both ends on the rut: past its end the offset is back at 0.
                guard track.drawsInsideBermSegment(lane: lane, from: i, to: next) else { continue }
                let p1 = point(track.insideBermPoint(lane: lane, at: i))
                let p2 = point(track.insideBermPoint(lane: lane, at: next))
                centerGlowPath.move(to: p1)
                centerGlowPath.addLine(to: p2)
                centerLinePath.move(to: p1)
                centerLinePath.addLine(to: p2)
            }
            let ridged = (start ..< end).filter { strength[wrap($0)] > 0.05 }
            for stretch in Self.runs(of: ridged) {
                func side(_ i: Int, _ sign: Double) -> CGPoint {
                    let index = wrap(i)
                    let along = track.insideBermDirection(lane: lane, at: index)
                    let across = SIMD2(-along.y, along.x)
                    let thick = min(2.5, max(0.2, track.insideLanes[lane].thickness(at: index)))
                    return point(track.insideBermPoint(lane: lane, at: index) + across * (sign * 0.1 * strength[index] * thick))
                }
                moundPath.addLines(between: stretch.map { side($0, 1) } + stretch.reversed().map { side($0, -1) })
                moundPath.closeSubpath()
            }
        }
        chunk.centerBermMound.path = moundPath
        chunk.centerBermGlow.path = centerGlowPath
        chunk.centerBerm.path = centerLinePath

        // The centre dashes. A ride line is never drawn in the race (Ian
        // 2026-12-06: "I don't even want to see it"); only its cutouts show.
        let dashes = CGMutablePath()
        for i in start ..< end where (i / 6).isMultiple(of: 2) {
            let next = wrap(i + 1)
            dashes.move(to: point(track.samples[i].point))
            dashes.addLine(to: point(track.samples[next].point))
        }
        chunk.dashes.path = dashes

        // Render dynamic gravity ruts into tarmac
        let rutMap = snapshot?.rutMap ?? TrackRutMap(sampleCount: track.samples.count)
        drawRuts(chunk: index, rutMap: rutMap)
        chunk.paintings.forEach { $0.dirty = true }
    }

    /// Everything that follows the rails' dents: the tarmac's edge, the
    /// rails, the berms and slopes laid against them, kerbs, kickers and
    /// the hot dents. A dent redraws only this, not the guide lines,
    /// chevrons, inside berms or ruts, and bakes the lines painting only
    /// when the chunk has kerbs in it.
    func drawRails(chunk index: Int, deformation: RailDeformation) {
        let chunk = chunks[index]
        let count = track.samples.count
        let start = spans[index].lowerBound
        let end = spans[index].upperBound
        func wrap(_ i: Int) -> Int { (i % count + count) % count }
        func rail(_ side: RailSide, _ i: Int) -> CGPoint {
            point(track.railPoint(side, index: wrap(i), deformation: deformation))
        }

        // The tarmac overlaps its neighbours by a sample so no seam shows --
        // the ground's slips under a deck, but a deck stops at its own edge,
        // or it would lap over the road past it.
        let level = track.tier(start)
        let raised = level > 0
        let before = !raised || track.tier(wrap(start - 1)) >= level ? 1 : 0
        let after = !raised || track.tier(wrap(end)) >= level ? 1 : 0
        let tarmac = CGMutablePath()
        let span = Array((start - before) ... (end + after))
        tarmac.addLines(between: span.map { rail(.left, $0) } + span.reversed().map { rail(.right, $0) })
        tarmac.closeSubpath()
        chunk.tarmac.path = tarmac

        if raised {
            // The whole deck's shadow, pushed one way: away from the star
            // that lights this sky. A sideways-only nudge never read as a cast.
            let fall = bridgeShadowFall
            func shaded(_ side: RailSide, _ i: Int) -> CGPoint {
                point(track.railPoint(side, index: wrap(i), deformation: deformation) + fall)
            }
            let shadow = CGMutablePath()
            let own = Array(start ... end)
            shadow.addLines(between: own.map { shaded(.left, $0) } + own.reversed().map { shaded(.right, $0) })
            shadow.closeSubpath()
            chunk.shadow.path = shadow
        }

        let rails = CGMutablePath()
        rails.addLines(between: (start ... end).map { rail(.left, $0) })
        rails.addLines(between: (start ... end).map { rail(.right, $0) })
        chunk.halo.path = rails
        chunk.core.path = rails

        if raised {
            // Diamonds rail to rail, the field's weave.
            let lattice = CGMutablePath()
            let road = track.leftWidth[start] + track.rightWidth[start]
            let knots = marks(start ..< end, every: road * 0.7).map(\.index) + [end]
            for (i, j) in zip(knots, knots.dropFirst()) {
                lattice.move(to: rail(.left, i))
                lattice.addLine(to: rail(.right, j))
                lattice.move(to: rail(.right, i))
                lattice.addLine(to: rail(.left, j))
            }
            chunk.lattice.path = lattice
        }

        // Gravity berms: a glow that deepens up to the rail, and chevrons
        // marching along it and into it -- the way a berm carries a ship.
        let bermLipPath = CGMutablePath()
        let bermCrestPath = CGMutablePath()
        let bermMoundPath = CGMutablePath()
        let hairpinLipPath = CGMutablePath()
        let hairpinMoundPath = CGMutablePath()
        let bankLipPath = CGMutablePath()
        let bankMoundPath = CGMutablePath()
        let bermFootPath = CGMutablePath()
        let bermDropPath = CGMutablePath()
        let bermEdgePath = CGMutablePath()
        let wallQuads = Self.bermQuads(track: track, configuration: configuration, deformation: deformation,
                                      range: start ..< end, pointsPerUnit: pointsPerUnit)
        for side in RailSide.allCases {
            // Only where it is painted: the hold eases on past the ends.
            let run = (start ... end).filter { track.isBermed(side, at: wrap($0)) }
            // A bank turn's banked way in is gold; its flat way out is a
            // plain berm, as it rides.
            func banked(_ i: Int) -> Bool { track.bankTurn[wrap(i)] != 0 }
            func hairpin(_ i: Int) -> Bool { track.inHairpin[wrap(i)] && track.hairpinHill[wrap(i)] != 0 }
            for i in run where i < end && track.isBermed(side, at: wrap(i + 1)) && (banked(i) || hairpin(i)) {
                let path = banked(i) ? bankLipPath : hairpinLipPath
                path.move(to: rail(side, i))
                path.addLine(to: rail(side, i + 1))
            }
            func inward(_ i: Int) -> SIMD2<Double> { -track.samples[wrap(i)].normal * side.sign }
            // The berm's LEDs, dark until a ship rides over them
            // (`updateLEDs` lights the same dots).
            let r = CGFloat(Self.ledDotRadius) * pointsPerUnit
            for i in run where i < end && ledDots.indices.contains(wrap(i)) && ledDots[wrap(i)] {
                let bank = 0.4 * track.halfWidth(side, index: wrap(i)) * track.berm(side, at: wrap(i))
                let centre = point(track.railPoint(side, index: wrap(i), deformation: deformation) + inward(i) * (bank * Self.ledDotDepth))
                bermCrestPath.addEllipse(in: CGRect(x: centre.x - r, y: centre.y - r, width: 2 * r, height: 2 * r))
            }
            // A curved quarter-pipe face rises from the low line to the lip.
            // The layered bands are the visible cross-section of the riding
            // surface, not a dirt mound hidden behind the rail.
            // A hairpin's outside is the hill, not a bank: from the rail
            // down to mid-lane, narrowing to nothing at the bowl's ends.
            for stretch in Self.runs(of: run.filter(hairpin)) {
                func foot(_ i: Int) -> CGPoint {
                    let index = wrap(i)
                    let reach = track.halfWidth(side, index: index) * (1 - 0.95 * abs(track.hairpinHill[index]))
                    return point(track.samples[index].point - inward(i) * reach)
                }
                hairpinMoundPath.addLines(between: stretch.map(foot) + stretch.reversed().map { rail(side, $0) })
                hairpinMoundPath.closeSubpath()
            }
            for stretch in Self.runs(of: run.filter(banked)) {
                func foot(_ i: Int) -> CGPoint {
                    let index = wrap(i)
                    let reach = track.halfWidth(side, index: index) * (1 - 0.85 * abs(track.bankTurn[index]))
                    return point(track.samples[index].point - inward(i) * reach)
                }
                bankMoundPath.addLines(between: stretch.map(foot) + stretch.reversed().map { rail(side, $0) })
                bankMoundPath.closeSubpath()
            }
        }
        chunk.bermLip.path = bermLipPath
        chunk.bermFoot.path = bermFootPath
        chunk.bermDrop.path = bermDropPath
        chunk.bermEdge.path = bermEdgePath
        chunk.bermCrest.path = bermCrestPath
        chunk.bermMound.path = bermMoundPath
        chunk.hairpinLip.path = hairpinLipPath
        chunk.hairpinMound.path = hairpinMoundPath
        chunk.bankLip.path = bankLipPath
        chunk.bankMound.path = bankMoundPath
        let guides = Self.lipGuides(track: track, configuration: configuration, deformation: deformation,
                                    range: start ..< end, unit: pointsPerUnit)
        chunk.rails.bermWall = wallQuads.isEmpty && guides.isEmpty ? nil : Self.bermWallWash(
            wallQuads, road: chunk.tarmac.fillColor, configuration: configuration,
            pointsPerUnit: pointsPerUnit, shadow: bridgeShadowFall)
        chunk.rails.bermWall?.guides = guides

        // Gravity slopes: the pull is the same across the whole road, so the
        // glow always covers it edge to edge. Strength shows as intensity:
        // each band is laid only where the pull clears its threshold, so a
        // weak slope is one faint layer and a hard one stacks all three.
        // One pulling straight down or back up the road tips to neither
        // rail and gets one faint field edge to edge; the chevrons over it
        // say which way it pulls. One colour for every slope: the chevrons
        // carry the way, not the hue (Ian, 2026-11-19).
        let slopeBands = (0 ..< 3).map { _ in CGMutablePath() }
        func tilt(_ i: Int) -> Double { abs(track.slope(at: wrap(i))) }
        let bandFloor = [0.02, 0.5, 1.0]
        for low in RailSide.allCases {
            let high: RailSide = low == .left ? .right : .left
            for band in 0 ..< 3 {
                let run = (start ... end).filter { tilt($0) >= bandFloor[band] && (track.slope(at: wrap($0)) >= 0 ? RailSide.left : .right) == low }
                for stretch in Self.runs(of: run) {
                    let outer = stretch.map { rail(low, $0) }
                    let inner = stretch.reversed().map { i in
                        point(track.railPoint(high, index: wrap(i), deformation: deformation))
                    }
                    slopeBands[band].addLines(between: outer + inner)
                    slopeBands[band].closeSubpath()
                }
            }
        }
        for stretch in Self.runs(of: (start ... end).filter { i in
            tilt(i) < 0.02 && simd_length(track.slopeVector(at: wrap(i))) > Self.slopeMarkFloor
        }) {
            slopeBands[0].addLines(between: stretch.map { rail(.right, $0) } + stretch.reversed().map { rail(.left, $0) })
            slopeBands[0].closeSubpath()
        }
        // A pad is a faint patch under its marks. (A time warp draws its own pocket.)
        for pad in track.pads.indices where !track.isWarp(pad) {
            for i in start ..< end {
                guard let a = track.padEdges(pad, at: wrap(i)), let b = track.padEdges(pad, at: wrap(i + 1)) else { continue }
                slopeBands[0].addLines(between: [point(a.right), point(a.left), point(b.left), point(b.right)])
                slopeBands[0].closeSubpath()
            }
        }
        for (node, path) in zip(chunk.slopeBands, slopeBands) { node.path = path }

        // Kerbs on the inside of the tight stuff only.
        let red = CGMutablePath()
        let white = CGMutablePath()
        for side in RailSide.allCases {
            for i in start ..< end where track.curvature[i] * side.sign > 1.3 {
                let next = wrap(i + 1)
                let inset = side.sign * 0.012
                let a = track.railPoint(side, index: i, deformation: deformation) - track.samples[i].normal * inset
                let b = track.railPoint(side, index: next, deformation: deformation) - track.samples[next].normal * inset
                let stripe = (i / 4).isMultiple(of: 2) ? red : white
                stripe.move(to: point(a))
                stripe.addLine(to: point(b))
            }
        }
        chunk.kerbRed.path = red
        chunk.kerbWhite.path = white

        func marked(_ masks: [[Bool]]) -> CGMutablePath {
            let path = CGMutablePath()
            for side in RailSide.allCases {
                let mask = masks[side.rawValue]
                for i in start ..< end where mask[i] && mask[wrap(i + 1)] {
                    path.move(to: rail(side, i))
                    path.addLine(to: rail(side, i + 1))
                }
            }
            return path
        }
        chunk.kickers.path = marked(kickerMask)
        chunk.teeth.path = marked(teethMask)
        let strips = marked(jumpMask)
        // Short angled ticks indicate the forward lean of the repulsor.
        for side in RailSide.allCases {
            for i in start ..< end where jumpMask[side.rawValue][i] && i.isMultiple(of: 3) {
                let lean = track.jumpZone(side, at: i).lean ?? 0
                let sample = track.samples[i]
                let edge = track.railPoint(side, index: i, deformation: deformation)
                strips.move(to: point(edge))
                strips.addLine(to: point(edge + sample.tangent * (0.02 * lean) - sample.normal * (side.sign * 0.06)))
            }
        }
        chunk.jumps.path = strips

        // Bent rail glows hot, brighter the further it has gone.
        let dents = CGMutablePath()
        var deepest = 0.0
        for side in RailSide.allCases {
            for i in start ..< end {
                let depth = max(deformation.amount(side, at: i), deformation.amount(side, at: wrap(i + 1)))
                guard depth > 0.002 else { continue }
                deepest = max(deepest, depth)
                dents.move(to: rail(side, i))
                dents.addLine(to: rail(side, i + 1))
            }
        }
        chunk.dents.path = dents
        let heat = CGFloat(min(1, deepest / max(configuration.bendCap, 1e-6)))
        chunk.dents.strokeColor = Self.blend(Self.dentPale, Self.dentWarm, heat * 0.55).withAlphaComponent(0.6 + 0.4 * heat)
        chunk.ground.dirty = true
        chunk.rails.dirty = true
        if !red.isEmpty || !white.isEmpty { chunk.lines.dirty = true }
        applyShown(chunk: index)
    }

    /// One shape node's path and paint, as a value a bake can carry off
    /// the main thread while the scene moves on.
    struct Brush: @unchecked Sendable {
        let path: CGPath
        let fill: CGColor?
        let stroke: CGColor?
        let lineWidth: CGFloat
        let lineCap: CGLineCap
        let lineJoin: CGLineJoin
    }

    /// Every chunk's still paint is on the glass: nothing waiting to bake.
    var paintReady: Bool {
        isBuilt && chunks.allSatisfy { $0.paintings.allSatisfy(\.painted) }
    }

    /// Sends every painting whose paths changed since it was last drawn
    /// off to be stroked, a few a frame, and hangs each one on its sprite
    /// as it comes back. Paintings never yet baked go first, the rest in
    /// turn from `bakeCursor`.
    func bakePaintings() {
        guard !chunks.isEmpty else { return }
        var due: [(chunk: Int, painting: Chunk.Painting)] = []
        for (index, chunk) in chunks.enumerated() {
            for painting in chunk.paintings where painting.dirty && !painting.baking && painting.sprite.texture == nil {
                due.append((index, painting))
            }
        }
        for step in chunks.indices {
            let index = (bakeCursor + step) % chunks.count
            for painting in chunks[index].paintings where painting.dirty && !painting.baking && painting.sprite.texture != nil {
                due.append((index, painting))
            }
        }
        let scale = displayScale
        let budget = TrackReveal.paintBudget(
            initialLayers: chunks.count * chunks[0].paintings.count, coverUp: coverUp
        )
        for (index, painting) in due.prefix(budget) {
            bake(painting, scale: scale)
            bakeCursor = (index + 1) % chunks.count
        }
    }

    /// The frame is the paths' bounds plus their line width, so round caps
    /// and joins fit; the bitmap is at the glass's pixel density and the
    /// sprite is sized in points, so the paint sits exactly where the
    /// shapes were.
    func bake(_ painting: Chunk.Painting, scale: CGFloat) {
        painting.dirty = false
        let sprite = painting.sprite
        var frame = CGRect.null
        let wall = painting.bermWall
        if let wall { frame = frame.union(wall.bounds) }
        let brushes: [Brush] = painting.nodes.compactMap { node in
            guard let path = node.path, !path.isEmpty else { return nil }
            let fill = node.fillColor.cgColor
            let stroke = node.strokeColor.cgColor
            let brush = Brush(
                path: path,
                fill: fill.alpha > 0 ? fill : nil,
                stroke: stroke.alpha > 0 && node.lineWidth > 0 ? stroke : nil,
                lineWidth: node.lineWidth, lineCap: node.lineCap, lineJoin: node.lineJoin
            )
            guard brush.fill != nil || brush.stroke != nil else { return nil }
            frame = frame.union(path.boundingBoxOfPath.insetBy(dx: -node.lineWidth, dy: -node.lineWidth))
            return brush
        }
        guard !frame.isNull, frame.width.isFinite, frame.height.isFinite, frame.width < 8192, frame.height < 8192 else {
            sprite.texture = nil
            sprite.size = .zero
            painting.painted = true
            return
        }
        frame = frame.insetBy(dx: -2, dy: -2).integral
        painting.baking = true
        let generation = bakeGeneration
        Task.detached(priority: .userInitiated) { [weak painting, weak sprite, weak self] in
            let image = Self.paint(brushes, in: frame, scale: scale, wall: wall)
            await MainActor.run {
                guard let self, self.bakeGeneration == generation else { return }
                painting?.baking = false
                painting?.painted = true
                guard let image, let sprite, let painting else { return }
                sprite.texture = SKTexture(cgImage: image)
                sprite.size = frame.size
                sprite.position = CGPoint(x: frame.midX, y: frame.midY)
            }
        }
    }

    /// Strokes and fills `brushes` in order into a bitmap covering `frame`,
    /// `scale` pixels to the point. Core Graphics and SpriteKit both put y
    /// up, so the image lands on the sprite the way it was drawn.
    nonisolated static func paint(_ brushes: [Brush], in frame: CGRect, scale: CGFloat, wall: BermWallWash? = nil) -> CGImage? {
        let width = Int((frame.width * scale).rounded(.up))
        let height = Int((frame.height * scale).rounded(.up))
        guard width > 0, height > 0,
              let context = CGContext(
                  data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                  space: CGColorSpaceCreateDeviceRGB(),
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              )
        else { return nil }
        context.scaleBy(x: scale, y: scale)
        context.translateBy(x: -frame.minX, y: -frame.minY)
        context.setAllowsAntialiasing(true)
        context.setShouldAntialias(true)
        if let wall { paintBermWall(wall, into: context, frame: frame, scale: scale) }
        for brush in brushes {
            if let fill = brush.fill {
                context.setFillColor(fill)
                context.addPath(brush.path)
                context.fillPath()
            }
            if let stroke = brush.stroke {
                context.setStrokeColor(stroke)
                context.setLineWidth(brush.lineWidth)
                context.setLineCap(brush.lineCap)
                context.setLineJoin(brush.lineJoin)
                context.addPath(brush.path)
                context.strokePath()
            }
        }
        if let wall { paintGuides(wall, in: context) }
        return context.makeImage()
    }

    /// Consecutive indices split into unbroken runs, each at least two long.
    static func runs(of indices: [Int]) -> [[Int]] {
        var runs: [[Int]] = []
        for i in indices {
            if let last = runs.last?.last, last + 1 == i { runs[runs.count - 1].append(i) } else { runs.append([i]) }
        }
        return runs.filter { $0.count >= 2 }
    }

    /// The samples in `range` where the lap crosses a multiple of `every`
    /// arc length, each with its beat in a three-beat march. Measured on
    /// the lap, not per chunk, so marks run on evenly across chunk seams.
    func marks(_ range: Range<Int>, every: Double) -> [(index: Int, beat: Int)] {
        guard every > 1e-6 else { return [] }
        let count = track.samples.count
        return range.compactMap { i in
            let here = Int(track.samples[(i % count + count) % count].arcLength / every)
            let before = Int(track.samples[((i - 1) % count + count) % count].arcLength / every)
            return here != before ? (i, here % 3) : nil
        }
    }

    /// Lays a chunk's slope marks: rows across the road every
    /// `slopeMarkSpacing`, each mark turned the exact way the slope pushes
    /// there -- across, onward, back, or on a slant -- with one, two or
    /// three chevrons and brighter the harder it pushes. Pads get the same
    /// marks, only on the patch. Flat ground gets none. Sprites, one shared
    /// texture and shader: no shape node strokes per mark.
    func drawSlopeMarks(chunk index: Int) {
        let chunk = chunks[index]
        chunk.slopeMarks.removeAllChildren()
        let count = track.samples.count
        let spacing = Self.slopeMarkSpacing
        let ink = FeatureInk.lifted(Self.slopeColor, by: 0.45)
        func wrap(_ i: Int) -> Int { (i % count + count) % count }
        func mark(at centre: SIMD2<Double>, pointing direction: SIMD2<Double>, felt: Double, room: Double) {
            let level = Self.slopeMarkLevel(felt)
            let length = CGFloat(min(spacing * 0.75, room)) * pointsPerUnit
            let sprite = SKSpriteNode(texture: Self.slopeMarkFrames[level - 1], size: CGSize(width: length, height: length / 2))
            sprite.position = point(centre)
            sprite.zRotation = CGFloat(atan2(direction.y, direction.x))
            sprite.color = ink
            sprite.colorBlendFactor = 1
            sprite.alpha = [0.7, 0.85, 1.0][level - 1]
            sprite.shader = Self.slopeMarkShader
            chunk.slopeMarks.addChild(sprite)
        }
        func row(right: SIMD2<Double>, left: SIMD2<Double>, pointing direction: SIMD2<Double>, felt: Double) {
            let road = simd_length(left - right)
            let columns = max(1, Int(road / spacing))
            for column in 0 ..< columns {
                let centre = right + (left - right) * ((Double(column) + 0.5) / Double(columns))
                mark(at: centre, pointing: direction, felt: felt, room: road * 0.6)
            }
        }
        for (i, _) in marks(spans[index], every: spacing) {
            let at = wrap(i)
            let pull = track.slopeVector(at: at)
            let felt = simd_length(pull)
            if felt > Self.slopeMarkFloor {
                row(right: track.railPoint(.right, index: at), left: track.railPoint(.left, index: at), pointing: pull / felt, felt: felt)
            }
            for pad in track.pads.indices where !track.isWarp(pad) {
                guard let edges = track.padEdges(pad, at: at) else { continue }
                row(right: edges.right, left: edges.left, pointing: track.padDirection(pad, at: at), felt: track.pads[pad].depth)
            }
        }
    }

    /// A chevron, point first, `size` units long, added to `path`.
    /// A chevron, point first, `size` units long, added to `path`.
    func chevron(into path: CGMutablePath, at centre: SIMD2<Double>, pointing direction: SIMD2<Double>, size: Double) {
        let side = SIMD2(-direction.y, direction.x)
        let tip = centre + direction * (size * 0.5)
        let back = centre - direction * (size * 0.5)
        path.move(to: point(back + side * (size * 0.6)))
        path.addLine(to: point(tip))
        path.addLine(to: point(back - side * (size * 0.6)))
    }

    /// Marks the chunks whose rails a new dent moved. A chunk draws its
    /// samples and the one past its end, and its tarmac laps a sample
    /// either side, so a sample on a seam marks the chunk across it too;
    /// one in the middle marks only its own. With ten ships grinding the
    /// rails, redrawing every dent's chunk and both neighbours in full on
    /// every revision was a tenth of a Mac host's main thread.
    func refreshRails(_ deformation: RailDeformation) {
        let count = track.samples.count
        drawnRevision = deformation.revision
        guard drawnLeft.count == count, deformation.left.count == count, chunkOf.count == count, !chunks.isEmpty else { return }
        for i in 0 ..< count where deformation.left[i] != drawnLeft[i] || deformation.right[i] != drawnRight[i] {
            railDirty.insert(chunkOf[i])
            railDirty.insert(chunkOf[(i - 1 + count) % count])
            railDirty.insert(chunkOf[(i + 1) % count])
        }
        drawnLeft = deformation.left
        drawnRight = deformation.right
    }

    /// Redraws a few of the chunks waiting on dented rails, each at most
    /// `railRedrawInterval` apart, from the latest deformation -- a dent
    /// made since it was marked is drawn with it, and one made after
    /// marks it again.
    func drainRailRedraws(_ deformation: RailDeformation) {
        var budget = Self.railRedrawsPerFrame
        let now = CACurrentMediaTime()
        for index in railDirty.sorted() {
            guard budget > 0 else { break }
            if let last = railDrawnAt[index], now - last < Self.railRedrawInterval { continue }
            railDirty.remove(index)
            if chunks.indices.contains(index) { drawRails(chunk: index, deformation: deformation) }
            railDrawnAt[index] = now
            budget -= 1
        }
    }

    /// Draws dynamic gravity ruts that get progressively darker and deeper from ship traffic.
    func drawRuts(chunk index: Int, rutMap: TrackRutMap) {
        let chunk = chunks[index]
        let count = track.samples.count
        let start = spans[index].lowerBound
        let end = spans[index].upperBound
        func wrap(_ i: Int) -> Int { (i % count + count) % count }

        let rutPath = CGMutablePath()
        let lipPath = CGMutablePath()
        var maxWearInChunk = 0.0

        for i in start ..< end {
            let next = wrap(i + 1)
            let s1 = track.samples[i]
            let s2 = track.samples[next]
            for bin in 0 ..< TrackRutMap.binCount {
                let wear = (rutMap.wear(at: i, bin: bin) + rutMap.wear(at: next, bin: bin)) * 0.5
                guard wear > 0.025 else { continue }
                maxWearInChunk = max(maxWearInChunk, wear)
                let offset = TrackRutMap.normalizedOffset(forBin: bin)
                let width1 = offset >= 0 ? track.leftWidth[i] : track.rightWidth[i]
                let width2 = offset >= 0 ? track.leftWidth[next] : track.rightWidth[next]
                let p1 = point(s1.point + s1.normal * (offset * width1))
                let p2 = point(s2.point + s2.normal * (offset * width2))
                rutPath.move(to: p1)
                rutPath.addLine(to: p2)
                if wear > 0.12 {
                    let lip1 = CGPoint(x: p1.x + CGFloat(s1.normal.x) * 1.6, y: p1.y + CGFloat(s1.normal.y) * 1.6)
                    let lip2 = CGPoint(x: p2.x + CGFloat(s2.normal.x) * 1.6, y: p2.y + CGFloat(s2.normal.y) * 1.6)
                    lipPath.move(to: lip1)
                    lipPath.addLine(to: lip2)
                }
            }
        }

        chunk.ruts.path = rutPath
        chunk.rutLips.path = lipPath

        // Fine track-bin grooves preserve the old readable racing lines. They
        // are slightly wider than before, but never smear into a hull-wide band.
        let wearFactor = CGFloat(min(1.0, maxWearInChunk))
        chunk.ruts.lineWidth = stroke(0.020 + 0.024 * wearFactor, atLeast: 2.0)
        let alpha = min(0.88, 0.22 + 0.58 * wearFactor)
        chunk.ruts.strokeColor = SKColor(red: 0.010, green: 0.014, blue: 0.024, alpha: alpha)
        chunk.rutLips.lineWidth = stroke(0.008, atLeast: 0.8)
        chunk.rutLips.strokeColor = SKColor(white: 0.45, alpha: min(0.35, 0.10 + 0.25 * wearFactor))
        chunk.lines.dirty = true
    }

    /// Marks the chunks whose grooves changed since they were drawn. The
    /// map's revision moves on every tick a ship is rolling, and redrawing
    /// every chunk on each one rebuilt the whole lap's grooves ten times a
    /// second, at a cost that grew with every lap carved -- the race got
    /// laggier the longer it ran. The rails diff per sample the same way.
    func refreshRuts(_ rutMap: TrackRutMap) {
        drawnRutRevision = rutMap.revision
        let count = track.samples.count
        let bins = TrackRutMap.binCount
        guard !chunks.isEmpty, chunkOf.count == count, rutMap.sampleCount == count, rutMap.wear.count == count * bins else { return }
        let wear = rutMap.wear
        guard drawnWear.count == wear.count else {
            rutDirty.formUnion(chunks.indices)
            drawnWear = wear
            return
        }
        for i in 0 ..< count {
            let base = i * bins
            var changed = false
            for b in base ..< base + bins where wear[b] != drawnWear[b] {
                changed = true
                break
            }
            guard changed else { continue }
            // A chunk's grooves run on to the sample past its end, so a
            // change there redraws the chunk before it as well.
            rutDirty.insert(chunkOf[i])
            rutDirty.insert(chunkOf[(i - 1 + count) % count])
        }
        drawnWear = wear
    }

    /// Redraws a few of the chunks waiting on new grooves. A chunk drawn
    /// late draws the latest map, and anything carved since the last look
    /// marks it again, so nothing is lost by spreading the work out.
    /// A chunk is redrawn at most `rutRedrawInterval` apart: every carve
    /// under every ship marks its chunk, and redrawing (and re-baking) a
    /// chunk per carve cost ~110 bakes a second late in a race.
    func drainRutRedraws(_ rutMap: TrackRutMap) {
        var budget = Self.rutRedrawsPerFrame
        let now = CACurrentMediaTime()
        for index in rutDirty.sorted() {
            guard budget > 0 else { break }
            if let last = rutDrawnAt[index], now - last < Self.rutRedrawInterval { continue }
            rutDirty.remove(index)
            if chunks.indices.contains(index) { drawRuts(chunk: index, rutMap: rutMap) }
            rutDrawnAt[index] = now
            budget -= 1
        }
    }

    /// The star the bridge's shadow falls away from. A sun if the sky has
    /// one, otherwise a pulsar or a cluster; with none of those, a point
    /// off the track where a star is hung for the occasion.
    static func bridgeLight(track: TrackGeometry, scenery: Scenery) -> (position: SIMD2<Double>, landmarkIndex: Int?) {
        let lights = scenery.landmarks.enumerated().filter {
            $0.element.kind == .sun || $0.element.kind == .pulsar || $0.element.kind == .cluster
        }
        if let star = lights.max(by: { a, b in
            let aSun = a.element.kind == .sun
            let bSun = b.element.kind == .sun
            if aSun != bSun { return !aSun }
            return a.element.size < b.element.size
        }) {
            return (star.element.position, star.offset)
        }
        var low = SIMD2<Double>(repeating: .greatestFiniteMagnitude)
        var high = -low
        for sample in track.samples {
            low = simd_min(low, sample.point)
            high = simd_max(high, sample.point)
        }
        return (high + SIMD2(0.4, 0.3), nil)
    }

    /// One world-space push, from the light through the bridge.
    static func shadowOffset(awayFrom light: SIMD2<Double>, track: TrackGeometry) -> SIMD2<Double> {
        var center = SIMD2<Double>.zero
        var count = 0.0
        for index in track.samples.indices where !track.hasBridges || track.isRaised(index) {
            center += track.samples[index].point
            count += 1
        }
        if count > 0 { center /= count }
        let away = center - light
        let length = simd_length(away)
        let direction = length > 1e-4 ? away / length : SIMD2(0.78, -0.63)
        return direction * Self.bridgeShadowReach
    }


    /// Compiling the grid shader on every race's first build was tens of
    /// milliseconds, and a new source-compiled shader each time held the
    /// old ones. One compiled shader, copied per grid, with its own uniforms.
    private static let compiledDotShader = SKShader(source: TrackScene.dotShaderSource)

    static func makeDotShader(uniforms: [SKUniform]) -> SKShader {
        let shader = (compiledDotShader.copy() as? SKShader) ?? SKShader(source: TrackScene.dotShaderSource)
        shader.uniforms = uniforms
        return shader
    }

    func buildBackdrop() {
        var low = SIMD2<Double>(repeating: .greatestFiniteMagnitude)
        var high = -low
        for sample in track.samples {
            low = simd_min(low, sample.point)
            high = simd_max(high, sample.point)
        }

        // A faint dot grid fixed to the ground, out past the glass's edges.
        // One sprite with a fragment shader: as a shape node of thousands of
        // squares, the renderer copied every square's vertices again on
        // every frame, a tenth of a Mac's frame budget.
        let pad = 3.0
        let step = 0.25
        let side = max(1, 0.009 * pointsPerUnit)
        let x0 = ((low.x - pad) / step).rounded(.down) * step
        let y0 = ((low.y - pad) / step).rounded(.down) * step
        let cells = SIMD2(((high.x + pad - x0) / step).rounded(.up), ((high.y + pad - y0) / step).rounded(.up))
        let origin = point(SIMD2(x0, y0))
        let far = point(SIMD2(x0 + cells.x * step, y0 + cells.y * step))
        let ground = SKSpriteNode(texture: Self.blankTexture, size: CGSize(width: far.x - origin.x, height: far.y - origin.y))
        ground.anchorPoint = .zero
        ground.position = origin
        ground.zPosition = -5
        ground.shader = Self.makeDotShader(uniforms: [
            SKUniform(name: "u_cells", vectorFloat2: vector_float2(Float(cells.x), Float(cells.y))),
            SKUniform(name: "u_half", float: Float(side / (CGFloat(step) * pointsPerUnit) / 2)),
        ])
        if FeatureInk.look.grid { trackLayer.addChild(ground) }

        // The track's sky: its colour, its glow, and its landmarks hung
        // behind the road, dim enough that every ship still reads.
        let scenery = track.scenery
        let light = Self.bridgeLight(track: track, scenery: scenery)
        bridgeShadowFall = Self.shadowOffset(awayFrom: light.position, track: track)
        backgroundColor = SceneryArt.background(scenery.theme)
        if let sky = SceneryArt.sky(scenery, size: size) {
            let wash = SKSpriteNode(texture: SKTexture(image: sky), size: size)
            wash.zPosition = -1
            starLayer.addChild(wash)
        }
        let scale = displayScale
        func hang(_ landmark: Scenery.Landmark, casting: Bool) {
            var side = CGFloat(landmark.size) * SceneryArt.scale(landmark.kind) * pointsPerUnit * SceneryArt.extent(landmark.kind) * 2
            if casting { side *= 1.08 }
            guard side > 2 else { return }
            let image = SceneryArt.image(landmark.kind, hue: landmark.hue, pixels: side * scale)
            let node = SKSpriteNode(texture: SKTexture(image: image), size: CGSize(width: side, height: side))
            node.position = point(landmark.position)
            node.zRotation = CGFloat(landmark.turn)
            node.alpha = casting ? 1 : SceneryArt.alpha(landmark.kind)
            node.zPosition = -8
            trackLayer.addChild(node)
        }
        for (index, landmark) in scenery.landmarks.enumerated() {
            hang(landmark, casting: index == light.landmarkIndex)
        }
        // A sky with no star of its own still gets one, off the road, so the
        // bridge's shadow has something to fall away from.
        if light.landmarkIndex == nil {
            hang(Scenery.Landmark(kind: .sun, x: light.position.x, y: light.position.y, size: 0.7, hue: 0.08), casting: true)
        }

        // Stars across the glass itself; the view never moves, so neither do they.
        if let stars = SceneryArt.starField(scenery, size: size, scale: scale) {
            let field = SKSpriteNode(texture: SKTexture(image: stars), size: size)
            starLayer.addChild(field)
        }
    }

    func addStartLine() {
        let sample = track.samples[0]
        let left = track.halfWidth(.left, index: 0)
        let right = track.halfWidth(.right, index: 0)
        let square = 0.022
        let checks = CGMutablePath()
        var lateral = -right
        var column = 0
        while lateral < left - 1e-9 {
            let next = min(left, lateral + square)
            for row in 0 ..< 2 where (column + row).isMultiple(of: 2) {
                let back = Double(row) * square - square
                let corners = [(lateral, back), (next, back), (next, back + square), (lateral, back + square)]
                checks.addLines(between: corners.map {
                    point(sample.point + sample.normal * $0.0 + sample.tangent * $0.1)
                })
                checks.closeSubpath()
            }
            lateral = next
            column += 1
        }
        let line = SKShapeNode(path: checks)
        line.fillColor = SKColor(white: 1, alpha: 0.9)
        line.strokeColor = .clear
        // Over the rails, berms and kickers, so nothing painted up to the
        // line runs across it; and up on the deck if the line is on one.
        line.zPosition = 6.5 + Self.lift(track.tier(0))
        trackLayer.addChild(line)
    }
}
extension TrackScene {
    /// The race and editor use the same world coordinates, with y pointing up.
    nonisolated static func bermQuads(track: TrackGeometry, configuration: TrackConfiguration,
                                     deformation: RailDeformation?, range: Range<Int>,
                                     pointsPerUnit: CGFloat) -> [BermFaceQuad] {
        guard !range.isEmpty else { return [] }
        let count = track.samples.count
        let repeats = max(1, (track.totalLength / 0.12).rounded()) / track.totalLength
        func point(_ v: SIMD2<Double>) -> CGPoint {
            CGPoint(x: CGFloat(v.x) * pointsPerUnit, y: CGFloat(v.y) * pointsPerUnit)
        }
        var quads: [BermFaceQuad] = []
        for side in RailSide.allCases {
            func section(_ i: Int) -> TrackEngine.BowlProfile? {
                TrackEngine.bowlProfile(side: side, index: i, track: track,
                                        configuration: configuration, deformation: deformation)
            }
            let fades = BermQuarterPipe.endFades(range: range.lowerBound ..< range.upperBound + 1, count: count,
                                                 segment: { track.segmentLength[$0] }, exists: { section($0) != nil })
            var previous = section(range.lowerBound)
            for i in range {
                let j = (i + 1) % count
                let next = section(j)
                defer { previous = next }
                guard let a = previous, let b = next else { continue }
                let outA = track.samples[i].normal * side.sign
                let outB = track.samples[j].normal * side.sign
                quads.append(BermFaceQuad(
                    tier: track.tier(i),
                    railA: point(track.railPoint(side, index: i, deformation: deformation)),
                    railB: point(track.railPoint(side, index: j, deformation: deformation)),
                    footA: point(track.samples[i].point + outA * a.visibleFoot),
                    footB: point(track.samples[j].point + outB * b.visibleFoot),
                    hatchStart: track.samples[i].arcLength * repeats,
                    hatchSpan: track.segmentLength[i] * repeats,
                    outwardA: point(outA), outwardB: point(outB), a: a, b: b,
                    fadeA: fades[i - range.lowerBound], fadeB: fades[i - range.lowerBound + 1]
                ))
            }
        }
        return quads
    }

    /// All distances are ship-centre positions. The rail itself is a hull
    /// radius farther out than the top of the climb.
    struct LipGuide: Sendable {
        var tier: Int
        var lip: CGPoint
        var end: CGPoint
        var inner: CGPoint
        var innerEnd: CGPoint
        var softness: CGFloat
        var hold: CGFloat
        var rib: Bool
        var flat: Bool
        /// The berm's end fade at the guide's start and end.
        var fade: CGFloat = 1
        var fadeEnd: CGFloat = 1
        /// The flat top deck's inner edge (where the curved ramp meets
        /// the deck) and the outer rail, at the guide's start and end.
        var deckInner: CGPoint = .zero
        var deckInnerEnd: CGPoint = .zero
        var rail: CGPoint = .zero
        var railEnd: CGPoint = .zero
        /// Flat top deck width, ship-centre travel in from the limit; 0 none.
        var deck: CGFloat = 0
    }

    nonisolated static func lipGuides(track: TrackGeometry, configuration c: TrackConfiguration,
                                     deformation: RailDeformation?, range: Range<Int>, unit: CGFloat) -> [LipGuide] {
        var guides: [LipGuide] = []
        for side in RailSide.allCases {
            func section(_ i: Int) -> (lip: CGPoint, inner: CGPoint, soft: CGFloat, hold: CGFloat, flat: Bool, deckInner: CGPoint, rail: CGPoint, deck: CGFloat)? {
                let amount = track.berm(side, at: i)
                guard amount > 0, track.jumpZone(side, at: i) == .clear, !track.rideOpens(side, at: i) else { return nil }
                let face = TrackEngine.bowlProfile(side: side, index: i, track: track, configuration: c, deformation: deformation)
                // With lip pull off (Float, Flow and Surge, or Race Tuning's
                // berm hold at 0) a stretch's Hold still sets how hard the
                // wall grips a ship on contact, so the ledge shows that,
                // sized as at stock pull, instead of vanishing.
                let hold = c.bermHold > 0
                    ? TrackEngine.bermAssist(side: side, index: i, track: track, configuration: c)
                    : Double(Self.ledgeStockHold) * min(1, amount) * max(0, track.bermHoldScale(side, at: i))
                let soft = min(1, amount) * (face == nil ? track.bermSquish(side, at: i) : c.bermSquish)
                let deck = CGFloat(face?.deck ?? 0)
                guard soft > 0 || hold > 0 || deck > 0 else { return nil }
                let sample = track.samples[i]
                let limit = track.halfWidth(side, index: i, deformation: deformation) - c.shipRadius
                let inner = face.map { max($0.visibleFoot, $0.foot + $0.depth * TrackEngine.squishStart(c)) }
                    ?? (limit - c.shipRadius)
                func point(_ offset: Double) -> CGPoint {
                    let p = sample.point + sample.normal * (offset * side.sign)
                    return CGPoint(x: p.x * unit, y: p.y * unit)
                }
                let deckInner = limit - Double(deck)
                return (point(limit), point(inner), CGFloat(soft), CGFloat(hold), face == nil,
                        point(deckInner), point(limit + c.shipRadius), deck)
            }
            guard let first = range.first else { continue }
            let fades = BermQuarterPipe.endFades(range: range.lowerBound ..< range.upperBound + 1, count: track.samples.count,
                                                 segment: { track.segmentLength[$0] }, exists: { section($0) != nil })
            var previous = section(first)
            for i in range {
                let next = section((i + 1) % track.samples.count)
                defer { previous = next }
                guard let a = previous, let b = next, a.flat == b.flat else { continue }
                let start = track.samples[i].arcLength
                let rib = floor(start / 0.09) != floor((start + track.segmentLength[i]) / 0.09)
                guides.append(LipGuide(tier: track.tier(i), lip: a.lip, end: b.lip, inner: a.inner, innerEnd: b.inner,
                                       softness: a.soft, hold: a.hold, rib: rib, flat: a.flat,
                                       fade: CGFloat(fades[i - first]), fadeEnd: CGFloat(fades[i - first + 1]),
                                       deckInner: a.deckInner, deckInnerEnd: b.deckInner, rail: a.rail, railEnd: b.rail,
                                       deck: min(a.deck, b.deck)))
            }
        }
        return guides
    }

    /// The berm hold drawn as a ledge one ship radius thick: stock Race
    /// Tuning berm hold with a stretch at Hold 100%.
    nonisolated static let ledgeStockHold: CGFloat = 0.1

    nonisolated static func paintGuides(_ wall: BermWallWash, in context: CGContext) {
        let radius = wall.radius * wall.unit
        context.setLineCap(.round)
        let space = CGColorSpaceCreateDeviceRGB()
        let stops: [CGFloat] = [0, 0.25, 0.5, 0.75, 1]
        // Premultiplied-free RGBA stops whose alpha rises out of the face:
        // nothing at the cushion's inner edge, full at the lip.
        func rising(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ alpha: CGFloat) -> CGGradient? {
            let components = stops.flatMap { [r, g, b, alpha * CGFloat(BermQuarterPipe.riseFromInner(Double($0)))] }
            return CGGradient(colorSpace: space, colorComponents: components, locations: stops, count: stops.count)
        }
        func mid(_ a: CGPoint, _ b: CGPoint) -> CGPoint { CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2) }
        var mint: [(a: CGPoint, b: CGPoint, width: CGFloat, fade: CGFloat)] = []
        var railMint: [(a: CGPoint, b: CGPoint, width: CGFloat, fade: CGFloat)] = []
        defer {
            // Butt ends: the segments meet end to end, and round caps would
            // bead where the ledge fades in and out.
            context.setLineCap(.butt)
            for segment in mint {
                context.setStrokeColor(red: 0, green: 0, blue: 0, alpha: 0.6 * segment.fade)
                context.setLineWidth(segment.width + 2)
                context.strokeLineSegments(between: [segment.a, segment.b])
            }
            for segment in mint {
                context.setStrokeColor(red: 0.33, green: 1, blue: 0.74, alpha: segment.fade)
                context.setLineWidth(segment.width)
                context.strokeLineSegments(between: [segment.a, segment.b])
            }
            for segment in railMint {
                context.setStrokeColor(red: 0, green: 0, blue: 0, alpha: 0.55 * segment.fade)
                context.setLineWidth(segment.width + 1.5)
                context.strokeLineSegments(between: [segment.a, segment.b])
            }
            for segment in railMint {
                context.setStrokeColor(red: 0.33, green: 1, blue: 0.74, alpha: segment.fade)
                context.setLineWidth(segment.width)
                context.strokeLineSegments(between: [segment.a, segment.b])
            }
        }
        for g in wall.guides {
            let soft = min(1, g.softness).squareRoot()
            // The berm's front and back ease in from the road.
            let fade = (g.fade + g.fadeEnd) / 2
            guard fade > 0.002 else { continue }
            let inner = mid(g.inner, g.innerEnd)
            // With a flat top deck the cushion ends at the deck's inner
            // edge, where the curved ramp meets the deck.
            let decked = g.deck > 0
            let top = decked ? g.deckInner : g.lip
            let topEnd = decked ? g.deckInnerEnd : g.end
            let topMid = mid(top, topEnd)
            if soft > 0 {
                // A cushion has transverse ribs. A flat spring has separate
                // teeth instead of a continuous soft face. Both come up out
                // of the face toward the lip instead of starting at a line.
                if !g.flat, let wash = rising(1, 0.53, 0.08, 0.32 * soft * fade) {
                    context.saveGState()
                    context.addLines(between: [top, topEnd, g.innerEnd, g.inner])
                    context.closePath()
                    context.clip()
                    context.drawLinearGradient(wash, start: inner, end: topMid, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
                    context.restoreGState()
                }
                if g.rib, let ink = rising(1, 0.72, 0.24, (0.32 + 0.65 * soft) * fade) {
                    context.saveGState()
                    context.setLineWidth(max(0.8, radius * (0.1 + 0.22 * soft)))
                    context.move(to: g.inner)
                    context.addLine(to: top)
                    context.replacePathWithStrokedPath()
                    context.clip()
                    context.drawLinearGradient(ink, start: g.inner, end: topMid, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
                    context.restoreGState()
                }
            }
            if decked {
                // The flat top deck: a level band from the fixed outer
                // rail (the coping) in to the deck's inner edge, where the
                // curved ramp meets it square. Flat across, so it is lit
                // evenly, a touch brighter toward the rail, with a crisp
                // lip line at the inner edge.
                let deck: [CGFloat] = [
                    0.66, 0.71, 0.73, 0.95 * fade,
                    0.62, 0.67, 0.70, 0.95 * fade,
                    0.57, 0.62, 0.65, 0.95 * fade,
                ]
                if let topFill = CGGradient(colorSpace: space, colorComponents: deck, locations: [0, 0.5, 1], count: 3) {
                    context.saveGState()
                    context.addLines(between: [g.rail, g.railEnd, g.deckInnerEnd, g.deckInner])
                    context.closePath()
                    context.clip()
                    context.drawLinearGradient(topFill, start: mid(g.rail, g.railEnd), end: topMid, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
                    context.restoreGState()
                }
                // Crisp lip where the deck drops to the curved ramp.
                mint.append((g.deckInner, g.deckInnerEnd, max(1.5, radius * 0.22), fade))
                // The fixed coping line on the outer rail.
                railMint.append((g.rail, g.railEnd, max(2, radius * 0.3), fade))
            }
        }
    }

    /// Two physical cross sections with the projected ground footprint.
    struct BermFaceQuad: Sendable {
        var tier: Int
        var railA: CGPoint
        var railB: CGPoint
        var footA: CGPoint
        var footB: CGPoint
        var hatchStart: Double
        var hatchSpan: Double
        var outwardA: CGPoint
        var outwardB: CGPoint
        var a: TrackEngine.BowlProfile
        var b: TrackEngine.BowlProfile
        /// How far the face has eased in from the road at each cross
        /// section: 0 at the berm's front and back ends, 1 once
        /// BermQuarterPipe.endFadeLength in.
        var fadeA: Double = 1
        var fadeB: Double = 1
    }

    /// The smooth shading of every outside berm face in a chunk, painted
    /// pixel by pixel into the rails painting so there are no band edges
    /// across the face and no seams where one chunk meets the next.
    struct BermWallWash: @unchecked Sendable {
        var quads: [BermFaceQuad]
        var guides: [LipGuide] = []
        var unit: CGFloat
        /// Premultiplied RGBA, 0...1: the face at its foot and at its lip.
        var foot: SIMD4<Float>
        var lip: SIMD4<Float>
        /// Track units: how far the drop shadow reaches beyond the lip.
        var dropReach: CGFloat
        /// Points: the bright lip line's width.
        var lipWidth: CGFloat
        /// Premultiplied bright lip colour.
        var brightLip: SIMD4<Float>
        var shadowDirection: SIMD2<Double>
        var radius: Double
        var gravity: Double
        /// Scales the display grade so a stock bowl's lip reads as
        /// BermQuarterPipe.stockLipGrade in either ruleset when spacing and
        /// inking the hatch. Glide's display gravity is far gentler, so
        /// without this its quarter pipes would draw nearly flat.
        var contourScale: Double = 1

        var bounds: CGRect {
            var rect = CGRect.null
            for g in guides {
                for p in [g.lip, g.end, g.inner, g.innerEnd] {
                    rect = rect.union(CGRect(x: p.x, y: p.y, width: 0, height: 0))
                }
            }
            for quad in quads {
                for p in [quad.railA, quad.railB, quad.footA, quad.footB] {
                    rect = rect.union(CGRect(x: p.x, y: p.y, width: 0, height: 0))
                }
                for (rail, out) in [(quad.railA, quad.outwardA), (quad.railB, quad.outwardB)] {
                    let far = CGPoint(x: rail.x + out.x * dropReach * 1.2, y: rail.y + out.y * dropReach * 1.2)
                    rect = rect.union(CGRect(x: far.x, y: far.y, width: 0, height: 0))
                }
            }
            // The hold ledge can reach up to three ship radii in from the
            // lip, past the guides' inner points, plus its shaded front.
            if guides.contains(where: { $0.hold > 0 }) {
                rect = rect.insetBy(dx: -radius * unit * 3.6, dy: -radius * unit * 3.6)
            }
            return rect
        }
    }
}

extension TrackScene {
    /// The colours of the wall's face: dark at its foot, where it meets
    /// the road and its shadow lies, brightening up to the lip. Opaque, so
    /// two chunks' washes can never double up along a seam.
    static func bermWallWash(_ quads: [BermFaceQuad], road: SKColor, configuration: TrackConfiguration,
                             pointsPerUnit: CGFloat, shadow: SIMD2<Double>) -> BermWallWash {
        func rgba(_ colour: SKColor) -> SIMD4<Float> {
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            colour.getRed(&r, green: &g, blue: &b, alpha: &a)
            return SIMD4(Float(r * a), Float(g * a), Float(b * a), Float(a))
        }
        return BermWallWash(
            quads: quads, unit: pointsPerUnit,
            foot: rgba(road),
            lip: rgba(Self.blend(road, .white, 0.45)),
            dropReach: 0.09,
            lipWidth: max(0.024 * pointsPerUnit, 2.2) * Self.weight(.berm),
            brightLip: rgba(Self.blend(road, .white, 0.68)),
            shadowDirection: simd_normalize(shadow),
            radius: configuration.shipRadius,
            // Display units for potential energy. One scale per ruleset,
            // fixed across tracks, tuning, widths and individual berms.
            gravity: configuration.glideEnabled ? 3.25 : 38.5,
            contourScale: configuration.glideEnabled ? 11.5 : 1
        )
    }

    /// Top-down relief lighting. The height field is the work needed to
    /// climb the bowl, so its derivative is the force a hull pushes against.
    nonisolated static func paintBermWall(_ wall: BermWallWash, into context: CGContext, frame: CGRect, scale: CGFloat) {
        guard let data = context.data, !wall.quads.isEmpty else { return }
        let pixels = data.assumingMemoryBound(to: UInt8.self)
        let bytesPerRow = context.bytesPerRow
        let width = context.width, height = context.height
        let quads = wall.quads
        let dropReach = Double(wall.dropReach)
        func blend(_ offset: Int, _ colour: SIMD4<Float>) {
            let keep = 1 - colour.w
            for c in 0 ..< 3 {
                let dst = Float(pixels[offset + c]) / 255
                pixels[offset + c] = UInt8(min(255, max(0, (colour[c] + dst * keep) * 255 + 0.5)))
            }
            let dstA = Float(pixels[offset + 3]) / 255
            pixels[offset + 3] = UInt8(min(255, max(0, (colour.w + dstA * keep) * 255 + 0.5)))
        }
        // Rasterize one narrow face at a time. Testing every quad against
        // every pixel of the whole chunk could take longer than the countdown.
        for quad in quads {
            if Task.isCancelled { return }
            // Extend along the same parametric axes as faceCoordinates so
            // the footprint also covers the soft foot and the cast shadow.
            func along(_ a: CGPoint, _ b: CGPoint, _ t: CGFloat) -> CGPoint {
                CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
            }
            let a = quad.footA, b = quad.footB, c = quad.railB, d = quad.railA
            let liftA = quad.a.climbWork(at: 1) / wall.gravity
            let liftB = quad.b.climbWork(at: 1) / wall.gravity
            // foot + depth is the top of the curve: the rail's limit, or
            // the flat top deck's inner edge when the berm has a deck.
            let widthA = quad.a.foot + quad.a.depth + quad.a.deck + wall.radius - quad.a.visibleFoot
            let widthB = quad.b.foot + quad.b.depth + quad.b.deck + wall.radius - quad.b.visibleFoot
            // Distance over the curved surface from the foot, at both cross
            // sections, for laying the hatch at equal steps on the bowl
            // itself: wide on the near-flat transition, packed at the lip.
            let reachA = quad.a.depth + quad.a.deck + wall.radius, reachB = quad.b.depth + quad.b.deck + wall.radius
            let surfaceA = BermQuarterPipe.surfaceTable(lipGrade: quad.a.lipPull / wall.gravity * wall.contourScale,
                                                        exponent: quad.a.exponent, depth: quad.a.depth, reach: reachA)
            let surfaceB = BermQuarterPipe.surfaceTable(lipGrade: quad.b.lipPull / wall.gravity * wall.contourScale,
                                                        exponent: quad.b.exponent, depth: quad.b.depth, reach: reachB)
            let corners = [along(a, d, -0.6), along(b, c, -0.6), along(b, c, 1.6), along(a, d, 1.6)]
            let top = corners.map(\.y).max() ?? 0
            let bottom = corners.map(\.y).min() ?? 0
            let first = max(0, Int(((frame.maxY - top) * scale).rounded(.down)))
            let last = min(height, Int(((frame.maxY - bottom) * scale).rounded(.up)))
            guard first < last else { continue }
            for row in first ..< last {
                let y = frame.maxY - (CGFloat(row) + 0.5) / scale
                var left = frame.maxX, right = frame.minX
                for i in corners.indices {
                    let v = corners[i], w = corners[(i + 1) % 4]
                    guard (v.y > y) != (w.y > y) else { continue }
                    let x = v.x + (w.x - v.x) * ((y - v.y) / (w.y - v.y))
                    left = min(left, x)
                    right = max(right, x)
                }
                let lo = max(0, Int(((left - frame.minX) * scale).rounded(.down)))
                let hi = min(width, Int(((right - frame.minX) * scale).rounded(.up)))
                guard lo < hi else { continue }
                for column in lo ..< hi {
                    let offset = row * bytesPerRow + column * 4
                    guard pixels[offset + 3] == 0 else { continue }
                    let p = CGPoint(x: frame.minX + (CGFloat(column) + 0.5) / scale, y: y)
                    guard let hit = faceCoordinates(of: p, in: quad, margin: 0.6) else { continue }
                    let s = hit.s, u = hit.u
                    // Along the track: half-open, so the join between two
                    // quads belongs to exactly one of them.
                    guard s >= 0, s < 1 else { continue }
                    let lift = liftA + (liftB - liftA) * s
                    let form = lift / (0.08 + lift)
                    let faceWidth = hit.faceWidth
                    let outward = SIMD2(Double(quad.outwardA.x), Double(quad.outwardA.y)) + (SIMD2(Double(quad.outwardB.x), Double(quad.outwardB.y)) - SIMD2(Double(quad.outwardA.x), Double(quad.outwardA.y))) * s
                    let unit = simd_length(outward)
                    // The face points inward, opposite the outward rail normal.
                    let facing = simd_dot(outward, wall.shadowDirection) / max(unit, 1e-9)
                    let facePixels = faceWidth * Double(scale)
                    // The berm's front and back ease in from the road.
                    let fade = quad.fadeA + (quad.fadeB - quad.fadeA) * s
                    guard fade > 0.002 else { continue }
                    if u < 0 {
                        // The road. A quarter pipe has no line at its foot:
                        // the face starts as road colour and nothing is cast.
                        continue
                    } else if u <= 1 {
                        let fromLip = (1 - u) * facePixels
                        // No edge at the foot: the face's colour is the
                        // road's there, and it rises out of it.
                        let coverage = clamp01(fromLip + 0.5) * BermQuarterPipe.smoothstep(0, 0.3, u) * fade
                        guard coverage > 0.002 else { continue }
                        // The ship's centre reaches full load one hull
                        // radius before the rail. Keep the rolled rim lit.
                        let width = widthA + (widthB - widthA) * s
                        let depth = quad.a.depth + (quad.b.depth - quad.a.depth) * s
                        let deckWidth = quad.a.deck + (quad.b.deck - quad.a.deck) * s
                        let distance = depth + deckWidth + wall.radius - (1 - u) * width
                        let height = clamp01(distance / depth)
                        // On a flat top deck the surface past the curve's
                        // top is level, out to the rail.
                        let onDeck = deckWidth > 0 && distance > depth
                        let surface = quad.a.surface(toward: quad.b, fraction: s, height: height)
                        let grade = onDeck ? 0 : surface.pull / wall.gravity
                        let normalZ = 1 / (1 + grade * grade).squareRoot()
                        let diffuse = onDeck ? 0.9 : (0.72 + 0.69 * facing * grade) * normalZ
                        let steep = grade * normalZ
                        let light = Float(clamp01(0.38 * steep + 0.85 * (diffuse - 0.72)))
                        var colour = wall.foot + (wall.lip - wall.foot) * light
                        let shade = Float(1 - 0.65 * clamp01(0.72 - diffuse))
                        colour *= SIMD4(shade, shade, shade, 1)
                        // Equal intervals of travel along, and of distance
                        // over the curved bowl across: seen from above the
                        // diamonds open up on the transition and pack in
                        // toward the lip, tighter the steeper the berm.
                        let along = quad.hatchStart + s * quad.hatchSpan
                        let overA = BermQuarterPipe.surfaceDistance(surfaceA, reach: reachA, at: distance)
                        let overB = BermQuarterPipe.surfaceDistance(surfaceB, reach: reachB, at: distance)
                        let across = (overA + (overB - overA) * s) / 0.14
                        let localGrade = grade * wall.contourScale
                        let stretch = (1 + localGrade * localGrade).squareRoot()
                        let dx = quad.hatchSpan / max(1, hit.alongLength * Double(scale))
                        let dy = width * stretch / (0.14 * max(1, facePixels))
                        let pixel = (dx * dx + dy * dy).squareRoot()
                        // The lines come up out of the road with the grade.
                        let visibility = clamp01((0.22 - pixel) * 9) * BermQuarterPipe.hatchInk(localGrade: localGrade)
                            * min(1, form * 2.2) * fade
                        if visibility > 0 {
                            let groove = hatchCoverage(along + across, pixel: pixel)
                            let cross = hatchCoverage(along - across, pixel: pixel)
                            // Darker and brighter the steeper it gets here.
                            let ink = visibility * (0.6 + 0.4 * min(1, localGrade / BermQuarterPipe.stockLipGrade))
                            let dim = Float(1 - ink * groove * (0.46 - 0.12 * facing))
                            colour *= SIMD4(dim, dim, dim, 1)
                            colour += (wall.brightLip - colour) * Float(ink * cross * (0.3 + 0.08 * facing))
                        }
                        colour *= Float(coverage * form)
                        blend(offset, colour)
                        // Bright lip: a thin bright line just inside the
                        // rail, thinning and fading as the wall forms.
                        let lipBand = Double(wall.lipWidth) * Double(scale) * (0.25 + 0.75 * form)
                        let lipK = clamp01(1 - fromLip / max(lipBand, 0.5) + 0.5 / max(lipBand, 0.5))
                        let lipA = Float((0.6 + 0.3 * facing) * lipK * form * fade)
                        if lipA > 0.002 {
                            var lipColour = wall.brightLip
                            lipColour *= lipA
                            blend(offset, lipColour)
                        }
                    } else {
                        // Drop shadow beyond the lip, in track units out.
                        guard unit > 1e-6, facing > 0 else { continue }
                        let outUnits = (u - 1) * faceWidth / unit
                        let reach = min(dropReach, lift * 0.45) * facing
                        guard reach > 1e-9 else { continue }
                        guard outUnits < reach + 1 / Double(scale) / unit else { continue }
                        let k = clamp01(1 - outUnits / reach)
                        let edge = clamp01((reach - outUnits) * unit * Double(scale) + 0.5)
                        let a = Float(0.5 * k * form * edge * fade)
                        if a > 0.002 { blend(offset, SIMD4(0, 0, 0, a)) }
                    }
                }
            }
        }
    }

    /// Antialias each stroke with a one-pixel transition on either edge.
    nonisolated static func hatchCoverage(_ phase: Double, pixel: Double) -> Double {
        let distance = abs(phase - phase.rounded())
        return clamp01(0.5 + (max(0.035, pixel * 0.55) - distance) / max(pixel, 1e-6))
    }

    nonisolated static func clamp01(_ x: Double) -> Double { min(1, max(0, x)) }

    nonisolated static func quadLength(_ q: BermFaceQuad) -> Double {
        let a = SIMD2(Double(q.footB.x - q.footA.x), Double(q.footB.y - q.footA.y))
        return simd_length(a)
    }

    /// `s` along and `u` across the face for `p`, with the face's width and
    /// the length along the track at that `u`, in points. Nil outside the
    /// quad grown by `margin` (in s and u).
    nonisolated static func faceCoordinates(of p: CGPoint, in q: BermFaceQuad, margin: Double) -> (s: Double, u: Double, faceWidth: Double, alongLength: Double)? {
        func v(_ a: CGPoint) -> SIMD2<Double> { SIMD2(Double(a.x), Double(a.y)) }
        let fa = v(q.footA), fb = v(q.footB), ra = v(q.railA), rb = v(q.railB)
        let b = fb - fa, c = ra - fa, d = rb - ra - fb + fa
        let e = v(p) - fa
        func cross(_ m: SIMD2<Double>, _ n: SIMD2<Double>) -> Double { m.x * n.y - m.y * n.x }
        let k2 = cross(b, d)
        let k1 = cross(b, c) - cross(e, d)
        let k0 = -cross(e, c)
        var roots = SIMD2<Double>(repeating: .nan)
        if abs(k2) < 1e-9 {
            if abs(k1) > 1e-12 { roots.x = -k0 / k1 }
        } else {
            let disc = k1 * k1 - 4 * k2 * k0
            guard disc >= 0 else { return nil }
            let r = disc.squareRoot()
            roots.x = (-k1 + r) / (2 * k2)
            roots.y = (-k1 - r) / (2 * k2)
        }
        for index in 0 ..< 2 {
            let s = roots[index]
            guard s >= -margin && s <= 1 + margin else { continue }
            let denom = c + s * d
            let u: Double
            if abs(denom.x) > abs(denom.y), abs(denom.x) > 1e-12 {
                u = (e.x - s * b.x) / denom.x
            } else if abs(denom.y) > 1e-12 {
                u = (e.y - s * b.y) / denom.y
            } else {
                continue
            }
            guard u >= -margin, u <= 1 + margin else { continue }
            let faceWidth = simd_length(denom)
            let alongLength = simd_length(b + u * d)
            return (s, u, faceWidth, alongLength)
        }
        return nil
    }
}
