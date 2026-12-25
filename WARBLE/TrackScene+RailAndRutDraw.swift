import WARBLECore
import SpriteKit
import UIKit
import simd

extension TrackScene {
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
        chunk.sidewall.fillColor = SKColor(red: 0.035, green: 0.10, blue: 0.19, alpha: 1)
        chunk.footing.strokeColor = Self.slopeColor.withAlphaComponent(0.8)
        chunk.footing.lineWidth = stroke(0.012, atLeast: 0.85)
        chunk.facets.strokeColor = Self.slopeColor.withAlphaComponent(0.36)
        chunk.facets.lineWidth = stroke(0.008, atLeast: 0.6)
        chunk.reliefShade.fillColor = .black.withAlphaComponent(0.28)
        chunk.reliefLight.fillColor = .white.withAlphaComponent(0.12)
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

        chunk.centerBermGlow.strokeColor = SKColor(white: 0.02, alpha: 0.72)
        chunk.centerBermGlow.lineWidth = stroke(0.042 * Self.weight(.inside), atLeast: 3.6 * Self.weight(.inside))
        chunk.centerBermGlow.lineCap = .round
        chunk.centerBermGlow.zPosition = 1.5

        chunk.centerBerm.strokeColor = Self.centerBermColor
        chunk.centerBerm.lineWidth = stroke(0.024 * Self.weight(.inside), atLeast: 2.2 * Self.weight(.inside))
        chunk.centerBerm.lineCap = .round
        chunk.centerBerm.zPosition = 1.6

        // Raised grind spine: pink cross-section, not cyan inside berm or jump mint.
        chunk.centreSpineMound.fillColor = Self.bermBankColor.withAlphaComponent(0.14)
        chunk.centreSpineMound.strokeColor = FeatureInk.lifted(Self.bermBankColor, by: 0.2).withAlphaComponent(0.22)
        chunk.centreSpineMound.lineWidth = stroke(0.006, atLeast: 0.6)
        chunk.centreSpineMound.zPosition = 1.43
        chunk.centreSpineContours.strokeColor = FeatureInk.lifted(Self.bermBankColor, by: 0.45).withAlphaComponent(0.38)
        chunk.centreSpineContours.lineWidth = stroke(0.007, atLeast: 0.75)
        chunk.centreSpineContours.lineCap = .round
        chunk.centreSpineContours.zPosition = 1.52
        chunk.centreSpineCrest.strokeColor = SKColor(white: 0.97, alpha: 0.92)
        chunk.centreSpineCrest.lineWidth = stroke(0.018 * Self.weight(.berm), atLeast: 2.1 * Self.weight(.berm))
        chunk.centreSpineCrest.lineCap = .round
        chunk.centreSpineCrest.zPosition = 1.64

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
        chunk.bermContours.strokeColor = FeatureInk.lifted(Self.bermBankColor, by: 0.35).withAlphaComponent(0.36)
        chunk.bermContours.lineWidth = stroke(0.0075, atLeast: 0.85)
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

        let spineMoundPath = CGMutablePath()
        let spineContourPath = CGMutablePath()
        let spineCrestPath = CGMutablePath()
        let spineIndices = (start ..< end).filter { track.spineFace[wrap($0)] > 0.03 }
        for stretch in Self.runs(of: spineIndices) {
            func crestPoint(_ index: Int) -> CGPoint {
                let i = wrap(index)
                let sample = track.samples[i]
                let across = track.spineOffset[i]
                return point(sample.point + sample.normal * across)
            }
            func moundEdge(_ index: Int, sign: Double, share: Double = 1) -> CGPoint {
                let i = wrap(index)
                let sample = track.samples[i]
                let across = track.spineOffset[i]
                let along = sample.tangent
                let lateral = SIMD2(-along.y, along.x)
                let half = max(track.spineReach[i], track.spineGrind[i]) * share
                return point(sample.point + sample.normal * across + lateral * (sign * half))
            }
            spineCrestPath.addLines(between: stretch.map(crestPoint))
            spineMoundPath.addLines(between: stretch.map { moundEdge($0, sign: 1) } + stretch.reversed().map { moundEdge($0, sign: -1) })
            spineMoundPath.closeSubpath()
            for share in [0.38, 0.62, 0.86] {
                spineContourPath.addLines(between: stretch.map { moundEdge($0, sign: 1, share: share) })
                spineContourPath.addLines(between: stretch.map { moundEdge($0, sign: -1, share: share) })
            }
        }
        chunk.centreSpineMound.path = spineMoundPath
        chunk.centreSpineContours.path = spineContourPath
        chunk.centreSpineCrest.path = spineCrestPath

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
        // Keep the road contact plane fixed for gameplay. Extrude the
        // visible edge down to its footing, in screen space on either layout.
        let wall = CGMutablePath(), foot = CGMutablePath(), ribs = CGMutablePath()
        let shade = CGMutablePath(), light = CGMutablePath()
        let rotation = worldLayer.zRotation
        let down = CGPoint(x: -sin(rotation), y: -cos(rotation))
        func depth(_ i: Int, _ side: RailSide) -> CGFloat {
            let surface = roadRelief[wrap(i)]
            return CGFloat(side == .left ? surface.left : surface.right) * pointsPerUnit
        }
        func lowered(_ p: CGPoint, _ h: CGFloat) -> CGPoint {
            CGPoint(x: p.x + h * down.x, y: p.y + h * down.y)
        }
        for i in start ..< end {
            let next = wrap(i + 1)
            let surface = roadRelief[i]
            let normal = track.samples[i].normal
            let facing = CGFloat(normal.x) * down.x + CGFloat(normal.y) * down.y
            for side in RailSide.allCases {
                let a = depth(i, side), b = depth(next, side)
                guard max(a, b) > 0.2 else { continue }
                let p = rail(side, i), q = rail(side, next)
                let r = lowered(p, a), s = lowered(q, b)
                if facing * CGFloat(side.sign) > 0 {
                    wall.addLines(between: [p, q, s, r])
                    wall.closeSubpath()
                    foot.move(to: r)
                    foot.addLine(to: s)
                    if i.isMultiple(of: 5) {
                        ribs.move(to: p)
                        ribs.addLine(to: r)
                    }
                }
                // The higher edge catches light even when its wall faces away.
                let difference = surface.left - surface.right
                if abs(difference) > 0.005 {
                    let strip = difference * side.sign > 0 ? light : shade
                    let other: RailSide = side == .left ? .right : .left
                    func inner(_ j: Int, _ p: CGPoint) -> CGPoint {
                        let edge = rail(other, j)
                        let width = min(0.38, abs(depth(j, side) - depth(j, other)) / pointsPerUnit)
                        return CGPoint(x: p.x + (edge.x - p.x) * width, y: p.y + (edge.y - p.y) * width)
                    }
                    strip.addLines(between: [p, q, inner(next, q), inner(i, p)])
                    strip.closeSubpath()
                }
            }
        }
        chunk.sidewall.path = wall
        chunk.footing.path = foot
        chunk.facets.path = ribs
        chunk.reliefShade.path = shade
        chunk.reliefLight.path = light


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
}
