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
        addForkBypasses()
        addWarpPockets()
        addStartLine()
        addSprintZones()
        buildShips()
        isBuilt = true
        buildDeformation = nil
    }

    /// Forks are not chunked into the main loop: draw their complete road and
    /// rails as one connected overlay so both split and join visibly meet the
    /// road the ships leave and re-enter.
    private func addForkBypasses() {
        for fork in track.forks where fork.samples.count > 1 {
            let road = SKShapeNode()
            let roadPath = CGMutablePath()
            let left = fork.samples.map { point($0.point + $0.normal * fork.halfWidth) }
            let right = fork.samples.reversed().map { point($0.point - $0.normal * fork.halfWidth) }
            roadPath.addLines(between: left + right)
            roadPath.closeSubpath()
            road.path = roadPath
            road.fillColor = Self.tarmac
            road.strokeColor = .clear
            road.zPosition = 0.1
            trackLayer.addChild(road)

            let rails = SKShapeNode()
            let railPath = CGMutablePath()
            for edge in [1.0, -1.0] {
                railPath.move(to: point(fork.samples[0].point + fork.samples[0].normal * (fork.halfWidth * edge)))
                for sample in fork.samples.dropFirst() {
                    railPath.addLine(to: point(sample.point + sample.normal * (fork.halfWidth * edge)))
                }
            }
            rails.path = railPath
            rails.strokeColor = Self.railColor.withAlphaComponent(0.95)
            rails.lineWidth = stroke(0.018, atLeast: 1.5)
            rails.lineCap = .round
            rails.lineJoin = .round
            rails.zPosition = 1.8
            trackLayer.addChild(rails)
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
        for fork in geometry.forks {
            for sample in fork.samples {
                let reach = fork.halfWidth + configuration.bendCap
                for edge in [sample.point + sample.normal * reach, sample.point - sample.normal * reach] {
                    low = simd_min(low, edge)
                    high = simd_max(high, edge)
                }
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
    nonisolated static func kickers(on track: TrackGeometry) -> (bumps: [[Bool]], teeth: [[Bool]], jumps: [[Bool]]) {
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
}
