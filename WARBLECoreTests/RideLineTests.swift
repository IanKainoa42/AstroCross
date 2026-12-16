import Foundation
import Testing
import simd
@testable import WARBLECore

/// The pilot-drawn ride line: the opened rail, the cut, and the pull as flown.
@Suite("Ride line")
struct RideLineTests {
    static let straight = RailFeelTests.straight

    /// The lab's long straight, and a line swinging out to `reach` of the
    /// half width on each side in turn.
    static func blueprint(line: Bool, pull: Double = 0.5, cut: Bool = true, reach: Double = 1.3) -> TrackBlueprint {
        var blueprint = RailFeelTests.lab().blueprint
        blueprint.rhythms = []
        guard line else { return blueprint }
        let swing: [(Double, Double)] = [
            (0.02, 0), (0.08, 0.2), (0.167, reach), (0.26, 0.2), (0.333, -0.3),
            (0.5, -reach), (0.6, -0.2), (0.667, 0.3), (0.833, reach), (0.93, 0.2), (0.98, 0),
        ]
        blueprint.rideLines = [.init(
            points: swing.map { .init(at: .init(piece: straight, along: $0.0), across: $0.1) },
            pull: pull, cut: cut
        )]
        return blueprint
    }

    @Test("Old blueprints decode and encode without a ride line, byte for byte")
    func codecKeepsOldTracks() throws {
        let plain = Self.blueprint(line: false)
        let data = try JSONEncoder().encode(plain)
        #expect(!String(decoding: data, as: UTF8.self).contains("rideLine"))
        let lined = Self.blueprint(line: true)
        let back = try JSONDecoder().decode(TrackBlueprint.self, from: JSONEncoder().encode(lined))
        #expect(back.rideLines == lined.rideLines)
        // Saved with one line under the old `rideLine` key: a list of one.
        var old = try JSONSerialization.jsonObject(with: JSONEncoder().encode(lined)) as! [String: Any]
        old["rideLine"] = (old.removeValue(forKey: "rideLines") as! [Any])[0]
        let legacy = try JSONDecoder().decode(TrackBlueprint.self, from: JSONSerialization.data(withJSONObject: old))
        #expect(legacy.rideLines == lined.rideLines)
        let track = TrackGeometry(blueprint: plain)
        #expect(!track.hasRideLine)
        #expect(track.uncutLeft == track.leftWidth && track.uncutRight == track.rightWidth)
    }

    @Test("The cut keeps a corridor round the line and leaves the line's own side alone at a pocket")
    func cutKeepsTheCorridor() {
        let track = TrackGeometry(blueprint: Self.blueprint(line: true))
        let span = track.pieceSpans[Self.straight]
        var cutSome = false
        for index in track.samples.indices where span.contains(track.samples[index].arcLength) && track.rideStrengths[0][index] > 0.99 {
            let offset = track.rideOffsets[0][index]
            #expect(track.leftWidth[index] >= min(track.uncutLeft[index], offset + TrackGeometry.rideCorridor) - 1e-9)
            #expect(track.rightWidth[index] >= min(track.uncutRight[index], -offset + TrackGeometry.rideCorridor) - 1e-9)
            if track.leftWidth[index] < track.uncutLeft[index] - 0.05 || track.rightWidth[index] < track.uncutRight[index] - 0.05 { cutSome = true }
        }
        #expect(cutSome)
        let uncut = TrackGeometry(blueprint: Self.blueprint(line: true, cut: false, reach: 0.85))
        #expect(uncut.leftWidth == uncut.uncutLeft && uncut.rightWidth == uncut.uncutRight)
    }

