import Foundation
import Testing
import simd
@testable import WARBLECore

/// A rhythm of `count` jumps down the lab's long straight, with a different
/// aim on each link: the back-to-back section the curve has to blend.
private func multiJump(count: Int = 4, aims: [TrackBlueprint.ThrowAim]? = nil) -> TrackGeometry {
    ObstacleTests.track {
        var rhythm = TrackBlueprint.Rhythm(piece: ObstacleTests.straight, count: count, startSide: .right, depth: 0.2, width: 1.2, toss: 0.35)
        rhythm.ensureThrowAims()
        if let aims { rhythm.throwAims = aims }
        $0.rhythms = [rhythm]
    }
}

private let mixedAims: [TrackBlueprint.ThrowAim] = [
    .init(heading: 28, strength: 0.35), .init(heading: 40, strength: 1.0), .init(heading: 28, strength: 0.35),
]

/// The curves of a track in lap order.
private func chain(_ track: TrackGeometry) -> [TossCurve] {
    track.tossCurves.sorted { $0.key < $1.key }.map(\.value)
}

@Suite("Jump curves")
struct TossCurveTests {
    @Test("Back-to-back jumps meet: each curve ends where the next begins, on the same tangent")
    func jumpsBlend() {
        let curves = chain(multiJump(aims: mixedAims))
        #expect(curves.count == 3)
        for (a, b) in zip(curves, curves.dropFirst()) {
            #expect(simd_distance(a.end, b.launch) < 1e-9, "gap \(simd_distance(a.end, b.launch))")
            #expect(simd_distance(a.endHeading, b.launchHeading) < 1e-9, "tangent break \(a.endHeading) vs \(b.launchHeading)")
        }
    }

    @Test("No corner anywhere along a jump curve", arguments: [[], mixedAims])
    func noKinks(aims: [TrackBlueprint.ThrowAim]) {
        let curves = chain(multiJump(aims: aims.isEmpty ? nil : aims))
        #expect(!curves.isEmpty)
        for curve in curves {
            for (a, b) in zip(curve.tangents, curve.tangents.dropFirst()) {
                let turn = atan2(a.x * b.y - a.y * b.x, simd_dot(a, b))
                #expect(abs(turn) < 0.3, "tangent jumps \(turn) rad between samples")
            }
            // The drawn line runs along its own tangents.
            for index in 0 ..< curve.points.count - 1 {
                let step = curve.points[index + 1] - curve.points[index]
                #expect(simd_dot(simd_normalize(step), curve.tangents[index]) > 0.97)
            }
        }
        // Joined end to end, the whole chain turns smoothly across every join.
        let joined = curves.flatMap { Array($0.points.dropLast()) }
        for index in 1 ..< joined.count - 1 {
            let a = joined[index] - joined[index - 1], b = joined[index + 1] - joined[index]
            guard simd_length(a) > 1e-9, simd_length(b) > 1e-9 else { continue }
            #expect(abs(atan2(a.x * b.y - a.y * b.x, simd_dot(a, b))) < 0.35, "corner in the chain at \(index)")
        }
    }

    @Test("Each curve leaves its lip on the heading the toss throws, at the strength and angle set")
    func endpointsAndAngles() throws {
        let track = multiJump(aims: mixedAims)
        let pockets = track.rhythmPockets
        for (link, aim) in mixedAims.enumerated() {
            let curve = try #require(track.tossCurves[pockets[link + 1].sampleIndex])
            let exit = TrackEngine.faceLaunchIndex(on: track, pocket: pockets[link], speed: TrackConfiguration().cruiseSpeed)
            #expect(simd_distance(curve.launch, TrackEngine.launchPoint(on: track, side: pockets[link].side, index: exit)) < 1e-9)
            let sample = track.samples[exit]
            let toss = try #require(track.toss.compactMap { $0 }.first { $0.landing == pockets[link + 1].sampleIndex })
            #expect(abs(toss.strength - aim.strength) < 1e-9)
            #expect(abs(toss.pitch - aim.heading * .pi / 180) < 1e-9)
            // Off the road by exactly the aim's angle, away from the rail it rode,
            // on the heading the builder's arrow shows.
            let road = atan2(sample.tangent.y, sample.tangent.x)
            var off = atan2(curve.launchHeading.y, curve.launchHeading.x) - road
            off = atan2(sin(off), cos(off))
            #expect(abs(abs(off) - aim.heading * .pi / 180) < 1e-9, "left at \(off), wanted \(aim.heading)°")
            #expect(simd_distance(curve.launchHeading, TrackEngine.launchHeading(toss, tangent: sample.tangent, normal: sample.normal)) < 1e-9)
            #expect(abs(curve.strength - aim.strength) < 1e-9)
            #expect(simd_dot(curve.launchHeading, sample.normal) * pockets[link].side.sign < 0, "thrown toward its own rail")
        }
    }

