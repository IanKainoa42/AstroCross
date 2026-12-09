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
            let exit = try #require(TrackEngine.throwRampSamples(on: track, from: pockets[link], to: pockets[link + 1])).exit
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
            let sample = track.samples[try #require(TrackEngine.throwRampSamples(on: track, from: pockets[link], to: pockets[link + 1])).exit]
            return abs(simd_dot(curve.launchHeading, sample.normal))
        }
        let strong = try lean(1), weak = try lean(0)
        #expect(strong > weak * 1.3, "100% / 40° leaves \(strong) vs 35% / 28° \(weak)")
    }

    @Test("The builder's line is the curve the race flies")
    func builderDrawsTheRaceCurve() throws {
        let track = multiJump(aims: mixedAims)
        let pockets = track.rhythmPockets
        for link in 0 ..< 3 {
            let flight = try #require(TrackEngine.builderThrowFlightFast(on: track, from: pockets[link], to: pockets[link + 1], aim: mixedAims[link]))
            #expect(flight.path == track.tossCurves[pockets[link + 1].sampleIndex]?.points)
        }
        // A drag ahead of the solved track still ends on the next jump's tangent.
        let dragged = try #require(TrackEngine.aimThrowFlight(on: track, from: pockets[0], to: pockets[1], aim: .init(heading: 12, strength: 0.6)))
        let next = try #require(track.tossCurves[pockets[1].sampleIndex])
        #expect(simd_distance(dragged.path.last!, next.end) < 1e-9)
    }

    @Test("With the guidance turned up, a ship thrown off a lip flies the curve and lands on the far rail", arguments: [14.0])
    func raceFlightFollowsTheCurve(guidance: Double) throws {
        // Build 150 shipped this strength (14) and it dragged ships into the
        // far wall; the default is now a light pull (`TrackTuningSnapshot.defaultJumpGuidance`),
        // so the curve-following itself is pinned with the guidance turned up.
        var configuration = TrackConfiguration()
        configuration.tossCurveYaw = guidance
        let track = multiJump(aims: mixedAims)
        let pockets = track.rhythmPockets
        for link in 0 ..< 3 {
            let curve = try #require(track.tossCurves[pockets[link + 1].sampleIndex])
            let flight = try #require(TrackEngine.tossFlight(on: track, from: pockets[link], to: pockets[link + 1], configuration: configuration))
            // The last jump of this fixture sits where the road bends away from the throw, so it
            // has no far rail to reach; the rest must land.
            if link < 2 { #expect(flight.landing != nil, "link \(link) never reached the far rail") }
            var worst = 0.0
            // From a third of the way out, once a weak lip has had time to commit it.
            for point in flight.path {
                let near = curve.nearest(to: point)
                if near.index >= curve.landingIndex - 1 { break }
                if near.index > curve.landingIndex / 3 { worst = max(worst, near.distance) }
            }
            #expect(worst < 0.08, "link \(link) strays \(worst) from its curve")
        }
    }

    @Test("At the soft default a thrown ship still reaches the far rail, and never strays off the road")
    func softDefaultStillLands() throws {
        let track = multiJump(aims: mixedAims)
        let pockets = track.rhythmPockets
        let configuration = TrackConfiguration()
        #expect(configuration.tossCurveYaw == TrackTuningSnapshot.defaultJumpGuidance)
        for link in 0 ..< 2 {
            let curve = try #require(track.tossCurves[pockets[link + 1].sampleIndex])
            let flight = try #require(TrackEngine.tossFlight(on: track, from: pockets[link], to: pockets[link + 1], configuration: configuration))
            #expect(flight.landing != nil, "link \(link) never reached the far rail")
            var worst = 0.0
            for point in flight.path {
                let near = curve.nearest(to: point)
                if near.index >= curve.landingIndex - 1 { break }
                worst = max(worst, near.distance)
            }
            // The curve is drawn for the builder; a light pull only leans a throw toward it.
            #expect(worst < 0.5, "link \(link) strays \(worst) from its curve")
        }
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
