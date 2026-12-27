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
            let exit = TrackEngine.guidanceIndex(on: track, pocket: pockets[link])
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

    @Test("A steeper jump leaves steeper than a shallower one")
    func strengthAndAngleShapeTheCurve() throws {
        let track = multiJump(aims: mixedAims)
        let pockets = track.rhythmPockets
        func lean(_ link: Int) throws -> Double {
            let curve = try #require(track.tossCurves[pockets[link + 1].sampleIndex])
            let sample = track.samples[TrackEngine.guidanceIndex(on: track, pocket: pockets[link])]
            return abs(simd_dot(curve.launchHeading, sample.normal))
        }
        let strong = try lean(1), weak = try lean(0)
        #expect(strong > weak * 1.3, "100% / 40° leaves \(strong) vs 35% / 28° \(weak)")
    }

    @Test("Preview starts at the lip release and matches each race tick",
          arguments: [0.49, 1.2, 2.4], [0.0, 1.5])
    func previewMatchesRace(speed: Double, guidance: Double) throws {
        let track = multiJump(aims: mixedAims)
        let pins = track.rhythmPockets
        var config = TrackTuningSnapshot.defaults.configuration
        config.rivalCount = 0
        config.tossCurveYaw = guidance
        for (pin, next) in zip(pins, pins.dropFirst()) {
            let flight = try #require(TrackEngine.tossFlight(on: track, from: pin, to: next, configuration: config, speed: speed))
            let i = pin.sampleIndex
            let sample = track.samples[i]
            let offset = pin.side.sign * (track.halfWidth(pin.side, index: i) - config.shipRadius)
            let start = sample.point + sample.normal * offset
            let at = track.placement(of: start, near: i)
            var race = TrackEngine(track: track, configuration: config, laps: 3)
            race.state.phase = .racing
            race.state.cars[0].position = start
            race.state.cars[0].velocity = sample.tangent * speed
            race.state.cars[0].heading = atan2(sample.tangent.y, sample.tangent.x)
            race.state.cars[0].sampleIndex = at.sampleIndex
            race.state.cars[0].railOffset = at.offset
            race.state.cars[0].lastProgress = at.progress
            race.state.cars[0].lapProgress = at.progress
            var path: [SIMD2<Double>] = []
            var landed: SIMD2<Double>?
            var releases = 0
            for _ in 0 ..< 1800 {
                let previous = race.state.player
                race.step(input: PlayerInput(tick: race.state.tick, torque: 0, thrust: false))
                let car = race.state.player
                // Only this pocket's: a slow ship settling beside the far face
                // (sim 131) can go off that pocket's own lip untouched.
                if race.lastTakeoff == pin.side { releases += 1 }
                if path.isEmpty {
                    // The release is the engine's takeoff: the tick the ship
                    // comes half a hull off the lip it rode (as before build
                    // 173). The restored jump bristles can lift a hull a hair
                    // off the face before that and let it settle back, so the
                    // first loss of contact is no longer the release.
                    guard race.lastTakeoff == pin.side else { continue }
                    let last = track.placement(of: previous.position, near: previous.sampleIndex)
                    #expect(last.progress * track.totalLength > sample.arcLength + 0.02)
                    #expect(track.halfWidth(pin.side, at: last) < track.halfWidth(pin.side, index: i))
                    let hullGap = track.halfWidth(pin.side, at: last) - last.offset * pin.side.sign - config.shipRadius
                    #expect(hullGap < config.shipRadius * 0.5 + 1e-6)
                    #expect(simd_distance(flight.launch, previous.position) < 1e-9)
                    #expect(simd_distance(flight.heading, simd_normalize(car.velocity)) < 1e-9)
                    path.append(previous.position)
                }
                path.append(car.position)
                // Before the release a touch back on the face is not a landing.
                if car.railContact, !path.isEmpty {
                    if car.railOffset * pin.side.sign < 0 { landed = car.position }
                    break
                }
            }
            // At a crawl the halved throw (sim 134) can brush the lip twice.
            #expect(releases == 1 || (speed < 0.5 && releases == 2), "releases \(releases)")
            #expect(flight.path == path)
            #expect(flight.landing == landed)
            if pin.pocket == 1 { #expect(landed != nil) }
            // Build 173 expected the third jump's unguided preview to fall
            // short of the far rail. With the jump bristles restored (before
            // build 173) it carries across; flight.landing == landed above
            // still checks the preview against the race.
        }
    }

    @Test("Entry speed changes the predicted path, including unpowered jumps")
    func speedPreviews() throws {
        let config = TrackTuningSnapshot.defaults.configuration
        let track = ObstacleTests.track {
            $0.rhythms = [.init(piece: ObstacleTests.straight, count: 2, startSide: .right, depth: 0.2, width: 1.2)]
        }
        let pins = track.rhythmPockets
        let runs = try [1.0, 2.0, 4.0].map { factor in
            try #require(TrackEngine.tossFlight(on: track, from: pins[0], to: pins[1],
                                                configuration: config, speed: config.cruiseSpeed * factor))
        }
        for run in runs {
            #expect(run.toss.strength == 0)
            #expect(run.path.first == run.launch)
            let start = track.placement(of: run.launch, near: pins[0].sampleIndex)
            #expect(start.sampleIndex > pins[0].sampleIndex)
            #expect(track.jumpZone(.right, at: start.sampleIndex) == .pad)
        }
        #expect(runs[0].path.count > runs[1].path.count)
        #expect(runs[1].path.count > runs[2].path.count)
    }

    @Test("A shallow aim cannot throw the ship straight back into a steep wall")
    func shallowAimClearsFace() throws {
        let track = ObstacleTests.track {
            var jump = TrackBlueprint.Rhythm(piece: ObstacleTests.straight, count: 2, startSide: .right,
                                             throwAims: [.init(heading: 20, strength: 0.9)])
            jump.takeoff = 2.5
            $0.rhythms = [jump]
        }
        let pins = track.rhythmPockets
        let flight = try #require(TrackEngine.tossFlight(on: track, from: pins[0], to: pins[1], speed: 1.2))
        #expect(flight.path.count > 10)
        #expect(flight.landing != nil)
    }

    @Test("No invented flight for a stationary ship or a missing ramp")
    func noSyntheticFlight() {
        let track = multiJump()
        let pins = track.rhythmPockets
        #expect(TrackEngine.tossFlight(on: track, from: pins[0], to: pins[1], speed: 0) == nil)
        #expect(TrackEngine.tossFlight(on: track, from: pins[0], to: pins[2]) == nil)
    }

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