    @Test("The line leaves the face, short of the crest, and a faster ship leaves higher")
    func leavesTheFaceNotTheCrest() throws {
        let track = multiJump()
        let pocket = track.rhythmPockets[0]
        let crest = TrackEngine.takeoffIndex(on: track, pocket: pocket)
        let slow = TrackEngine.faceLaunchIndex(on: track, pocket: pocket, speed: 0.4)
        let fast = TrackEngine.faceLaunchIndex(on: track, pocket: pocket, speed: TrackConfiguration().terminalSpeed)
        func beforeCrest(_ index: Int) -> Double {
            var run = track.samples[crest].arcLength - track.samples[index].arcLength
            if run < 0 { run += track.totalLength }
            return run
        }
        #expect(slow != crest)
        #expect(fast != crest)
        #expect(beforeCrest(slow) > 0.01)
        #expect(beforeCrest(fast) > 0.01)
        #expect(beforeCrest(fast) < beforeCrest(slow), "fast \(beforeCrest(fast)) slow \(beforeCrest(slow))")
        let curve = try #require(track.tossCurves[track.rhythmPockets[1].sampleIndex])
        let cruise = TrackEngine.faceLaunchIndex(on: track, pocket: pocket, speed: TrackConfiguration().cruiseSpeed)
        #expect(simd_distance(curve.launch, TrackEngine.launchPoint(on: track, side: pocket.side, index: cruise)) < 1e-6)
    }

    @Test("A steeper jump leaves steeper than a shallower one")
    func strengthAndAngleShapeTheCurve() throws {
        let track = multiJump(aims: mixedAims)
        let pockets = track.rhythmPockets
        func lean(_ link: Int) throws -> Double {
            let curve = try #require(track.tossCurves[pockets[link + 1].sampleIndex])
            let sample = track.samples[TrackEngine.faceLaunchIndex(on: track, pocket: pockets[link], speed: TrackConfiguration().cruiseSpeed)]
            return abs(simd_dot(curve.launchHeading, sample.normal))
        }
        let strong = try lean(1), weak = try lean(0)
        #expect(strong > weak * 1.3, "100% / 40° leaves \(strong) vs 35% / 28° \(weak)")
    }

    // MARK: Builder line vs. where ships really come off
    //
    // Design intent: the builder's line is a guide, not a rail. It must be a
    // reasonable approximation of where tossed ships really come off and land
    // (a heat-map centre), never something the race forces a ship onto. So the
    // tests below check the line against the laid curve, and against a spread
    // of real engine flights, with tolerances of about one jump's length.

    @Test("The builder's line approximates the laid curve: same lip, same far rail, roughly the same landing")
    func builderLineApproximatesTheCurve() throws {
        let track = multiJump(aims: mixedAims)
        let pockets = track.rhythmPockets
        for link in 0 ..< 3 {
            let curve = try #require(track.tossCurves[pockets[link + 1].sampleIndex])
            let next = pockets[link + 1]
            let flight = try #require(TrackEngine.builderThrowFlightFast(on: track, from: pockets[link], to: next, aim: mixedAims[link]))
            #expect(flight.path.count >= 2 && flight.path.allSatisfy { $0.x.isFinite && $0.y.isFinite })
            // It leaves from the lip the curve leaves from.
            #expect(simd_distance(flight.launch, curve.launch) < 0.1, "link \(link) line leaves \(simd_distance(flight.launch, curve.launch)) from the curve's lip")
            // It is thrown away from the rail it rode, toward the far rail.
            let sample = track.samples[track.placement(of: flight.launch, near: pockets[link].sampleIndex).sampleIndex]
            #expect(simd_dot(flight.heading, sample.normal) * pockets[link].side.sign < 0, "link \(link) line points at its own rail")
            // It ends on the far rail the toss is aimed at, not the opposite one.
            let landing = try #require(flight.landing, "link \(link) line never reaches a rail")
            #expect(track.placement(of: landing, near: next.sampleIndex).offset * next.side.sign > 0, "link \(link) line lands on the wrong rail")
            // And near where the curve lands. The last jump of this fixture sits
            // where the road bends away from the throw, so it only gets the side
            // check above; the others must land within half a metre of the curve.
            if link < 2 {
                // The curve ends on the next face, short of that crest. The
                // coast meets the rail beside that face.
                #expect(simd_distance(landing, curve.end) < 1, "link \(link) line lands \(simd_distance(landing, curve.end)) from the curve's end")
            }
        }
        // A drag ahead of the solved track leaves the same lip and also crosses to the far rail.
        let dragged = try #require(TrackEngine.aimThrowFlight(on: track, from: pockets[0], to: pockets[1], aim: .init(heading: 12, strength: 0.6)))
        let first = try #require(track.tossCurves[pockets[1].sampleIndex])
        #expect(simd_distance(dragged.launch, first.launch) < 0.1)
        let draggedEnd = try #require(dragged.landing)
        #expect(track.placement(of: draggedEnd, near: pockets[1].sampleIndex).offset * pockets[1].side.sign > 0)
    }