    @Test("A stroke drawn past a rail opens that rail out to it, and only there")
    func opensPastTheRail() {
        var blueprint = Self.blueprint(line: true, reach: 1.6)
        blueprint.rideLines = [TrackBlueprint.RideLine(points: blueprint.rideLines[0].points)]
        let track = TrackGeometry(blueprint: blueprint)
        let span = track.pieceSpans[Self.straight]
        let peak = track.sampleIndex(atArcLength: span.lowerBound + 0.5 * (span.upperBound - span.lowerBound))
        #expect(track.rightWidth[peak] >= -track.rideOffsets[0][peak] + TrackGeometry.rideRoom - 1e-6,
                "rail \(track.rightWidth[peak]) short of the line at \(-track.rideOffsets[0][peak])")
        #expect(track.rightWidth[peak] > track.uncutRight[peak] + 0.1)
        let far = track.sampleIndex(atArcLength: span.upperBound + 2)
        #expect(track.leftWidth[far] == track.uncutLeft[far] && track.rightWidth[far] == track.uncutRight[far])
        // Eased like the track: the opened rail has no step and no corner.
        var bend = 0.0
        for index in track.samples.indices.dropFirst().dropLast() {
            let ds = track.segmentLength[index]
            guard ds > 1e-6 else { continue }
            let second = (track.rightWidth[index + 1] - 2 * track.rightWidth[index] + track.rightWidth[index - 1]) / (ds * ds)
            bend = max(bend, abs(second))
        }
        #expect(bend < 40, "opened rail bends \(bend)")
    }

    @Test func landingBlendOnRideCuts() throws {
        var blueprint = Self.blueprint(line: true, reach: 1.6)
        blueprint.rideLines = [TrackBlueprint.RideLine(points: blueprint.rideLines[0].points)]
        blueprint.setRideLanding(1, at: 1, count: 3)
        let saved = try JSONDecoder().decode(TrackBlueprint.self, from: JSONEncoder().encode(blueprint))
        let track = TrackGeometry(blueprint: saved)
        #expect(track.rideCutouts.map { track.jumpZone($0.side, at: $0.start).lean } == [0, 1, 0])
        #expect(TrackEngine.rideTossFlights(on: track).count == 3)
    }

    @Test("Every cutout is a jump: thrown off its way out toward the next cutout")
    func cutoutsAreJumps() {
        var blueprint = Self.blueprint(line: true, reach: 1.6)
        blueprint.rideLines = [TrackBlueprint.RideLine(points: blueprint.rideLines[0].points)]
        let track = TrackGeometry(blueprint: blueprint)
        let span = track.pieceSpans[Self.straight]
        let thrown = track.samples.indices.compactMap { index in track.toss[index].map { (index, $0) } }
            .filter { span.contains(track.samples[$0.0].arcLength) }
        let sides = thrown.reduce(into: [RailSide]()) { sides, toss in if sides.last != toss.1.side { sides.append(toss.1.side) } }
        #expect(sides == [.left, .right, .left], "\(sides)")
        for (index, toss) in thrown {
            #expect(toss.strength > 0.35 && toss.pitch > 0.05, "toss at \(index): \(toss)")
            #expect(toss.landingSide != toss.side)
        }
        // A ship flying the drawn line rides each cutout's rail and leaves it thrown.
        var race = ObstacleTests.flying(track, along: 0.01, offset: 0, speed: 1.0)
        var thrownCount = 0
        var wasOnToss = false
        for _ in 0 ..< 1500 {
            let car = race.state.player
            guard track.samples[car.sampleIndex].arcLength < span.upperBound - 0.05 else { break }
            let ahead = (car.sampleIndex + 6) % track.samples.count
            let target = track.samples[ahead].point + track.samples[ahead].normal * track.rideOffsets[0][ahead]
            let want = atan2(target.y - car.position.y, target.x - car.position.x)
            var off = want - car.heading
            off = atan2(sin(off), cos(off))
            let before = car.velocity
            race.step(input: PlayerInput(tick: race.state.tick, torque: off * 6, thrust: simd_length(car.velocity) < 1.6))
            let after = race.state.player.velocity
            let onToss = track.toss[race.state.player.sampleIndex] != nil
            if onToss, simd_length(after) > simd_length(before) * 1.02 { thrownCount += 1; wasOnToss = true }
            if !onToss, wasOnToss { wasOnToss = false }
        }
        #expect(thrownCount >= 2, "thrown \(thrownCount) times")
        // The builder's guideline: every cutout has a flown throw to draw.
        #expect(track.rideCutouts.map(\.side) == [.left, .right, .left])
        let flights = TrackEngine.rideTossFlights(on: track)
        #expect(flights.count == 3, "\(flights.count) flights")
        #expect(flights.allSatisfy { $0.path.count > 2 })
    }

    @Test("The inside berm swells Silk: none at the ends, full at the middle, no corner")
    func insideBermIsSilk() {
        let span = 10.0
        #expect(TrackGeometry.centerBermEnvelope(at: 0.5, along: span) == 0)
        #expect(TrackGeometry.centerBermEnvelope(at: 9.5, along: span) == 0)
        #expect(TrackGeometry.centerBermEnvelope(at: 5, along: span) > 0.99)
        var last = 0.0, jump = 0.0
        for step in 0 ... 1000 {
            let value = TrackGeometry.centerBermEnvelope(at: span * Double(step) / 1000, along: span)
            jump = max(jump, abs(value - last))
            last = value
        }
        #expect(jump < 0.02, "steps \(jump)")
    }

    @Test("An anchored line runs a smooth curve through every anchor, and a stroke thins to a few anchors")
    func anchorsMakeACurve() throws {
        // A wobbly stroke: a slow swell plus hand shake.
        let stroke = (0 ... 200).map { step -> (at: Double, across: Double) in
            let at = Double(step) * 0.02
            return (at, 0.8 * sin(at * 1.2) + 0.01 * sin(Double(step) * 2.7))
        }
        let kept = TrackGeometry.anchors(of: stroke)
        #expect(kept.first == 0 && kept.last == stroke.count - 1)
        #expect(kept.count >= 3 && kept.count <= 14, "\(kept.count) anchors")
        let curve = TrackGeometry.curved(kept.map { stroke[$0] })
        for anchor in kept.map({ stroke[$0] }) {
            let nearest = try #require(curve.min { abs($0.at - anchor.at) < abs($1.at - anchor.at) })
            #expect(abs(nearest.across - anchor.across) < 0.03)
        }
        var worst = 0.0
        for point in stroke {
            let nearest = try #require(curve.min { abs($0.at - point.at) < abs($1.at - point.at) })
            worst = max(worst, abs(nearest.across - point.across))
        }
        #expect(worst < 0.1, "curve strays \(worst) from the stroke")
        // No corners: the slope never jumps between resampled steps.
        var kink = 0.0
        for index in 1 ..< curve.count - 1 {
            let a = (curve[index].across - curve[index - 1].across) / (curve[index].at - curve[index - 1].at)
            let b = (curve[index + 1].across - curve[index].across) / (curve[index + 1].at - curve[index].at)
            kink = max(kink, abs(b - a))
        }
        #expect(kink < 0.1, "kink \(kink)")
        // On a track: an anchored line past a rail still opens it and throws.
        var blueprint = Self.blueprint(line: true, reach: 1.6)
        let points = blueprint.rideLines[0].points
        blueprint.rideLines = [TrackBlueprint.RideLine(points: points, curve: true)]
        let track = TrackGeometry(blueprint: blueprint)
        #expect(track.rideCutouts.map(\.side) == [.left, .right, .left])
        let back = try JSONDecoder().decode(TrackBlueprint.self, from: JSONEncoder().encode(blueprint))
        #expect(back.rideLines.first?.curve == true)
    }

    @Test("Handles shape the curve: auto arms match, a longer arm swings it wider, it still passes every anchor")
    func handlesShapeTheCurve() throws {
        let anchors: [(at: Double, across: Double)] = [(0, 0), (1, 1), (2, 0)]
        let plain = TrackGeometry.curved(anchors)
        let auto = TrackGeometry.curved(anchors, handles: TrackGeometry.autoHandles(anchors))
        #expect(zip(plain, auto).allSatisfy { abs($0.across - $1.across) < 1e-9 })
        // Flat arms at the peak, short then long: the long one holds the
        // line up near 1 for longer either side of it.
        func at(_ curve: [(at: Double, across: Double)], _ x: Double) throws -> Double {
            try #require(curve.min { abs($0.at - x) < abs($1.at - x) }).across
        }
        var short = TrackGeometry.autoHandles(anchors)
        short[1] = .init(along: 0.1, across: 0, back: 0.1)
        var long = short
        long[1] = .init(along: 0.85, across: 0, back: 0.85)
        let tight = TrackGeometry.curved(anchors, handles: short)
        let wide = TrackGeometry.curved(anchors, handles: long)
        #expect(try at(wide, 0.6) > at(tight, 0.6) + 0.1)
        #expect(try at(wide, 1.4) > at(tight, 1.4) + 0.1)
        for curve in [tight, wide] {
            #expect(try abs(at(curve, 1) - 1) < 0.02)
            #expect(zip(curve, curve.dropFirst()).allSatisfy { $1.at > $0.at })
        }
        // An arm far past the next anchor is shortened, never folds back.
        long[1] = .init(along: 9, across: 4, back: 9)
        let folded = TrackGeometry.curved(anchors, handles: long)
        #expect(folded.allSatisfy { $0.across.isFinite })
        // Handles ride the blueprint and lay on a track.
        var blueprint = Self.blueprint(line: true, reach: 1.6)
        let points = blueprint.rideLines[0].points
        let arms = points.map { _ in TrackBlueprint.RideLine.Handle(along: 0.3, across: 0, back: 0.3) }
        blueprint.rideLines = [TrackBlueprint.RideLine(points: points, curve: true, handles: arms)]
        #expect(!TrackGeometry(blueprint: blueprint).rideCutouts.isEmpty)
        let back = try JSONDecoder().decode(TrackBlueprint.self, from: JSONEncoder().encode(blueprint))
        #expect(back.rideLines.first?.handles == arms)
    }

    @Test("A limit keeps the biggest bends first; a broken handle turns a corner and still passes its anchor")
    func fewerAnchorsAndBrokenArms() throws {
        // Two bumps of different heights on a shaky stroke.
        let stroke = (0 ... 300).map { step -> (at: Double, across: Double) in
            let at = Double(step) * 0.02
            let bumps = 1.2 * exp(-pow(at - 2, 2) * 4) + 0.5 * exp(-pow(at - 4.5, 2) * 4)
            return (at, bumps + 0.03 * sin(Double(step) * 2.7))
        }
        let free = TrackGeometry.anchors(of: stroke)
        let three = TrackGeometry.anchors(of: stroke, limit: 3)
        #expect(three.count == 3 && free.count > 3, "\(free.count) free")
        #expect(abs(stroke[three[1]].at - 2) < 0.15, "middle anchor at \(stroke[three[1]].at), not the tall peak")
        #expect(TrackGeometry.anchors(of: stroke, limit: 5).count == 5)
        // A broken handle: both arms climb away from a valley, a corner.
        let anchors: [(at: Double, across: Double)] = [(0, 1), (1, 0), (2, 1)]
        var arms = TrackGeometry.autoHandles(anchors)
        arms[1] = .init(along: 0.4, across: 0.4, back: 0.4, backAcross: 0.4)
        let corner = TrackGeometry.curved(anchors, handles: arms)
        func at(_ x: Double) throws -> Double {
            try #require(corner.min { abs($0.at - x) < abs($1.at - x) }).across
        }
        #expect(try abs(at(1) - 0) < 0.02)
        #expect(try at(0.8) > 0.05 && at(1.2) > 0.05, "both flanks rise off the corner")
        #expect(abs(arms[1].backRise - 0.4) < 1e-9)
        // Linked (backAcross nil) mirrors the forward arm.
        let linked = TrackBlueprint.RideLine.Handle(along: 0.5, across: 0.25, back: 0.2)
        #expect(abs(linked.backRise + 0.1) < 1e-9)
        let line = TrackBlueprint.RideLine(points: [], curve: true, handles: [arms[1], linked])
        let back = try JSONDecoder().decode(TrackBlueprint.RideLine.self, from: JSONEncoder().encode(line))
        #expect(back.handles == [arms[1], linked])
    }

    @Test("A cutout boosts as hard as you are lined up with its aim, and never turns you")
    func cutoutBoostIsEarned() {
        let toss = TrackGeometry.Toss(side: .left, landing: 0, landingSide: .right, strength: 1, pitch: 0.3, ride: true)
        let tangent = SIMD2<Double>(1, 0), normal = SIMD2<Double>(0, 1)
        let aim = tangent * cos(0.3) - normal * sin(0.3)
        func thrown(_ angle: Double) -> SIMD2<Double> {
            let travel = atan2(aim.y, aim.x) + angle
            return TrackEngine.rideThrow(toss, velocity: SIMD2(cos(travel), sin(travel)), tangent: tangent, normal: normal)
        }
        let square = simd_length(thrown(0)), off = simd_length(thrown(0.9)), wrong = simd_length(thrown(2.0))
        #expect(abs(square - (1 + TrackEngine.rideKick)) < 1e-9)
        #expect(off > 1 && off < 1 + TrackEngine.rideKick * 0.45, "\(off)")
        #expect(abs(wrong - 1) < 1e-9)
        // Off line it keeps most of its own line: turned well under half the miss.
        let missed = thrown(0.9)
        let turned = 0.9 - abs(atan2(missed.y, missed.x) - atan2(aim.y, aim.x))
        #expect(turned < 0.3, "\(turned)")
    }

    @Test("By default a line inside the rails leaves the road alone")
    func insideTheRailsChangesNothing() {
        var blueprint = Self.blueprint(line: true, reach: 0.85)
        blueprint.rideLines = [TrackBlueprint.RideLine(points: blueprint.rideLines[0].points)]
        let track = TrackGeometry(blueprint: blueprint)
        #expect(track.leftWidth == track.uncutLeft && track.rightWidth == track.uncutRight)
        #expect(!track.rideOpens(.left, at: track.sampleIndex(atArcLength: track.pieceSpans[Self.straight].lowerBound + 0.5)))
    }

    @Test("A guest predicting its own ship along a ride line matches the host")
    func guestMatchesHostOnTheLine() {
        let track = TrackGeometry(blueprint: Self.blueprint(line: true))
        var host = ObstacleTests.flying(track, along: 0.01, offset: 0.1, speed: 1.0)
        var guest = host.state.cars[0]
        for _ in 0 ..< 400 {
            let input = PlayerInput(tick: host.state.tick, torque: 0, thrust: true)
            host.step(input: input)
            guest = TrackEngine.stepShip(guest, control: input, track: track, configuration: host.configuration,
                                         deformation: host.state.deformation, rutMap: host.state.rutMap, phase: .racing).car
            #expect(simd_distance(guest.position, host.state.cars[0].position) < 1e-6)
        }
    }

    @Test("Two ride lines each open their own cutouts; one alone is unchanged")
    func twoLinesBothCut() {
        var one = Self.blueprint(line: true)
        let first = one.rideLines[0]
        one.rideLines = [TrackBlueprint.RideLine(points: Array(first.points.prefix(5)))]
        var other = Self.blueprint(line: true)
        other.rideLines = [TrackBlueprint.RideLine(points: Array(first.points.suffix(5)))]
        var both = one
        both.rideLines += other.rideLines
        let a = TrackGeometry(blueprint: one), b = TrackGeometry(blueprint: other), ab = TrackGeometry(blueprint: both)
        #expect(!a.rideCutouts.isEmpty && !b.rideCutouts.isEmpty)
        #expect(ab.rideCutouts.count >= a.rideCutouts.count + b.rideCutouts.count - 1)
        #expect(ab.rideStrengths.count == 2)
        #expect(ab.rideStrengths[0] == a.rideStrengths[0] && ab.rideStrengths[1] == b.rideStrengths[0])
        for index in ab.samples.indices {
            #expect(ab.leftWidth[index] >= max(a.leftWidth[index], b.leftWidth[index]) - 1e-9)
            #expect(ab.rightWidth[index] >= max(a.rightWidth[index], b.rightWidth[index]) - 1e-9)
        }
    }
}
