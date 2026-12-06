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
        blueprint.rideLine = .init(
            points: swing.map { .init(at: .init(piece: straight, along: $0.0), across: $0.1) },
            pull: pull, cut: cut
        )
        return blueprint
    }

    @Test("Old blueprints decode and encode without a ride line, byte for byte")
    func codecKeepsOldTracks() throws {
        let plain = Self.blueprint(line: false)
        let data = try JSONEncoder().encode(plain)
        #expect(!String(decoding: data, as: UTF8.self).contains("rideLine"))
        let lined = Self.blueprint(line: true)
        let back = try JSONDecoder().decode(TrackBlueprint.self, from: JSONEncoder().encode(lined))
        #expect(back.rideLine == lined.rideLine)
        let track = TrackGeometry(blueprint: plain)
        #expect(!track.hasRideLine)
        #expect(track.uncutLeft == track.leftWidth && track.uncutRight == track.rightWidth)
    }

    @Test("The cut keeps a corridor round the line and leaves the line's own side alone at a pocket")
    func cutKeepsTheCorridor() {
        let track = TrackGeometry(blueprint: Self.blueprint(line: true))
        let span = track.pieceSpans[Self.straight]
        var cutSome = false
        for index in track.samples.indices where span.contains(track.samples[index].arcLength) && track.rideStrength[index] > 0.99 {
            let offset = track.rideOffset[index]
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
        blueprint.rideLine = TrackBlueprint.RideLine(points: blueprint.rideLine!.points)
        let track = TrackGeometry(blueprint: blueprint)
        let span = track.pieceSpans[Self.straight]
        let peak = track.sampleIndex(atArcLength: span.lowerBound + 0.5 * (span.upperBound - span.lowerBound))
        #expect(track.rightWidth[peak] >= -track.rideOffset[peak] + TrackGeometry.rideRoom - 1e-6,
                "rail \(track.rightWidth[peak]) short of the line at \(-track.rideOffset[peak])")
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

    @Test("Every cutout is a jump: thrown off its way out toward the next cutout")
    func cutoutsAreJumps() {
        var blueprint = Self.blueprint(line: true, reach: 1.6)
        blueprint.rideLine = TrackBlueprint.RideLine(points: blueprint.rideLine!.points)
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
            let target = track.samples[ahead].point + track.samples[ahead].normal * track.rideOffset[ahead]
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

    @Test("By default a line inside the rails leaves the road alone")
    func insideTheRailsChangesNothing() {
        var blueprint = Self.blueprint(line: true, reach: 0.85)
        blueprint.rideLine = TrackBlueprint.RideLine(points: blueprint.rideLine!.points)
        let track = TrackGeometry(blueprint: blueprint)
        #expect(track.leftWidth == track.uncutLeft && track.rightWidth == track.uncutRight)
        #expect(track.ride(at: track.sampleIndex(atArcLength: track.pieceSpans[Self.straight].lowerBound + 0.5)) == nil)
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
}