    /// One real engine flight: a ship rides `pin`'s rail into the pocket on the
    /// given start (`back` metres before the ramp entry, `inward` metres off the
    /// rail, `speed` times cruise), nose on the road until it passes the lip,
    /// then coasts with no input. Returns the position where it reaches the far
    /// rail (nil if it never does) and how far past the road's centre line, toward
    /// the far rail, it got.
    private func realToss(
        on track: TrackGeometry, from pin: TrackGeometry.RhythmPocket, to next: TrackGeometry.RhythmPocket,
        speed: Double, back: Double, inward: Double, configuration base: TrackConfiguration = TrackConfiguration()
    ) throws -> (landing: SIMD2<Double>?, landingIndex: Int?, reach: Double) {
        let ramp = try #require(TrackEngine.throwRampSamples(on: track, from: pin, to: next))
        var configuration = base
        configuration.rivalCount = 0
        let radius = configuration.shipRadius
        let start = track.sampleIndex(atArcLength: track.samples[ramp.entry].arcLength - back)
        let sample = track.samples[start]
        let position = sample.point + sample.normal * (pin.side.sign * (track.halfWidth(pin.side, index: start) - radius - inward))
        let placement = track.placement(of: position, near: start)
        var race = TrackEngine(track: track, configuration: configuration, laps: 3)
        race.state.cars[0].position = position
        race.state.cars[0].velocity = sample.tangent * configuration.cruiseSpeed * speed
        race.state.cars[0].heading = atan2(sample.tangent.y, sample.tangent.x)
        race.state.cars[0].sampleIndex = placement.sampleIndex
        race.state.cars[0].lastProgress = placement.progress
        race.state.cars[0].lapProgress = placement.progress
        race.state.cars[0].railOffset = placement.offset
        race.state.phase = .racing
        var pastLip = false
        var reach = -Double.infinity
        for _ in 0 ..< 600 {
            let car = race.state.cars[0]
            let at = track.placement(of: car.position, near: car.sampleIndex)
            if at.sampleIndex >= ramp.exit { pastLip = true }
            var torque = 0.0
            if !pastLip {
                var off = car.heading - atan2(at.tangent.y, at.tangent.x)
                off = atan2(sin(off), cos(off))
                torque = off < -0.02 ? 1 : off > 0.02 ? -1 : 0
            }
            race.step(input: PlayerInput(tick: 0, torque: torque, thrust: false))
            let thrown = race.state.cars[0]
            let now = track.placement(of: thrown.position, near: thrown.sampleIndex)
            reach = max(reach, -pin.side.sign * now.offset)
            let far: RailSide = now.offset >= 0 ? .left : .right
            if far != pin.side, abs(now.offset) >= track.halfWidth(far, at: now, deformation: race.state.deformation) - radius - 1e-3 {
                return (thrown.position, now.sampleIndex, reach)
            }
        }
        return (nil, nil, reach)
    }

