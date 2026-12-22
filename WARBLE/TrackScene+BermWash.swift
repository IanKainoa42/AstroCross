import WARBLECore
import SpriteKit
import UIKit
import simd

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