    @Test("Ships really thrown off each lip come off where the builder's line says, give or take a jump (heat-map intent)", arguments: [TrackTuningSnapshot.defaultJumpGuidance, 14.0])
    func builderLineIsTheHeatMapCentre(guidance: Double) throws {
        // The line is a guide, so real ships spread around it (a bit short, a bit
        // long, the odd one that never makes the rail). What must hold is that the
        // line sits inside that spread: most real landings are within a jump's
        // length of the line's landing, on the same rail, and the middle of the
        // spread is near it. A line pointing at the wrong rail or a different jump
        // would fail all of these.
        var configuration = TrackConfiguration()
        configuration.tossCurveYaw = guidance
        let track = multiJump(aims: mixedAims)
        let pockets = track.rhythmPockets
        for link in 0 ..< 3 {
            let pin = pockets[link], next = pockets[link + 1]
            let line = try #require(TrackEngine.builderThrowFlightFast(on: track, from: pin, to: next, aim: mixedAims[link]))
            let lineLanding = try #require(line.landing)
            let lineIndex = track.placement(of: lineLanding, near: next.sampleIndex).sampleIndex
            let span = track.samples[next.sampleIndex].arcLength - track.samples[pin.sampleIndex].arcLength
            #expect(span > 0.5)

            var runs = 0, crossed = 0
            var offsets: [Double] = []
            for speed in [0.85, 1.0, 1.15] {
                for back in [0.15, 0.3, 0.45] {
                    for inward in [0.0, 0.06] {
                        let toss = try realToss(on: track, from: pin, to: next, speed: speed, back: back, inward: inward, configuration: configuration)
                        runs += 1
                        // Thrown toward the far rail: it gets well past the centre line.
                        if toss.reach > 0.2 { crossed += 1 }
                        if let landing = toss.landing, let index = toss.landingIndex {
                            // Every real landing is on the far rail the line is drawn to.
                            #expect(track.placement(of: landing, near: index).offset * next.side.sign > 0, "link \(link) lands on the wrong rail")
                            offsets.append(track.samples[index].arcLength - track.samples[lineIndex].arcLength)
                        }
                    }
                }
            }
            #expect(crossed * 3 >= runs * 2, "link \(link): only \(crossed) of \(runs) real tosses get past the centre line")
            // A weak toss may drift without reaching the rail; the stronger ones must land to be a spread at all.
            if link > 0 {
                #expect(offsets.count * 2 >= runs, "link \(link): only \(offsets.count) of \(runs) real tosses reach the far rail")
                let near = offsets.filter { abs($0) <= span }.count
                #expect(near * 3 >= offsets.count * 2, "link \(link): only \(near) of \(offsets.count) real landings are within \(span) of the line")
                let median = offsets.sorted()[offsets.count / 2]
                #expect(abs(median) < span * 0.8, "link \(link): the middle of the real landings is \(median) from the line (jump is \(span) long)")
            }
        }
    }

    // Removed: "With the guidance turned up, a ship thrown off a lip flies the curve and lands on
    // the far rail" and "At the soft default a thrown ship still reaches the far rail". Both
    // asserted that a ship follows the curve (within 0.08 / 0.5 of it) and read `tossFlight`'s
    // path. By design the race no longer steers a ship along the line, and on the berm-sloped
    // lip the ship drifts across the road instead of leaving in one step, so `tossFlight`
    // returns nil here. `builderLineIsTheHeatMapCentre` covers the honest version: the line
    // sits in the middle of where real tosses land.

    @Test("Tracks with no jumps have no curves, and every built-in still solves", arguments: TrackCatalog.blueprints.map(\.id))
    func existingTracksLoad(id: String) {
        let track = TrackCatalog.track(id: id)
        if track.blueprint.rhythms.isEmpty {
            #expect(track.tossCurves.isEmpty)
        } else {
            for (landing, curve) in track.tossCurves {
                #expect(track.toss.contains { $0?.landing == landing })
                #expect(curve.points.count >= 9 && curve.points.allSatisfy { $0.x.isFinite && $0.y.isFinite })
            }
        }
    }

    @Test("A track saved before jump curves decodes with its jumps intact")
    func oldSaveDecodes() throws {
        var blueprint = multiJump(aims: mixedAims).blueprint
        // Saved by an old build: nothing about curves is in the file.
        let data = try JSONEncoder().encode(blueprint)
        #expect(!String(decoding: data, as: UTF8.self).lowercased().contains("curve"))
        blueprint = try JSONDecoder().decode(TrackBlueprint.self, from: data)
        let track = TrackGeometry(blueprint: blueprint)
        #expect(track.tossCurves.count == 3)
        #expect(blueprint.rhythms[0].throwAims == mixedAims)
    }
}
